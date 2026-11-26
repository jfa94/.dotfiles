#!/usr/bin/env bash
# shellcheck disable=SC2034 # Variables are consumed by eval-loaded setup helpers.
# Tests for the ~/.claude/hooks directory link: fresh install, new-hook
# visibility, idempotency, old per-file layout as a conflict, and conflict policy.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SETUP="$ROOT/setup.sh"
CLOUD="$ROOT/cloud-setup.sh"

# shellcheck source=SCRIPTDIR/lib.sh
. "$(dirname "$0")/lib.sh"

# shellcheck source=SCRIPTDIR/../setup.sh
. "$SETUP"

info() { :; }
success() { :; }
warn() { :; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

reset_tracking() { linked=(); replaced=(); skipped=(); }

DOTFILES_DIR="$tmp/fixture"
SRC="$DOTFILES_DIR/.claude/hooks"
mkdir -p "$SRC"
echo 'echo a' > "$SRC/a.sh"
echo 'echo b' > "$SRC/b.sh"
echo 'x' > "$SRC/keep-awake.ps1"

# Fresh install links the directory itself.
HOME="$tmp/fresh"
MODE=replace
mkdir -p "$HOME/.claude"
reset_tracking
link_claude_hooks
[[ -L "$HOME/.claude/hooks" && "$(readlink "$HOME/.claude/hooks")" == "$SRC" ]] \
  || fail "fresh install did not link the directory"
[[ -r "$HOME/.claude/hooks/a.sh" ]] || fail "hook unreadable through the link"

# A hook added later is visible without re-running setup.
echo 'echo c' > "$SRC/c.sh"
[[ -r "$HOME/.claude/hooks/c.sh" ]] || fail "new hook not visible through the link"

# Re-run is idempotent.
reset_tracking
link_claude_hooks
[[ ${#linked[@]} -eq 0 && ${#replaced[@]} -eq 0 && ${#skipped[@]} -eq 1 ]] \
  || fail "re-run was not a no-op: linked=${#linked[@]} replaced=${#replaced[@]} skipped=${#skipped[@]}"
[[ "$(readlink "$HOME/.claude/hooks")" == "$SRC" ]] || fail "re-run changed the link"

# The pre-2026-10 per-file layout is an ordinary conflict: replace mode backs
# the directory up and links the repo directory.
HOME="$tmp/old-layout"
mkdir -p "$HOME/.claude/hooks"
ln -s "$SRC/a.sh" "$HOME/.claude/hooks/a.sh"
ln -s "$SRC/removed.sh" "$HOME/.claude/hooks/removed.sh"
DOTFILES_MODE=replace detect_conflicts 2>/dev/null
[[ " ${conflicts[*]} " == *" ~/.claude/hooks "* ]] || fail "old layout not reported as a conflict"
reset_tracking
link_claude_hooks
[[ -L "$HOME/.claude/hooks" && "$(readlink "$HOME/.claude/hooks")" == "$SRC" ]] \
  || fail "replace mode did not link the directory"
[[ -L "$HOME/.claude/hooks.bak/a.sh" ]] || fail "old layout not preserved in .bak"
[[ -f "$SRC/a.sh" && ! -L "$SRC/a.sh" ]] || fail "replace touched repo hooks"

# A directory holding a regular file: replace mode backs it up.
HOME="$tmp/regular"
mkdir -p "$HOME/.claude/hooks"
echo 'mine' > "$HOME/.claude/hooks/custom.sh"
reset_tracking
link_claude_hooks
[[ -L "$HOME/.claude/hooks" ]] || fail "replace mode did not link the directory"
[[ -f "$HOME/.claude/hooks.bak/custom.sh" ]] || fail "regular file not preserved in .bak"

# Skip mode leaves an unowned directory alone.
HOME="$tmp/skip"
MODE=skip
mkdir -p "$HOME/.claude/hooks"
echo 'mine' > "$HOME/.claude/hooks/custom.sh"
reset_tracking
link_claude_hooks
[[ -d "$HOME/.claude/hooks" && ! -L "$HOME/.claude/hooks" ]] || fail "skip mode replaced the directory"
[[ ${#skipped[@]} -eq 1 ]] || fail "skip mode did not record the conflict"

# The per-file loops must keep excluding hooks: with the directory linked,
# they would otherwise rewrite the repo's own files.
count_exclusions() {
  # shellcheck disable=SC2016  # the pattern is literal source text
  sed 's/^[[:space:]]*//' "$1" | grep -cxF '[[ "$path" == .claude/hooks/* ]] && continue' || true
}
[[ "$(count_exclusions "$SETUP")" -eq 1 ]] || fail "setup.sh must exclude .claude/hooks/* in its one linking loop"
[[ "$(count_exclusions "$CLOUD")" -eq 1 ]] || fail "cloud-setup.sh must exclude .claude/hooks/* in its loop"
[[ "$(grep -cx '[[:space:]]*link_claude_hooks' "$SETUP")" -eq 1 ]] || fail "link_claude_hooks must be called exactly once"

echo "OK"
