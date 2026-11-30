#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -r "$WORK"' EXIT
# shellcheck source=SCRIPTDIR/lib.sh
. "$(dirname "$0")/lib.sh"
mkdir -p "$WORK/bin"
cat > "$WORK/bin/claude" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "$CALLS"
settings="$DOTFILES_DIR/.claude/settings.json"
known="$HOME/.claude/plugins/known_marketplaces.json"
installed="$HOME/.claude/plugins/installed_plugins.json"
mkdir -p "$HOME/.claude/plugins"
case "$*" in
  'plugin marketplace add '*)
    repo=$4
    [[ "$repo" != github:* ]] || exit 90
    if [[ "$SCENARIO" == registration && "$repo" == openai/codex-plugin-cc ]]; then
      echo 'registration diagnostic' >&2
      exit 1
    fi
    name=$(jq -er --arg repo "$repo" '.extraKnownMarketplaces | to_entries[] | select(.value.source.repo == $repo) | .key' "$settings")
    [[ -f "$known" ]] || echo '{}' > "$known"
    jq --arg name "$name" '.[$name] = {}' "$known" > "$known.tmp"
    mv "$known.tmp" "$known"
    ;;
  'plugin install '*)
    id=$3
    [[ "$4 $5" == '--scope user' ]] || exit 91
    jq --arg id "$id" '.enabledPlugins[$id] = true' "$settings" > "$settings.tmp"
    mv "$settings.tmp" "$settings"
    if [[ "$SCENARIO" == plugin && "$id" == codex@openai-codex ]]; then
      echo 'plugin diagnostic' >&2
      exit 1
    fi
    if [[ "$SCENARIO" == unverified && "$id" == codex@openai-codex ]]; then exit 0; fi
    [[ -f "$installed" ]] || echo '{"version":2,"plugins":{}}' > "$installed"
    jq --arg id "$id" '.plugins[$id] = [{scope:"user"}]' "$installed" > "$installed.tmp"
    mv "$installed.tmp" "$installed"
    ;;
  *) exit 92 ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/codex"
chmod +x "$WORK/bin/claude" "$WORK/bin/codex"

# Run the actual package/plugin orchestration and final summary with installers
# stubbed. Preflight/linking are covered separately; no live setup is invoked.
{
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'dotfiles_dir=$DOTFILES_DIR'
  printf '. %q\n' "$ROOT/setup.sh"
} > "$WORK/run.sh"
cat >> "$WORK/run.sh" <<'RUN'
DOTFILES_DIR=$dotfiles_dir
OS=macos
info() { echo "$*"; }
warn() { echo "$*"; }
success() { echo "$*"; }
brew() { echo "brew $*" >> "$CALLS"; [[ "$SCENARIO" != brew ]]; }
install_posthog_cli() { echo posthog >> "$CALLS"; }
posthog-cli() { :; }
verify_homebrew_cli() { :; }
install_codex() { :; }
install_claude_code() { :; }
vim() { :; }
install_packages
setup_claude_code
install_vim_plugins
install_claude_plugins
install_codex_plugins
print_summary
exit "${setup_failed:-0}"
RUN

for scenario in fresh existing registration plugin unverified brew malformed codexplugins; do
  export SCENARIO="$scenario" DOTFILES_DIR="$WORK/$scenario/repo" HOME="$WORK/$scenario/home" CALLS="$WORK/$scenario/calls"
  mkdir -p "$DOTFILES_DIR/.claude" "$DOTFILES_DIR/.codex" "$HOME"
  cp "$ROOT/.claude/settings.json" "$DOTFILES_DIR/.claude/settings.json"
  cp "$ROOT/.claude/plugins.txt" "$ROOT/.claude/install-plugins.sh" "$DOTFILES_DIR/.claude/"
  snapshot=$(jq -c '.enabledPlugins' "$DOTFILES_DIR/.claude/settings.json")
  touch "$DOTFILES_DIR/.codex/plugins.txt" "$CALLS"
  cat > "$DOTFILES_DIR/.codex/install-plugins.sh" <<'STUB'
