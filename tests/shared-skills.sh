#!/usr/bin/env bash
# shellcheck disable=SC2034 # Variables are consumed by eval-loaded setup helpers.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SETUP="$ROOT/setup.sh"

# shellcheck source=SCRIPTDIR/lib.sh
. "$(dirname "$0")/lib.sh"

# Exercise production helpers without running package installation.
# shellcheck source=SCRIPTDIR/../setup.sh
. "$SETUP"

info() { :; }
success() { :; }
warn() { :; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

reset_tracking() { linked=(); replaced=(); skipped=(); }

DOTFILES_DIR="$tmp/fixture"
mkdir -p \
  "$DOTFILES_DIR/.claude/skills/shared/references" \
  "$DOTFILES_DIR/.claude/skills/comprehensive-code-review" \
  "$DOTFILES_DIR/.claude/skills/focused-code-review" \
  "$DOTFILES_DIR/.codex/skills/code-review"
touch \
  "$DOTFILES_DIR/.claude/skills/shared/SKILL.md" \
  "$DOTFILES_DIR/.claude/skills/shared/references/guide.md" \
  "$DOTFILES_DIR/.claude/skills/comprehensive-code-review/SKILL.md" \
  "$DOTFILES_DIR/.claude/skills/focused-code-review/SKILL.md" \
  "$DOTFILES_DIR/.codex/skills/code-review/SKILL.md"

# Fresh install creates a real root with individual links and exclusions.
HOME="$tmp/fresh-home"
MODE=replace
reset_tracking
link_skills_for_codex
[[ -d "$HOME/.agents/skills" && ! -L "$HOME/.agents/skills" ]] || fail 'skill root is not a real directory'
[[ "$(readlink "$HOME/.agents/skills/shared")" == "$DOTFILES_DIR/.claude/skills/shared" ]] || fail 'shared skill link is wrong'
[[ -f "$HOME/.agents/skills/shared/references/guide.md" ]] || fail 'nested shared resource is unavailable'
[[ "$(readlink "$HOME/.agents/skills/code-review")" == "$DOTFILES_DIR/.codex/skills/code-review" ]] || fail 'Codex-only skill link is wrong'
[[ ! -e "$HOME/.agents/skills/comprehensive-code-review" ]] || fail 'comprehensive Claude skill was exposed'
[[ ! -e "$HOME/.agents/skills/focused-code-review" ]] || fail 'focused Claude skill was exposed'

# Re-running is idempotent.
link_skills_for_codex
[[ ${#linked[@]} -eq 2 ]] || fail 'idempotent rerun recreated links'

# The pre-2026-10 whole-tree root link is an ordinary conflict. Skip leaves it
# and writes nothing through it; replace swaps it for a real directory.
HOME="$tmp/old-layout-home"
mkdir -p "$HOME/.agents"
ln -s "$DOTFILES_DIR/.claude/skills" "$HOME/.agents/skills"
repo_before=$(find "$DOTFILES_DIR" | sort)
MODE=skip
reset_tracking
link_skills_for_codex
[[ "$(readlink "$HOME/.agents/skills")" == "$DOTFILES_DIR/.claude/skills" ]] || fail 'skip changed the old root link'
[[ "$(find "$DOTFILES_DIR" | sort)" == "$repo_before" ]] || fail 'skip wrote through the old root link'
MODE=replace
reset_tracking
link_skills_for_codex
[[ -d "$HOME/.agents/skills" && ! -L "$HOME/.agents/skills" ]] || fail 'replace kept the old root link'
[[ -L "$HOME/.agents/skills/shared" && -L "$HOME/.agents/skills/code-review" ]] || fail 'replace omitted skill links'
[[ "$(find "$DOTFILES_DIR" | sort)" == "$repo_before" ]] || fail 'replace wrote into the repo'

# Existing real directories and unrelated contents are preserved.
HOME="$tmp/preserve-home"
mkdir -p "$HOME/.agents/skills/unowned"
touch "$HOME/.agents/skills/unowned/keep"
reset_tracking
link_skills_for_codex
[[ -f "$HOME/.agents/skills/unowned/keep" ]] || fail 'unowned content was removed'

# Replace handles per-skill conflicts while preserving the prior entry.
HOME="$tmp/replace-home"
mkdir -p "$HOME/.agents/skills/shared"
touch "$HOME/.agents/skills/shared/existing"
MODE=replace
reset_tracking
link_skills_for_codex
[[ -L "$HOME/.agents/skills/shared" ]] || fail 'replace did not install shared link'
[[ -f "$HOME/.agents/skills/shared.bak/existing" ]] || fail 'replace did not back up conflict'

# Skip leaves a per-skill conflict untouched but installs other links.
HOME="$tmp/skip-home"
mkdir -p "$HOME/.agents/skills/shared"
touch "$HOME/.agents/skills/shared/existing"
MODE=skip
reset_tracking
link_skills_for_codex
[[ ! -L "$HOME/.agents/skills/shared" && -f "$HOME/.agents/skills/shared/existing" ]] || fail 'skip replaced shared conflict'
[[ -L "$HOME/.agents/skills/code-review" ]] || fail 'skip prevented unrelated Codex skill link'

# Only setup-owned stale/excluded links are pruned.
HOME="$tmp/prune-home"
mkdir -p "$HOME/.agents/skills" "$tmp/unowned"
ln -s "$DOTFILES_DIR/.claude/skills/comprehensive-code-review" "$HOME/.agents/skills/comprehensive-code-review"
ln -s "$DOTFILES_DIR/.claude/skills/deleted" "$HOME/.agents/skills/deleted"
ln -s "$tmp/unowned" "$HOME/.agents/skills/unowned"
MODE=replace
reset_tracking
link_skills_for_codex
[[ ! -e "$HOME/.agents/skills/comprehensive-code-review" ]] || fail 'excluded owned link was retained'
[[ ! -e "$HOME/.agents/skills/deleted" ]] || fail 'stale owned link was retained'
[[ -L "$HOME/.agents/skills/unowned" ]] || fail 'unowned link was pruned'

# Claude skills link per-directory into ~/.claude/skills.
HOME="$tmp/claude-fresh"
MODE=replace
reset_tracking
link_claude_skills
[[ "$(readlink "$HOME/.claude/skills/shared")" == "$DOTFILES_DIR/.claude/skills/shared" ]] || fail 'claude skill dir link is wrong'
[[ -f "$HOME/.claude/skills/shared/references/guide.md" ]] || fail 'nested claude skill resource is unavailable'
[[ -L "$HOME/.claude/skills/comprehensive-code-review" ]] || fail 'comprehensive skill dir not linked for Claude'

# Re-running is idempotent.
link_claude_skills
[[ ${#linked[@]} -eq 3 ]] || fail 'claude skill rerun recreated links'

# Legacy per-file layout (real dir of file links) migrates to a dir link,
# preserving prior contents in .bak.
HOME="$tmp/claude-migrate"
mkdir -p "$HOME/.claude/skills/shared"
ln -s "$DOTFILES_DIR/.claude/skills/shared/SKILL.md" "$HOME/.claude/skills/shared/SKILL.md"
touch "$HOME/.claude/skills/shared/stray.bak"
MODE=replace
reset_tracking
link_claude_skills
[[ -L "$HOME/.claude/skills/shared" ]] || fail 'legacy per-file skill dir was not replaced'
[[ -f "$HOME/.claude/skills/shared.bak/stray.bak" ]] || fail 'migration did not back up prior skill dir'

# The conflict pass runs the real linkers in detect mode: it writes nothing,
# and reports what the linking pass would replace (E2).
git init -q "$DOTFILES_DIR"
mkdir -p "$DOTFILES_DIR/.config/tool" "$DOTFILES_DIR/instructions"
touch "$DOTFILES_DIR/.config/tool/x.conf" "$DOTFILES_DIR/instructions/AGENTS.md"
git -C "$DOTFILES_DIR" add .config/tool/x.conf
detect_in() {
  HOME="$1"
  before=$(find "$HOME" -ls | sort)
  DOTFILES_MODE=skip detect_conflicts
  [[ "$(find "$HOME" -ls | sort)" == "$before" ]] || fail "detect pass changed $HOME"
}
mkdir -p "$tmp/detect-fresh"
detect_in "$tmp/detect-fresh"
[[ ${#conflicts[@]} -eq 0 ]] || fail "fresh home reported conflicts: ${conflicts[*]}"

mkdir -p "$tmp/detect-skill/.agents/skills/shared" "$tmp/detect-skill/.config/tool"
touch "$tmp/detect-skill/.agents/skills/shared/existing" "$tmp/detect-skill/.config/tool/x.conf"
detect_in "$tmp/detect-skill"
[[ " ${conflicts[*]} " == *" ~/.agents/skills/shared "* ]] || fail 'existing per-skill directory not reported'
[[ " ${conflicts[*]} " == *" ~/.config/tool/x.conf "* ]] || fail 'tracked-file conflict not reported'
reset_tracking
link_all >/dev/null
[[ ! -L "$HOME/.agents/skills/shared" && -f "$HOME/.agents/skills/shared/existing" ]] || fail 'skip replaced the reported skill'

mkdir -p "$tmp/detect-root/.agents" "$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$tmp/detect-root/.agents/skills"
detect_in "$tmp/detect-root"
[[ " ${conflicts[*]} " == " ~/.agents/skills " ]] || fail "symlinked root conflicts wrong: ${conflicts[*]}"
reset_tracking
link_all >/dev/null
[[ -z "$(ls -A "$tmp/elsewhere")" ]] || fail 'linking wrote through a symlinked root'

[[ ! -e "$ROOT/.agents/skills" ]] || fail 'repo contains a duplicate .agents skill tree'
[[ "$(grep -cx '[[:space:]]*link_claude_skills' "$SETUP")" -eq 1 ]] || fail 'setup does not invoke claude skill linking exactly once'
[[ "$(grep -cx '[[:space:]]*link_skills_for_codex' "$SETUP")" -eq 1 ]] || fail 'setup does not invoke skill linking exactly once'
if grep -Eq '(cp|rsync).*(\.claude/skills|\.codex/skills|\.agents/skills)' "$SETUP"; then
  fail 'setup copies skills'
fi

printf 'OK\n'
