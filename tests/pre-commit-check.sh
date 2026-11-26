#!/usr/bin/env bash
# shellcheck disable=SC2016 # Command fixtures intentionally contain expansions.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# Runs every case against both runtimes' hooks (they share a drift-pinned block).
RUNTIME=${1:-}
if [[ -z "$RUNTIME" ]]; then
  bash "$0" claude
  exec bash "$0" codex
fi
HOOK="$ROOT/.$RUNTIME/hooks/pre-commit-check.sh"
PASS=0

SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT
git -C "$SCRATCH" init -q
git -C "$SCRATCH" config user.email t@t.com
git -C "$SCRATCH" config user.name t
echo readme > "$SCRATCH/README.md"
git -C "$SCRATCH" add README.md
git -C "$SCRATCH" commit -q -m init

# Optional 4th arg: project dir (default $SCRATCH); 5th: dir prepended to PATH.
assert_decision() {
  local name=$1 command=$2 expected=$3 dir=${4:-$SCRATCH} bin=${5:-} output decision
  output=$(PATH="${bin:+$bin:}$PATH" CLAUDE_PROJECT_DIR="$dir" "$HOOK" \
    <<< "$(jq -cn --arg c "$command" --arg d "$dir" '{cwd:$d,tool_input:{command:$c}}')" 2>/dev/null)
  if [[ -n "$output" ]]; then
    decision=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision')
  else
    decision=allow
  fi
  [[ "$decision" == "$expected" ]] || { echo "FAIL $name: expected $expected, got $decision: $output" >&2; exit 1; }
  PASS=$((PASS + 1))
}

# Assembled at runtime so this file doesn't trip the secret scan itself.
FAKE_AWS_KEY="AKIA$(printf 'IOSFODNN7EXAMPLE')"
PW_KEY="pass$(printf 'word')"

assert_decision "not a commit" "git status" allow

echo 'X=1' > "$SCRATCH/.env"
assert_decision "denies .env added in the same command" "git add .env && git commit -m x" deny
rm -f "$SCRATCH/.env"

echo hi > "$SCRATCH/notes.txt"
assert_decision "allows a plain file added in the same command" "git add . && git commit -m x" allow
rm -f "$SCRATCH/notes.txt"

assert_decision "fails closed on unresolvable git add args" 'git add $(cat l) && git commit -m x' deny
echo 'X=1' > "$SCRATCH/.env"
mkdir -p "$SCRATCH/sub"
echo 'X=1' > "$SCRATCH/sub/.env"
assert_decision "fails closed on a git add inside a cd subshell" "(cd sub && git add .env) && git commit -m x" deny
assert_decision "fails closed on a subshell git add" "(git add .env) && git commit -m x" deny
assert_decision "denies .env added in a brace group" "{ git add .env; } && git commit -m x" deny
assert_decision "fails closed on a git add split inside quotes" "git add 'a;b.txt' && git commit -m x" deny
assert_decision "denies .env added behind env" "env A=1 git add .env && git commit -m x" deny
assert_decision "denies .env added behind command" "command git add .env && git commit -m x" deny
assert_decision "fails closed on xargs git add" "printf .env | xargs git add && git commit -m x" deny
assert_decision "denies .env added by a git path" "/usr/bin/git add .env && git commit -m x" deny
assert_decision "denies .env added with git stage" "git stage .env && git commit -m x" deny
assert_decision "denies .env added behind an assignment" "FOO=1 git add .env && git commit -m x" deny
git -C "$SCRATCH" add .env
for cmd in "FOO=1 git commit -m x" 'A=1 B="x y" git commit -m x' "A='x y' git commit -m x" \
  "/usr/bin/git commit -m x" '\git commit -m x' "if true; then git commit -m x; fi" \
  "for i in 1; do git commit -m x; done" "if false; then :; else git commit -m x; fi" "! git commit -m x"; do
  assert_decision "triggers on: $cmd" "$cmd" deny
done
for cmd in "echo git commit" "mygit commit" "GIT_EDITOR=true ls" "echo then git commit"; do
  assert_decision "does not trigger on: $cmd" "$cmd" allow
