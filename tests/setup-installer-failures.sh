#!/usr/bin/env bash
# A failing installer step is reported in the summary and fails the run
# without stopping later steps (E1); verification failures never install.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -r "$WORK"' EXIT
# shellcheck source=SCRIPTDIR/lib.sh
. "$(dirname "$0")/lib.sh"

{
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'dotfiles_dir=$DOTFILES_DIR'
  printf '. %q\n' "$ROOT/setup.sh"
} > "$WORK/run.sh"
cat >> "$WORK/run.sh" <<'RUN'
DOTFILES_DIR=$dotfiles_dir
info() { :; }; success() { :; }; warn() { echo "$*"; }; error() { echo "$*"; }
fails() { [[ "$FAIL" == "$1" ]] && return 1; echo "$1" >> "$CALLS"; }
sudo() { "$@"; }
apt-get() { fails apt; }
pacman() { fails pacman; }
install_gh_apt() { fails gh; }
install_node_apt() { fails node; }
install_onepassword_cli() { fails op; }
install_stripe() { fails stripe; }
install_homebrew() { fails homebrew; }
[[ "$FAIL" == homebrew ]] || brew() { fails brew; }
vim() { fails vim; }
python3() { fails ycm; }
for t in docker deno pnpm trufflehog semgrep supabase typescript typescript_language_server \
  npm_check_updates posthog_cli aws uv codex claude_code; do
  eval "install_$t() { fails $t; }"
done
posthog-cli() { :; }
verify_homebrew_cli() { fails "brew-$2"; }
install_claude_plugins() { plugins_status=stub; }
install_codex_plugins() { echo later-step >> "$CALLS"; codex_plugins_status=stub; }
install_packages
setup_claude_code
install_vim_plugins
install_claude_plugins
install_codex_plugins
print_summary
exit "$setup_failed"
RUN

# scenario|OS|PKG|failure name in the summary ("-" when none)
while IFS='|' read -r fail os pkg name; do
  export FAIL="$fail" OS="$os" PKG="$pkg" HOME="$WORK/$fail/home" CALLS="$WORK/$fail/calls" DOTFILES_DIR="$WORK/repo"
  mkdir -p "$HOME"
  : > "$CALLS"
  [[ "$fail" == ycm ]] && mkdir -p "$HOME/.vim/plugged/YouCompleteMe" && touch "$HOME/.vim/plugged/YouCompleteMe/install.py"
  status=0
  # No real brew/claude on PATH: every installer is a stub.
  PATH=/usr/bin:/bin bash "$WORK/run.sh" > "$WORK/output" 2>&1 || status=$?
  grep -q '=== Summary ===' "$WORK/output" || { cat "$WORK/output"; fail "$fail: summary not reached"; }
  grep -qx later-step "$CALLS" || fail "$fail: later steps skipped"
  if [[ "$name" == - ]]; then
    [[ "$status" == 0 ]] || { cat "$WORK/output"; fail "$fail: exit $status, expected 0"; }
    if grep -q '^Failures:' "$WORK/output"; then fail "$fail: unexpected failures section"; fi
    if grep -q 'FAILED' "$WORK/output"; then fail "$fail: unexpected FAILED status"; fi
  else
    [[ "$status" == 1 ]] || { cat "$WORK/output"; fail "$fail: exit $status, expected 1"; }
    sed -n '/^Failures:/,/^$/p' "$WORK/output" | grep -qF "  ! $name" \
      || { cat "$WORK/output"; fail "$fail: '$name' not listed under Failures"; }
  fi
done <<'CASES'
none-linux|linux|apt|-
none-macos|macos||-
apt|linux|apt|apt packages
pacman|linux|pacman|pacman packages
gh|linux|apt|GitHub CLI
node|linux|apt|Node.js
op|linux|apt|1Password CLI
stripe|linux|apt|Stripe CLI
homebrew|macos||Homebrew install
brew|macos||Brewfile
posthog_cli|linux|apt|PostHog CLI
aws|linux|apt|AWS CLI
brew-awscli|macos||AWS CLI
uv|linux|apt|uv/uvx
brew-uv|macos||uv/uvx
codex|linux|apt|Codex CLI
claude_code|linux|apt|Claude Code
vim|linux|apt|Vim plugins
ycm|linux|apt|YouCompleteMe build
CASES
[[ $(grep -c 'setup_failed=1' "$ROOT/setup.sh") == 1 ]] || fail 'setup_failed=1 must appear only inside record_failure'
grep -q 'Packages (apt): installed' <(FAIL=none-linux OS=linux PKG=apt HOME="$WORK/none-linux/home" CALLS=/dev/null DOTFILES_DIR="$WORK/repo" PATH=/usr/bin:/bin bash "$WORK/run.sh") \
  || fail 'successful Linux package summary wrong'

# A failed signature or checksum check must stop the install.
{
  printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
  printf '. %q\n' "$ROOT/setup.sh"
} > "$WORK/verify.sh"
cat >> "$WORK/verify.sh" <<'VERIFY'
info() { :; }; warn() { :; }
mktemp() { [[ -z "${MKTEMP_FAIL:-}" ]] || return 1; builtin command mktemp "$@"; }
command() { [[ "$1 $2" == "-v op" || "$1 $2" == "-v stripe" ]] && return 1; builtin command "$@"; }
uname() { echo x86_64; }
curl() {
  local last=${!#}
  case "$*" in
    *app-updates*) echo '{"version":"2.0.0"}' ;;
    *api.github.com*) echo '{"tag_name":"v1.0.0"}' ;;
    *" -o "*) touch "$last" ;;
    *) touch "$(basename "$last")" ;;
  esac
}
unzip() { touch op; }
tar() { touch stripe; }
gpg() { [[ " $* " != *" --verify "* ]] || { echo verify > "$REACHED"; return 1; }; }
sha256sum() { echo verify > "$REACHED"; return 1; }
sudo() { echo "sudo $*" >> "$CALLS"; }
install() { echo "install $*" >> "$CALLS"; }
status=0
"$1" || status=$?
[[ "$status" != 0 ]] || { echo "$1 returned 0"; exit 1; }
VERIFY
for fn in install_onepassword_cli_archive install_stripe; do
  CALLS="$WORK/$fn.calls" HOME="$WORK/verify-home" REACHED="$WORK/$fn.reached"
  export CALLS HOME REACHED
  : > "$CALLS"
  bash "$WORK/verify.sh" "$fn" || fail "$fn: verification failure not reported"
  [[ -s "$REACHED" ]] || fail "$fn: stubs never reached the verification step"
  [[ ! -s "$CALLS" ]] || fail "$fn installed after a failed verification: $(cat "$CALLS")"
done

# A failed mktemp stops the install before any download. /bin/bash: bash 3.2
# accepts cd "" and would download into the current directory.
for fn in install_onepassword_cli_archive install_stripe; do
  CALLS="$WORK/$fn.mktemp.calls" HOME="$WORK/verify-home" REACHED="$WORK/$fn.mktemp.reached"
  export CALLS HOME REACHED
  : > "$CALLS"
  mkdir "$WORK/$fn.empty"
  (cd "$WORK/$fn.empty" && MKTEMP_FAIL=1 /bin/bash "$WORK/verify.sh" "$fn") || fail "$fn: mktemp failure not reported"
  [[ ! -s "$CALLS" ]] || fail "$fn installed after mktemp failed: $(cat "$CALLS")"
  [[ -z "$(ls -A "$WORK/$fn.empty")" ]] || fail "$fn wrote into the current directory: $(ls -A "$WORK/$fn.empty")"
done

echo "setup installer failures: OK"
