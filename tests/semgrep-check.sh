#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PASS=0

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export STUB_DIR="$TMP/stub"
mkdir -p "$STUB_DIR"
# The hook caches under $TMPDIR; never touch the real temp directory.
CDIR="$TMP/cache"
mkdir -p "$CDIR"
cat > "$STUB_DIR/semgrep" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" > "$STUB_DIR/args"
printf '%s' "${FAKE_SEMGREP_JSON:-}"
exit "${FAKE_SEMGREP_RC:-0}"
EOF
chmod +x "$STUB_DIR/semgrep"

new_repo() {
  local dir=$1 branch=$2
  git init -q -b "$branch" "$dir"
  git -C "$dir" config user.email t@t.com
  git -C "$dir" config user.name t
  echo base > "$dir/README.md"
  git -C "$dir" add README.md
  git -C "$dir" commit -q -m init
}

# Feature commit: add a.ts, delete README.md.
add_feature_commit() {
  echo code > "$1/a.ts"
  git -C "$1" add a.ts
  git -C "$1" rm -q README.md
  git -C "$1" commit -q -m feature
}

# Prints "<decision>" and leaves the stub's argv in $STUB_DIR/args.
# Each run starts with an empty cache unless KEEP_CACHE is set.
run_hook() {
  local runtime=$1 repo=$2 cmd=${3:-git push} output
  rm -f "$STUB_DIR/args"
  [[ -n "${KEEP_CACHE:-}" ]] || rm -f "$CDIR"/semgrep-cache-*
  if [[ "$runtime" == claude ]]; then
    output=$(TMPDIR="$CDIR" CLAUDE_PROJECT_DIR="$repo" PATH="$STUB_DIR:$PATH" bash "$ROOT/.claude/hooks/semgrep-check.sh" \
      <<< "$(jq -cn --arg cwd "$repo" --arg c "$cmd" '{cwd:$cwd,tool_input:{command:$c}}')" 2>/dev/null)
  else
    output=$(TMPDIR="$CDIR" PATH="$STUB_DIR:$PATH" bash "$ROOT/.codex/hooks/semgrep-check.sh" \
      <<< "$(jq -cn --arg cwd "$repo" --arg c "$cmd" '{cwd:$cwd,tool_input:{command:$c}}')" 2>/dev/null)
  fi
  if [[ -n "$output" ]]; then
    jq -r '.hookSpecificOutput.permissionDecision' <<< "$output"
  else
    echo allow
  fi
}

check() {
  local name=$1 actual=$2 expected=$3
  [[ "$actual" == "$expected" ]] || { echo "FAIL $name: expected $expected, got $actual" >&2; exit 1; }
  PASS=$((PASS + 1))
}

cached() { find "$CDIR" -maxdepth 1 -name 'semgrep-cache-v3-*.json' -type f; }

# origin/main base, one deleted and one added file.
git init -q --bare -b main "$TMP/origin.git"
new_repo "$TMP/r1" main
git -C "$TMP/r1" remote add origin "$TMP/origin.git"
git -C "$TMP/r1" push -q origin main
add_feature_commit "$TMP/r1"

# Remote default is master, no origin/main.
git init -q --bare -b master "$TMP/origin-master.git"
new_repo "$TMP/r2" master
echo keep > "$TMP/r2/keep.ts"
git -C "$TMP/r2" add keep.ts
git -C "$TMP/r2" commit -q -m keep
git -C "$TMP/r2" remote add origin "$TMP/origin-master.git"
git -C "$TMP/r2" push -q origin master
add_feature_commit "$TMP/r2"

# Feature branch with unscanned changes: pushing it is not gated.
new_repo "$TMP/r4" feat
add_feature_commit "$TMP/r4"
mkdir -p "$TMP/r1/sub"

# No remote at all.
new_repo "$TMP/r3" main
add_feature_commit "$TMP/r3"
echo extra > "$TMP/r3/b.ts"
git -C "$TMP/r3" add b.ts
git -C "$TMP/r3" commit -q -m more