done
assert_decision "triggers on a subshell commit" "(git commit -m x)" deny
assert_decision "triggers on a brace-group commit" "{ git commit -m x; }" deny
assert_decision "triggers on a wrapped commit" "env A=1 git commit -m x" deny
assert_decision "triggers on a commit with git global options" "git -c core.x=1 --no-pager  commit -m x" deny
assert_decision "ignores a quoted mention of git commit" 'grep -n "git commit" notes.md' allow
git -C "$SCRATCH" reset -q
rm -rf "$SCRATCH/.env" "$SCRATCH/sub"

mkdir -p "$SCRATCH/sub"
echo secret > "$SCRATCH/sub/id_rsa"
assert_decision "denies a key pulled in by git add ." "git add . && git commit -m x" deny
rm -rf "$SCRATCH/sub"

echo 'FOO=bar' > "$SCRATCH/.env.example"
assert_decision "allows .env.example" "git add .env.example && git commit -m x" allow
rm -f "$SCRATCH/.env.example"

# Secret paths at the repo root: git's relative paths have no leading slash.
for f in fake.pem id_rsa id_ed25519 id_ecdsa .envrc secrets/a.txt; do
  mkdir -p "$(dirname "$SCRATCH/$f")"
  echo secret > "$SCRATCH/$f"
  assert_decision "denies secret path $f" "git add ${f%%/*} && git commit -m x" deny
  rm -rf "${SCRATCH:?}/${f%%/*}"
done
echo 'ssh-ed25519 AAAA' > "$SCRATCH/id_ed25519.pub"
assert_decision "allows a public key" "git add id_ed25519.pub && git commit -m x" allow
rm -f "$SCRATCH/id_ed25519.pub"

echo "key = $FAKE_AWS_KEY" > "$SCRATCH/leak.txt"
assert_decision "denies an untracked secret value added in the same command" "git add leak.txt && git commit -m x" deny
rm -f "$SCRATCH/leak.txt"

echo "key = $FAKE_AWS_KEY" >> "$SCRATCH/README.md"
assert_decision "denies a secret in a tracked file committed with -am" "git commit -am x" deny
assert_decision "denies a secret committed with --all" "git commit --all -m x" deny
for cmd in "git commit -a;" "git commit -a&&true" "(git commit -a)" 'git commit -am"x"' 'git commit "-a" -m x' \
  "git commit '--all' -m x"; do
  assert_decision "treats as commit-all: $cmd" "$cmd" deny
done
assert_decision "ignores unstaged changes without -a" "git commit -m x" allow
assert_decision "does not treat --amend as -a" "git commit --amend -m x" allow
git -C "$SCRATCH" checkout -q -- README.md

# Claude's generic password patterns skip test files; Codex scans them too.
mkdir -p "$SCRATCH/tests"
echo "const $PW_KEY = \"hunter2hunter2\"" > "$SCRATCH/tests/a.test.ts"
if [[ "$RUNTIME" == claude ]]; then expected=allow; else expected=deny; fi
assert_decision "password fixture in a test file" "git add tests && git commit -m x" "$expected"
echo "const $PW_KEY = \"hunter2hunter2\"" > "$SCRATCH/config.ts"
assert_decision "denies a password literal in source" "git add config.ts && git commit -m x" deny
rm -rf "$SCRATCH/tests" "$SCRATCH/config.ts"

# Quoted env(NAME) values are references, not secrets; anything else still denies.
SK_KEY="secret_$(printf 'key')"
env_case() {
  printf '%b\n' "$3" > "$SCRATCH/config.toml"
  assert_decision "$1" "git add config.toml && git commit -m x" "$2"
  rm -f "$SCRATCH/config.toml"
}
env_case "denies a $SK_KEY literal" deny "$SK_KEY = \"hunter2hunter2\""
env_case "denies a literal beside an env reference" deny "$PW_KEY = \"env(DB_PASSWORD)\" $SK_KEY = \"hunter2hunter2\""
env_case "denies a value that only starts with an env reference" deny "$PW_KEY = \"env(DB_PASSWORD) extra\""
env_case "denies a vendor token inside env()" deny "key = \"env($FAKE_AWS_KEY)\""
env_case "denies a literal after a non-UTF-8 line" deny "name = \"caf\\0351\"\n$PW_KEY = \"hunter2hunter2\""
env_case "allows env references" allow "s3_$SK_KEY = \"env(S3_SECRET_KEY)\"\n# $SK_KEY = \"env(SECRET_VALUE)\""
env_case "allows a single-quoted env reference" allow "$PW_KEY = 'env(DB_PASSWORD)'"

