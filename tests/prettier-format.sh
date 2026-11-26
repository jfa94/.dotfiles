#!/usr/bin/env bash
# Claude prettier-format.sh: format only opted-in repos with the project-local
# binary; never download a copy (Decision 11).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/tests/lib.sh"
HOOK="$ROOT/.claude/hooks/prettier-format.sh"
TMP=$(mktemp -d)
trap 'rm -r "$TMP"' EXIT

# A stub npx records any call, so a download attempt is visible.
mkdir -p "$TMP/bin"
printf '#!/bin/sh\ntouch "%s/npx-called"\n' "$TMP" > "$TMP/bin/npx"
chmod +x "$TMP/bin/npx"

repo() {
  local dir="$TMP/$1"
  mkdir -p "$dir"
  git -C "$dir" init -q
  printf 'x\n' > "$dir/a.md"
  printf '%s\n' "$dir"
}
run() { PATH="$TMP/bin:$PATH" "$HOOK" <<< "$(jq -cn --arg f "$1/a.md" '{tool_input:{file_path:$f}}')"; }

UNAVAILABLE="Prettier is configured but the project-local formatter is unavailable. Install dependencies and retry."

# Not opted in: silent, nothing runs.
plain=$(repo plain)
[[ $(run "$plain") == '{"suppressOutput": true}' ]] || fail "not opted in should suppress output"

# Opted in, no local binary: report it, never fall back to npx.
for kind in config devdep; do
  dir=$(repo "no-bin-$kind")
  if [[ $kind == config ]]; then printf '{}\n' > "$dir/.prettierrc"; else printf '{"devDependencies":{"prettier":"3"}}\n' > "$dir/package.json"; fi
  out=$(run "$dir")
  jq -e --arg m "$UNAVAILABLE" '.systemMessage == $m' <<< "$out" >/dev/null \
    || fail "opted in ($kind) without binary: $out"
done
[[ ! -e "$TMP/npx-called" ]] || fail "npx fallback was invoked"

# Opted in with a local binary: it formats the file.
withbin=$(repo with-bin)
printf '{}\n' > "$withbin/.prettierrc"
mkdir -p "$withbin/node_modules/.bin"
printf '#!/bin/sh\nshift\nprintf formatted > "$1"\n' > "$withbin/node_modules/.bin/prettier"
chmod +x "$withbin/node_modules/.bin/prettier"
[[ $(run "$withbin") == '{"suppressOutput": true}' ]] || fail "local binary run should suppress output"
[[ $(cat "$withbin/a.md") == formatted ]] || fail "local prettier was not run"

echo "OK prettier-format"
