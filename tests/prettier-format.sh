#!/usr/bin/env bash
# Claude prettier-format.sh: format only opted-in repos with the project-local
# binary; never download a copy (Decision 11).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/tests/lib.sh"
HOOK="$ROOT/.claude/hooks/prettier-format.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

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
# The stub prettier records the physical directory it ran in.
stub() {
  mkdir -p "$1/node_modules/.bin"
  printf '#!/bin/sh\npwd -P > "%s/ran-in"\nshift\nprintf formatted > "$1"\n' "$TMP" > "$1/node_modules/.bin/prettier"
  chmod +x "$1/node_modules/.bin/prettier"
}
# A main checkout with a committed config and a worktree nested under it.
main_with_worktree() {
  local main
  main=$(repo "$1")
  printf '{}\n' > "$main/.prettierrc"
  git -C "$main" add a.md .prettierrc
  git -C "$main" -c user.name=t -c user.email=t@example.com commit -q -m init
  git -C "$main" worktree add -q .claude/worktrees/wt
  printf '%s\n' "$main"
}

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
stub "$withbin"
[[ $(cd "$TMP" && run "$withbin") == '{"suppressOutput": true}' ]] || fail "local binary run should suppress output"
[[ $(cat "$withbin/a.md") == formatted ]] || fail "local prettier was not run"
[[ $(cat "$TMP/ran-in") == "$(cd "$withbin" && pwd -P)" ]] || fail "local prettier did not run from the repo root"

# Worktree without node_modules: borrow the main checkout's binary, run from the worktree.
main=$(main_with_worktree wt-main)
stub "$main"
rm -f "$TMP/ran-in"
out=$(cd "$TMP" && run "$main/.claude/worktrees/wt")
[[ $out == '{"suppressOutput": true}' ]] || fail "worktree run should suppress output: $out"
[[ $(cat "$main/.claude/worktrees/wt/a.md") == formatted ]] || fail "worktree file was not formatted"
[[ $(cat "$TMP/ran-in") == "$(cd "$main/.claude/worktrees/wt" && pwd -P)" ]] || fail "prettier did not run from the worktree root"

# Same layout, no binary anywhere: report it.
main=$(main_with_worktree wt-nobin)
out=$(run "$main/.claude/worktrees/wt")
jq -e --arg m "$UNAVAILABLE" '.systemMessage == $m' <<< "$out" >/dev/null || fail "worktree without any binary: $out"

# Not a git repo: no fallback to a binary in the hook's own directory.
nongit="$TMP/non-git"
mkdir -p "$nongit"
printf 'x\n' > "$nongit/a.md"
printf '{}\n' > "$nongit/.prettierrc"
out=$(cd "$withbin" && run "$nongit")
jq -e --arg m "$UNAVAILABLE" '.systemMessage == $m' <<< "$out" >/dev/null || fail "non-git dir: $out"
[[ $(cat "$nongit/a.md") == x ]] || fail "non-git file was changed"

echo "OK prettier-format"