# Fake scanners: one reports a finding only for MARKER (no regex sweep matches it),
# the other always fails.
MARKER=th-marker-7f3a
mkdir -p "$SCRATCH/.bin-marker" "$SCRATCH/.bin-fail"
printf '#!/bin/sh\ngrep -q %s "$2" && echo "{}"\nexit 0\n' "$MARKER" > "$SCRATCH/.bin-marker/trufflehog"
printf '#!/bin/sh\necho boom >&2\nexit 1\n' > "$SCRATCH/.bin-fail/trufflehog"
chmod +x "$SCRATCH/.bin-marker/trufflehog" "$SCRATCH/.bin-fail/trufflehog"
printf '.bin-*/\n' > "$SCRATCH/.git/info/exclude"

# Paths from git are repo-root relative; the hook must resolve them from a subdirectory.
mkdir -p "$SCRATCH/sub"
echo "key = $FAKE_AWS_KEY" > "$SCRATCH/sub/k.txt"
assert_decision "denies a secret added from a subdirectory" "git add k.txt && git commit -m x" deny "$SCRATCH/sub"
echo hi > "$SCRATCH/sub/k.txt"
assert_decision "allows a plain file added from a subdirectory" "git add k.txt && git commit -m x" allow "$SCRATCH/sub"
echo "const $PW_KEY = \"hunter2hunter2\"" > "$SCRATCH/sub/c.ts"
git -C "$SCRATCH" add sub/c.ts
assert_decision "denies a staged password literal from a subdirectory" "git commit -m x" deny "$SCRATCH/sub"
git -C "$SCRATCH" reset -q
echo "key = $FAKE_AWS_KEY" >> "$SCRATCH/README.md"
assert_decision "denies a root secret committed with -am from a subdirectory" "git commit -am x" deny "$SCRATCH/sub"
git -C "$SCRATCH" checkout -q -- README.md
rm -rf "$SCRATCH/sub"

# Staged and re-added: both the index and the worktree version are scanned.
echo clean > "$SCRATCH/f.txt"
git -C "$SCRATCH" add f.txt
echo "$MARKER" > "$SCRATCH/f.txt"
assert_decision "scans the worktree version of a re-added staged file" \
  "git add f.txt && git commit -m x" deny "$SCRATCH" "$SCRATCH/.bin-marker"
git -C "$SCRATCH" add f.txt
echo clean > "$SCRATCH/f.txt"
assert_decision "scans the index version when -a over-matches the message" \
  'git commit -m "fix -a thing"' deny "$SCRATCH" "$SCRATCH/.bin-marker"
git -C "$SCRATCH" reset -q
rm -f "$SCRATCH/f.txt"

# A staged list larger than a pipe buffer must not break the membership test.
BIG="$SCRATCH/$(printf 'd%.0s' {1..200})/$(printf 'e%.0s' {1..200})/$(printf 'f%.0s' {1..200})"
mkdir -p "$BIG"
for i in $(seq -w 1 400); do echo clean > "$BIG/$i.txt"; done
echo "$MARKER" > "$BIG/001.txt"
git -C "$SCRATCH" add -- "$BIG"
assert_decision "scans every file in a large staged list" "git commit -m x" deny "$SCRATCH" "$SCRATCH/.bin-marker"
git -C "$SCRATCH" reset -q
rm -rf "$SCRATCH/dd"*

echo hi > "$SCRATCH/notes.txt"
assert_decision "fails closed when the scanner errors" \
  "git add notes.txt && git commit -m x" deny "$SCRATCH" "$SCRATCH/.bin-fail"
rm -f "$SCRATCH/notes.txt"

assert_decision "fails closed when the project dir is missing" "git commit -m x" deny "$SCRATCH/missing"

# Submodule pointers and symlinks commit no scannable content.
git -C "$SCRATCH" update-index --add --cacheinfo "160000,1111111111111111111111111111111111111111,nested"
assert_decision "allows a staged submodule pointer" "git commit -m x" allow
git -C "$SCRATCH" reset -q

