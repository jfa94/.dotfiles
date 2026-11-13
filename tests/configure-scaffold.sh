#!/usr/bin/env bash
# Verifies ts/configure.sh merges the template `scripts` into the target
# package.json (honoring skip vs replace mode) and calls `pnpm add -D` with
# the template's dependency names/pins verbatim, so new projects resolve
# latest at scaffold time. Also guards the shared configs against drifting
# between the frontend/ and node/ buckets. pnpm is stubbed,
# so nothing is installed and no network is touched. Run manually:
#   bash tests/configure-scaffold.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURE="$SCRIPT_DIR/ts/configure.sh"
FRONTEND_SCAFFOLD="$SCRIPT_DIR/ts/frontend/package.scaffold.json"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail=0
err() { echo "FAIL: $*" >&2; fail=1; }

# Stub pnpm: record argv, install nothing.
mkdir -p "$WORK/bin"
export PNPM_RECORD="$WORK/pnpm-argv"
cat > "$WORK/bin/pnpm" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$PNPM_RECORD"
if [[ "${*: -2}" == "run ${FAIL_CHECK:-never}" ]]; then exit 1; fi
STUB
chmod +x "$WORK/bin/pnpm"

new_target() {
  local dir="$1" pkg="$2"
  mkdir -p "$dir"
  printf '%s\n' "$pkg" > "$dir/package.json"
}

# --- Scenario A: fresh project — scripts merged, deps via pnpm, smoke skipped ---
TARGET="$WORK/fresh"
new_target "$TARGET" '{"name":"scaffold-test","version":"1.0.0"}'
: > "$PNPM_RECORD"
out="$(PATH="$WORK/bin:$PATH" bash "$CONFIGURE" frontend "$TARGET" 2>&1)"

grep -q '"quality"' "$TARGET/package.json" || err "A: scripts not merged (no quality script)"
grep -q '"typecheck"' "$TARGET/package.json" || err "A: scripts not merged (no typecheck script)"
# devDependencies must NOT be written by the merge — pnpm owns them.
if grep -q '"devDependencies"' "$TARGET/package.json"; then
  err "A: devDependencies unexpectedly merged into package.json (should be installed via pnpm)"
fi
# pnpm add -D called with exactly the template's names/pins, in order.
# Match ignores the "--dir <path>" prefix so temp-path canonicalization can't flake it.
# configure.sh also calls `pnpm --version` (to pin packageManager) before add -D,
# so pick the recorded line by content rather than assuming it's the first call.
expected_names="$(node -e "const s=require('$FRONTEND_SCAFFOLD');process.stdout.write((s.scaffoldDevDependencies||[]).join(' '))")"
recorded="$(grep -m1 ' add -D ' "$PNPM_RECORD" 2>/dev/null || true)"
if [[ "$recorded" != "--dir "*" add -D $expected_names" ]]; then
  err "A: pnpm argv mismatch
  expected: --dir <target> add -D $expected_names
  actual:   $recorded"
fi
[[ "$out" == *"Smoke test: skipped (no src/)"* ]] || err "A: expected smoke-skip message in output"

# --- Scenario B: existing script + skip mode — existing wins, new keys still added ---
TARGET="$WORK/skipmode"
new_target "$TARGET" '{"name":"t","version":"1.0.0","scripts":{"test":"custom-test"}}'
: > "$PNPM_RECORD"
CONFIGURE_MODE=skip PATH="$WORK/bin:$PATH" bash "$CONFIGURE" frontend "$TARGET" >/dev/null 2>&1
grep -q '"test": "custom-test"' "$TARGET/package.json" || err "B: skip mode overwrote existing test script"
grep -q '"quality"' "$TARGET/package.json" || err "B: skip mode failed to add scaffold-only scripts"

# --- Scenario C: existing script + replace (default) — scaffold wins, report emitted ---
TARGET="$WORK/replacemode"
new_target "$TARGET" '{"name":"t","version":"1.0.0","scripts":{"test":"custom-test"}}'
: > "$PNPM_RECORD"
errout="$(PATH="$WORK/bin:$PATH" bash "$CONFIGURE" frontend "$TARGET" 2>&1 >/dev/null)"
grep -q '"test": "vitest run"' "$TARGET/package.json" || err "C: replace mode kept existing test script"
[[ "$errout" == *"Overwrote existing scripts: test"* ]] || err "C: missing overwritten-keys report (stderr: $errout)"

# --- Bucket sync: intentionally-identical configs must not drift ---
for check in typecheck lint success; do
  TARGET="$WORK/validation-$check"
  new_target "$TARGET" '{"name":"validation","version":"1.0.0"}'
  mkdir -p "$TARGET/src"
  status=0
  out=$(FAIL_CHECK="$check" PATH="$WORK/bin:$PATH" bash "$CONFIGURE" frontend "$TARGET" 2>&1) || status=$?
  if [[ "$check" == success ]]; then
    [[ "$status" == 0 && "$out" == *"Smoke test: ok"* ]] || err 'successful validation failed'
  else
    [[ "$status" == 1 && "$out" == *"Smoke test: FAILED"* && "$out" == *'=== Summary ==='* ]] || err "$check failure status/summary missing"
  fi
done

# One backup generation, with disclosure before the old generation is removed.
TARGET="$WORK/backup"
new_target "$TARGET" '{"name":"backup"}'
printf 'current\n' > "$TARGET/tsconfig.json"
printf 'old backup\n' > "$TARGET/tsconfig.json.bak"
out=$(CONFIGURE_MODE=replace PATH="$WORK/bin:$PATH" bash "$CONFIGURE" frontend "$TARGET" 2>&1)
[[ "$out" == *"Replacing existing backup $TARGET/tsconfig.json.bak"* ]] || err 'backup replacement not disclosed'
[[ $(cat "$TARGET/tsconfig.json.bak") == current ]] || err 'backup does not retain previous file'
[[ ! -e "$TARGET/tsconfig.json.bak.bak" ]] || err 'more than one backup generation retained'

cmp -s "$SCRIPT_DIR/ts/frontend/.prettierignore" "$SCRIPT_DIR/ts/node/.prettierignore" \
  || err "bucket drift: ts/frontend/.prettierignore != ts/node/.prettierignore"
# Stryker configs differ only by frontend's .tsx mutate globs.
node -e "
const [f, n] = ['frontend', 'node'].map((s) => require('$SCRIPT_DIR/ts/' + s + '/.stryker.config.json'))
const tsx = ['src/**/*.tsx', '!src/**/*.test.tsx', '!src/**/*.spec.tsx']
if (!tsx.every((g) => f.mutate.includes(g))) process.exit(1)
f.mutate = f.mutate.filter((g) => !tsx.includes(g))
process.exit(JSON.stringify(f) === JSON.stringify(n) ? 0 : 1)
" || err "bucket drift: ts/frontend/.stryker.config.json differs from ts/node beyond the .tsx mutate globs"

# Pins: TypeScript 7 breaks typescript-eslint/Stryker/depcruise; bare
# 'pnpm audit' inside a script runs pnpm's builtin, not the audit script.
for stack in frontend node; do
  node -e "
const s = require('$SCRIPT_DIR/ts/$stack/package.scaffold.json')
if (s.scaffoldDevDependencies.includes('typescript')) process.exit(1)
if (!s.scripts.quality.includes('pnpm run audit')) process.exit(1)
" || err "$stack scaffold: typescript must be pinned and quality must call 'pnpm run audit'"
done

if [[ "$fail" -eq 0 ]]; then
  echo "OK"
  exit 0
fi
exit 1