echo codex-plugins >> "$CALLS"
[[ "$SCENARIO" != codexplugins ]]
STUB
  if [[ "$scenario" == existing ]]; then
    PATH="$WORK/bin:$PATH" bash "$WORK/run.sh" > "$WORK/seed-output" 2>&1
    : > "$CALLS"
  elif [[ "$scenario" == malformed ]]; then
    mkdir -p "$HOME/.claude/plugins"
    echo '{broken' > "$HOME/.claude/plugins/known_marketplaces.json"
  fi
  status=0
  PATH="$WORK/bin:$PATH" bash "$WORK/run.sh" > "$WORK/output" 2>&1 || status=$?
  expected=1
  [[ "$scenario" == fresh || "$scenario" == existing ]] && expected=0
  [[ "$status" == "$expected" ]] || { cat "$WORK/output"; fail "$scenario exit $status, expected $expected"; }
  grep -q '=== Summary ===' "$WORK/output" || fail "$scenario summary missing"
  if [[ "$expected" == 1 ]]; then
    grep -q '^Failures:' "$WORK/output" || { cat "$WORK/output"; fail "$scenario exit 1 without a Failures section"; }
  elif grep -q '^Failures:' "$WORK/output"; then
    fail "$scenario unexpected Failures section"
  fi
  grep -qx codex-plugins "$CALLS" || fail "$scenario independent Codex work skipped"
  [[ $(jq -c '.enabledPlugins' "$DOTFILES_DIR/.claude/settings.json") == "$snapshot" ]] || fail "$scenario enablement changed"
  case "$scenario" in
    fresh)
      [[ $(grep -c '^plugin install ' "$CALLS") == 17 ]] || fail 'fresh installation incomplete'
      [[ $(grep -c '^plugin marketplace add ' "$CALLS") == 5 ]] || fail 'marketplace inventory incomplete'
      ;;
    existing)
      if grep -q '^plugin ' "$CALLS"; then fail 'existing entries reinstalled or upgraded'; fi
      ;;
    registration|plugin|unverified)
      grep -q 'Claude plugins: FAILED' "$WORK/output" || fail "$scenario failure summary missing"
      sed -n '/^Failures:/,/^$/p' "$WORK/output" | grep -qF '  ! Claude plugins' || fail "$scenario Claude plugins not under Failures"
      grep -q 'plugin install aws-core@agent-toolkit-for-aws' "$CALLS" || fail "$scenario later plugin skipped"
      if [[ "$scenario" != unverified ]]; then
        grep -q "$scenario diagnostic" "$WORK/output" || fail "$scenario diagnostic lost"
      else
        grep -q 'Plugin verification failed: codex@openai-codex' "$WORK/output" || fail 'verification missing'
      fi
      ;;
    brew)
      grep -q 'bundle FAILED' "$WORK/output" || fail 'Brewfile failure summary missing'
      grep -q 'Claude plugins: installed' "$WORK/output" || fail 'Brewfile failure stopped Claude installs'
      sed -n '/^Failures:/,/^$/p' "$WORK/output" | grep -qF '  ! Brewfile' || fail 'Brewfile not under Failures'
      ;;
    codexplugins)
      grep -q 'Codex plugins: FAILED' "$WORK/output" || fail 'Codex plugins failure summary missing'
      sed -n '/^Failures:/,/^$/p' "$WORK/output" | grep -qF '  ! Codex plugins' || fail 'Codex plugins not under Failures'
      ;;
  esac
done

# Backup warning and one-generation retention in the real link helper.
# shellcheck source=SCRIPTDIR/../setup.sh
. "$ROOT/setup.sh"
warn() { echo "$*"; }
success() { :; }
# shellcheck disable=SC2034 # Consumed by the sourced production link helper.
MODE=replace
echo source > "$WORK/source"
echo current > "$WORK/dest"
echo previous > "$WORK/dest.bak"
link_file "$WORK/source" "$WORK/dest" fixture > "$WORK/backup-output"
grep -q 'Replacing existing backup' "$WORK/backup-output" || fail 'backup warning missing'
[[ $(cat "$WORK/dest.bak") == current && -L "$WORK/dest" && ! -e "$WORK/dest.bak.bak" ]] || fail 'backup retention incorrect'

# E3: a destination reached through a parent link into the repo is the source
# itself; replace mode must refuse instead of backing up the repo file.
mkdir -p "$WORK/e3/repo/cfg" "$WORK/e3/home"
echo original > "$WORK/e3/repo/cfg/file"
ln -s "$WORK/e3/repo/cfg" "$WORK/e3/home/cfg"
setup_failed=0
skipped=()
failures=()
link_file "$WORK/e3/repo/cfg/file" "$WORK/e3/home/cfg/file" e3-fixture > "$WORK/e3-output" 2>&1
[[ ! -L "$WORK/e3/repo/cfg/file" && $(cat "$WORK/e3/repo/cfg/file") == original ]] || fail 'E3: repo file changed'
[[ ! -e "$WORK/e3/repo/cfg/file.bak" ]] || fail 'E3: repo file backed up'
[[ "$setup_failed" == 1 ]] || fail 'E3: setup_failed not set'
[[ ${#failures[@]} -gt 0 && "${failures[*]}" == *e3-fixture* ]] || fail 'E3: not recorded in failures'
[[ ${#skipped[@]} -eq 0 ]] || fail 'E3: recorded as skipped'
grep -q 'e3-fixture' "$WORK/e3-output" || fail 'E3: no error printed'
echo 'local setup: OK'