ln -s nowhere "$SCRATCH/link"
assert_decision "allows a dangling symlink" "git add link && git commit -m x" allow
rm -f "$SCRATCH/link"

# Type change: a committed symlink replaced by a regular file holding a secret.
ln -s README.md "$SCRATCH/tl"
git -C "$SCRATCH" add tl
git -C "$SCRATCH" commit -q -m tl
rm "$SCRATCH/tl"
echo "key = $FAKE_AWS_KEY" > "$SCRATCH/tl"
git -C "$SCRATCH" add tl
assert_decision "denies a secret in a staged type-changed file" "git commit -m x" deny
git -C "$SCRATCH" reset -q
assert_decision "denies a secret in a type-changed file added in the command" "git add tl && git commit -m x" deny
assert_decision "denies a secret in a type-changed file committed with -a" "git commit -am x" deny
rm "$SCRATCH/tl"
git -C "$SCRATCH" checkout -q -- tl

# Non-ASCII names staged beforehand reach the hook through --name-only, not the dry run.
echo hi > "$SCRATCH/café.md"
git -C "$SCRATCH" add café.md
assert_decision "allows a staged non-ASCII file name" "git commit -m x" allow
git -C "$SCRATCH" reset -q
rm -f "$SCRATCH/café.md"
echo "const $PW_KEY = \"hunter2hunter2\"" > "$SCRATCH/café.ts"
git -C "$SCRATCH" add café.ts
assert_decision "denies a password literal in a staged non-ASCII source file" "git commit -m x" deny
git -C "$SCRATCH" reset -q
rm -f "$SCRATCH/café.ts"

# The payload cwd (here a linked worktree) decides the repository, not the session root.
WT_ROOT=$(mktemp -d)
git -C "$SCRATCH" worktree add -q "$WT_ROOT/wt" -b wt-branch
assert_session() {
  local name=$1 command=$2 expected=$3 cwd=$4 project=$5 output decision=allow
  output=$(CLAUDE_PROJECT_DIR="$project" "$HOOK" \
    <<< "$(jq -cn --arg c "$command" --arg d "$cwd" '{cwd:$d,tool_input:{command:$c}}')" 2>/dev/null)
  [[ -z "$output" ]] || decision=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision')
  [[ "$decision" == "$expected" ]] || { echo "FAIL $name: expected $expected, got $decision: $output" >&2; exit 1; }
  PASS=$((PASS + 1))
}
echo 'X=1' > "$WT_ROOT/wt/.env"
git -C "$WT_ROOT/wt" add -f .env
assert_session "scans the worktree named by the payload cwd" "git commit -m x" deny "$WT_ROOT/wt" "$SCRATCH"
git -C "$WT_ROOT/wt" reset -q
echo 'X=1' > "$SCRATCH/.env"
git -C "$SCRATCH" add -f .env
assert_session "ignores a secret staged only in the session root" "git commit -m x" allow "$WT_ROOT/wt" "$SCRATCH"
assert_session "git -C relative to the payload cwd" "git -C ../wt commit -m x" allow "$WT_ROOT/wt" "$SCRATCH"
assert_session "quoted git -C value" "git -C \"$WT_ROOT/wt\" commit -m x" allow "$SCRATCH" "$SCRATCH"
git -C "$SCRATCH" reset -q
rm -f "$SCRATCH/.env"
git -C "$SCRATCH" worktree remove --force "$WT_ROOT/wt"
rm -rf "$WT_ROOT"

# Last: commits a nested repo, then advances it so -a lists the submodule.
git init -q "$SCRATCH/mod"
git -C "$SCRATCH/mod" -c user.email=t@t.com -c user.name=t commit -q --allow-empty -m one
git -C "$SCRATCH" add mod 2>/dev/null
git -C "$SCRATCH" commit -q -m mod
git -C "$SCRATCH/mod" -c user.email=t@t.com -c user.name=t commit -q --allow-empty -m two
assert_decision "allows -a over an advanced submodule" "git commit -am x" allow

echo "pre-commit-check ($RUNTIME): $PASS checks passed"
