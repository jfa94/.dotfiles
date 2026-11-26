#!/usr/bin/env bash
# sessionstart-model-lock.sh resets .model to opusplan through the settings
# symlink and warns when settings.json is a plain file.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=SCRIPTDIR/lib.sh
. "$ROOT/tests/lib.sh"
HOOK="$ROOT/.claude/hooks/sessionstart-model-lock.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0

# Fresh fake HOME; settings.json is a symlink to a repo file or a plain file.
setup_home() {
  local name=$1 kind=$2 model=$3
  H="$TMP/$name"
  mkdir -p "$H/.claude" "$H/repo"
  jq -n --arg m "$model" '{model:$m, env:{A:"1"}, permissions:{allow:["Bash(ls)"]}}' > "$H/repo/settings.json"
  if [[ $kind == link ]]; then
    ln -s "$H/repo/settings.json" "$H/.claude/settings.json"
    TARGET="$H/repo/settings.json"
  else
    mv "$H/repo/settings.json" "$H/.claude/settings.json"
    TARGET="$H/.claude/settings.json"
  fi
  cp "$TARGET" "$TMP/$name.before"
}
run() { OUT=$(HOME="$H" bash "$HOOK" < /dev/null); }
same_except_model() {
  [[ "$(jq -S 'del(.model)' "$TARGET")" == "$(jq -S 'del(.model)' "$TMP/$1.before")" ]] || fail "$1: keys other than model changed"
}

setup_home link-wrong link sonnet
run
[[ -L "$H/.claude/settings.json" ]] || fail "link-wrong: symlink replaced"
[[ $(jq -r .model "$TARGET") == opusplan ]] || fail "link-wrong: model not reset"
same_except_model link-wrong
[[ -z $OUT ]] || fail "link-wrong: unexpected output: $OUT"
PASS=$((PASS + 1))

setup_home link-ok link opusplan
run
cmp -s "$TARGET" "$TMP/link-ok.before" || fail "link-ok: file changed"
[[ -z $OUT ]] || fail "link-ok: unexpected output: $OUT"
PASS=$((PASS + 1))

setup_home file-ok file opusplan
run
cmp -s "$TARGET" "$TMP/file-ok.before" || fail "file-ok: file changed"
[[ $OUT == *"not a symlink"* ]] || fail "file-ok: no warning"
PASS=$((PASS + 1))

setup_home file-wrong file sonnet
run
[[ $(jq -r .model "$TARGET") == opusplan ]] || fail "file-wrong: model not reset"
same_except_model file-wrong
[[ $OUT == *"not a symlink"* ]] || fail "file-wrong: no warning"
PASS=$((PASS + 1))

echo "model-lock: $PASS checks passed"