# Same HEAD and base as r1 at another path.
cp -R "$TMP/r1" "$TMP/r1copy"
# Two possible bases for the same HEAD.
new_repo "$TMP/r5" main
echo mid > "$TMP/r5/mid.ts"
git -C "$TMP/r5" add mid.ts
git -C "$TMP/r5" commit -q -m mid
add_feature_commit "$TMP/r5"
R5_ROOT=$(git -C "$TMP/r5" rev-list --max-parents=0 HEAD)
R5_MID=$(git -C "$TMP/r5" rev-parse HEAD~1)

CLEAN='{"results":[]}'
FOUND='{"results":[{"path":"a.ts"}]}'

for rt in claude codex; do
  export FAKE_SEMGREP_RC=0 FAKE_SEMGREP_JSON="$CLEAN"
  check "$rt clean scan allows" "$(run_hook $rt "$TMP/r1")" allow
  grep -qx 'a.ts' "$STUB_DIR/args" || { echo "FAIL $rt: a.ts not scanned" >&2; exit 1; }
  ! grep -qx 'README.md' "$STUB_DIR/args" || { echo "FAIL $rt: deleted file passed to semgrep" >&2; exit 1; }
  ! grep -qx -- '--error' "$STUB_DIR/args" || { echo "FAIL $rt: --error still passed" >&2; exit 1; }
  [[ -n "$(cached)" ]] || { echo "FAIL $rt: clean result not cached" >&2; exit 1; }
  PASS=$((PASS + 3))

  export FAKE_SEMGREP_RC=0 FAKE_SEMGREP_JSON="$FOUND"
  check "$rt findings deny" "$(run_hook $rt "$TMP/r1")" deny
  check "$rt subshell push triggers" "$(run_hook $rt "$TMP/r1" "(git push)")" deny
  check "$rt wrapped push triggers" "$(run_hook $rt "$TMP/r1" "env A=1 git push")" deny
  for cmd in "FOO=1 git push" 'A=1 B="x y" git push' "/usr/bin/git push" '\git push' \
    "if true; then git push; fi" "! git push"; do
    check "$rt '$cmd' triggers" "$(run_hook $rt "$TMP/r1" "$cmd")" deny
  done
  for cmd in "echo git push" "mygit push" "GIT_EDITOR=true ls"; do
    check "$rt '$cmd' does not trigger" "$(run_hook $rt "$TMP/r1" "$cmd")" allow
  done
  check "$rt spaced -C denies" "$(run_hook $rt "$TMP/r1" 'git -C "/my dir" push')" deny

  export FAKE_SEMGREP_RC=2 FAKE_SEMGREP_JSON="$CLEAN"
  if [[ "$rt" == claude ]]; then expected=allow; else expected=deny; fi
  check "$rt scan failure" "$(run_hook $rt "$TMP/r1")" "$expected"
  [[ -z "$(cached)" ]] || { echo "FAIL $rt: failed scan was cached" >&2; exit 1; }
  PASS=$((PASS + 1))

  export FAKE_SEMGREP_RC=0 FAKE_SEMGREP_JSON="$CLEAN"
  # r2 is on master, so name a protected destination explicitly.
  run_hook $rt "$TMP/r2" "git push origin HEAD:main" >/dev/null
  grep -qx 'a.ts' "$STUB_DIR/args" || { echo "FAIL $rt: changed file not scanned" >&2; exit 1; }
  ! grep -qx 'keep.ts' "$STUB_DIR/args" || { echo "FAIL $rt: origin/master base not used" >&2; exit 1; }
  PASS=$((PASS + 1))

  export FAKE_SEMGREP_RC=0 FAKE_SEMGREP_JSON="$FOUND"
  check "$rt feature-branch push skips the gate" "$(run_hook $rt "$TMP/r4" "git push -u origin feat")" allow
  [[ ! -e "$STUB_DIR/args" ]] || { echo "FAIL $rt: semgrep ran for a feature-branch push" >&2; exit 1; }
  check "$rt implicit feature push skips the gate" "$(run_hook $rt "$TMP/r4" "git push")" allow
  check "$rt subdirectory cwd still gated" "$(run_hook $rt "$TMP/r1/sub" "git push origin main")" deny
  PASS=$((PASS + 1))
  export FAKE_SEMGREP_RC=0 FAKE_SEMGREP_JSON="$CLEAN"
  # A target that cannot be entered is denied, never skipped.
  check "$rt nonexistent -C denies" "$(run_hook $rt "$TMP/r1" "git -C /nonexistent push origin main")" deny

  # Cache key and file handling.
  export KEEP_CACHE=1
  rm -f "$CDIR"/semgrep-cache-*
  : > "$CDIR/semgrep-cache-v2-old.json"
  : > "$CDIR/semgrep-cache-v3-000000000000-none-x.json"
  FAKE_SEMGREP_JSON="$CLEAN" run_hook $rt "$TMP/r1" >/dev/null
  check "$rt same HEAD in another repo does not share the cache" \
    "$(FAKE_SEMGREP_JSON="$FOUND" run_hook $rt "$TMP/r1copy")" deny
  check "$rt a repo's own cache survives another repo's run" \
    "$(FAKE_SEMGREP_JSON="$FOUND" run_hook $rt "$TMP/r1")" allow
  [[ -f "$CDIR/semgrep-cache-v2-old.json" && -f "$CDIR/semgrep-cache-v3-000000000000-none-x.json" ]] \
    || { echo "FAIL $rt: another repository's cache file was deleted" >&2; exit 1; }
  PASS=$((PASS + 1))

  rm -f "$CDIR"/semgrep-cache-*
  git -C "$TMP/r5" update-ref refs/remotes/origin/main "$R5_ROOT"
  FAKE_SEMGREP_JSON="$CLEAN" run_hook $rt "$TMP/r5" "git push origin main" >/dev/null
  git -C "$TMP/r5" update-ref refs/remotes/origin/main "$R5_MID"
  check "$rt same HEAD with another base does not reuse" \
    "$(FAKE_SEMGREP_JSON="$FOUND" run_hook $rt "$TMP/r5" "git push origin main")" deny
  [[ $(cached | wc -l) -eq 1 ]] || { echo "FAIL $rt: stale entry of the same repo kept: $(cached)" >&2; exit 1; }
  PASS=$((PASS + 1))

  rm -f "$CDIR"/semgrep-cache-*
  FAKE_SEMGREP_JSON="$CLEAN" run_hook $rt "$TMP/r1" >/dev/null
  name=$(cached)
  rm -f "$name"
  printf '%s' "$CLEAN" > "$TMP/victim"
  ln -s "$TMP/victim" "$name"
  check "$rt a symlinked cache is not read" "$(FAKE_SEMGREP_JSON="$FOUND" run_hook $rt "$TMP/r1")" deny
  [[ "$(cat "$TMP/victim")" == "$CLEAN" && -f "$name" && ! -L "$name" ]] \
    || { echo "FAIL $rt: cache write followed a symlink" >&2; exit 1; }
  rm -f "$name"
  mkdir -p "$TMP/victimdir"
  ln -s "$TMP/victimdir" "$name"
  FAKE_SEMGREP_JSON="$FOUND" run_hook $rt "$TMP/r1" >/dev/null
  [[ -z "$(ls -A "$TMP/victimdir")" && ! -L "$name" ]] \
    || { echo "FAIL $rt: cache write went through a directory symlink" >&2; exit 1; }
  PASS=$((PASS + 2))
  unset KEEP_CACHE

  run_hook $rt "$TMP/r3" >/dev/null
  for f in a.ts b.ts; do
    grep -qx "$f" "$STUB_DIR/args" || { echo "FAIL $rt: no-remote repo did not scan $f" >&2; exit 1; }
  done
  PASS=$((PASS + 1))
done

echo "semgrep-check: $PASS checks passed"
