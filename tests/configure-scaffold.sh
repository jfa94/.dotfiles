#!/usr/bin/env bash
# Verifies ts/configure.sh merges the template `scripts` into the target
# package.json (honoring skip vs replace mode) and calls `pnpm add -D` with
# the template's dependency names/pins verbatim, so new projects resolve
# current versions at scaffold time. Also guards the shared configs against
# drifting between the frontend/ and node/ buckets. pnpm is stubbed,
# so nothing is installed and no network is touched. Run manually:
#   bash tests/configure-scaffold.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURE="$SCRIPT_DIR/ts/configure.sh"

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
if [[ "$*" == "--version" ]]; then echo 11.0.0; fi
if [[ "${*: -2}" == "run ${FAIL_CHECK:-never}" ]]; then exit 1; fi
STUB
chmod +x "$WORK/bin/pnpm"

new_target() {
  local dir="$1" pkg="$2"
  mkdir -p "$dir"
  printf '%s\n' "$pkg" > "$dir/package.json"
}

for stack in frontend node; do
  SCAFFOLD="$SCRIPT_DIR/ts/$stack/package.scaffold.json"
  W="$WORK/$stack"

  # --- Scenario A: existing project — scripts merged, deps via pnpm, smoke skipped ---
  TARGET="$W/fresh"
  new_target "$TARGET" '{"name":"scaffold-test","version":"1.0.0"}'
  : > "$PNPM_RECORD"
  out="$(PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" 2>&1)"

  grep -q '"quality"' "$TARGET/package.json" || err "$stack A: scripts not merged (no quality script)"
  grep -q '"typecheck"' "$TARGET/package.json" || err "$stack A: scripts not merged (no typecheck script)"
  # devDependencies must NOT be written by the merge — pnpm owns them.
  if grep -q '"devDependencies"' "$TARGET/package.json"; then
    err "$stack A: devDependencies unexpectedly merged into package.json (should be installed via pnpm)"
  fi
  # pnpm add -D called with exactly the template's names/pins, in order.
  # Match ignores the "--dir <path>" prefix so temp-path canonicalization can't flake it.
  # configure.sh also calls `pnpm --version` (to pin packageManager) before add -D,
  # so pick the recorded line by content rather than assuming it's the first call.
  expected_names="$(node -e "const s=require('$SCAFFOLD');process.stdout.write((s.scaffoldDevDependencies||[]).join(' '))")"
  recorded="$(grep -m1 ' add -D ' "$PNPM_RECORD" 2>/dev/null || true)"
  if [[ "$recorded" != "--dir "*" add -D $expected_names" ]]; then
    err "$stack A: pnpm argv mismatch
  expected: --dir <target> add -D $expected_names
  actual:   $recorded"
  fi
  [[ "$out" == *"Smoke test: skipped (no src/)"* ]] || err "$stack A: expected smoke-skip message in output"
  cmp -s "$SCRIPT_DIR/ts/gitignore" "$TARGET/.gitignore" || err "$stack A: target .gitignore is not ts/gitignore"
  grep -q '"engines"' "$TARGET/package.json" && err "$stack A: engines added to an existing package.json"

  # --- Scenario N: no package.json — one is created, 4-space indented, no engines ---
  TARGET="$W/new"
  mkdir -p "$TARGET"
  PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" >/dev/null 2>&1
  node -e "
const fs = require('fs')
const raw = fs.readFileSync('$TARGET/package.json', 'utf8')
const pkg = JSON.parse(raw)
if (raw !== JSON.stringify(pkg, null, 4) + '\n') process.exit(1)
if (pkg.packageManager !== 'pnpm@11.0.0' || 'engines' in pkg) process.exit(1)
" || err "$stack N: new package.json must be 4-space indented with exact packageManager and no engines"

  # --- Scenario E: existing engines left untouched ---
  TARGET="$W/engines"
  new_target "$TARGET" '{"name":"t","engines":{"node":">=20"}}'
  PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" >/dev/null 2>&1
  node -e "process.exit(require('$TARGET/package.json').engines.node === '>=20' ? 0 : 1)" \
    || err "$stack E: existing engines.node changed"

  # --- Scenario B: existing script + skip mode — existing wins, new keys still added ---
  TARGET="$W/skipmode"
  new_target "$TARGET" '{"name":"t","version":"1.0.0","scripts":{"test":"custom-test"}}'
  : > "$PNPM_RECORD"
  CONFIGURE_MODE=skip PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" >/dev/null 2>&1
  grep -q '"test": "custom-test"' "$TARGET/package.json" || err "$stack B: skip mode overwrote existing test script"
  grep -q '"quality"' "$TARGET/package.json" || err "$stack B: skip mode failed to add scaffold-only scripts"

  # --- Scenario C: existing script + replace (default) — scaffold wins, report emitted ---
  TARGET="$W/replacemode"
  new_target "$TARGET" '{"name":"t","version":"1.0.0","scripts":{"test":"custom-test"}}'
  : > "$PNPM_RECORD"
  errout="$(PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" 2>&1 >/dev/null)"
  grep -q '"test": "vitest run"' "$TARGET/package.json" || err "$stack C: replace mode kept existing test script"
  [[ "$errout" == *"Overwrote existing scripts: test"* ]] || err "$stack C: missing overwritten-keys report (stderr: $errout)"

  # --- Smoke test exit status ---
  for check in typecheck lint success; do
    TARGET="$W/validation-$check"
    new_target "$TARGET" '{"name":"validation","version":"1.0.0"}'
    mkdir -p "$TARGET/src"
    status=0
    out=$(FAIL_CHECK="$check" PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" 2>&1) || status=$?
    if [[ "$check" == success ]]; then
      [[ "$status" == 0 && "$out" == *"Smoke test: ok"* ]] || err "$stack: successful validation failed"
    else
      [[ "$status" == 1 && "$out" == *"Smoke test: FAILED"* && "$out" == *'=== Summary ==='* ]] || err "$stack: $check failure status/summary missing"
    fi
  done

  # One backup generation, with disclosure before the old generation is removed.
  TARGET="$W/backup"
  new_target "$TARGET" '{"name":"backup"}'
  printf 'current\n' > "$TARGET/tsconfig.json"
  printf 'old backup\n' > "$TARGET/tsconfig.json.bak"
  out=$(CONFIGURE_MODE=replace PATH="$WORK/bin:$PATH" bash "$CONFIGURE" "$stack" "$TARGET" 2>&1)
  [[ "$out" == *"Replacing existing backup $TARGET/tsconfig.json.bak"* ]] || err "$stack: backup replacement not disclosed"
  [[ $(cat "$TARGET/tsconfig.json.bak") == current ]] || err "$stack: backup does not retain previous file"
  [[ ! -e "$TARGET/tsconfig.json.bak.bak" ]] || err "$stack: more than one backup generation retained"
done

# --- Bucket sync: intentionally-identical configs must not drift ---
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

# Pins: TypeScript 7 breaks typescript-eslint/Stryker/depcruise. Frontend holds
# eslint 9 (and @eslint/js to match) until eslint-plugin-react, jsx-a11y and
# import support eslint 10. Bare 'pnpm audit' in a script runs pnpm's builtin.
pin_check() {
  local stack=$1 deps=$2
  # shellcheck disable=SC2086 # one argument per dependency
  node -e "
const s = require('$SCRIPT_DIR/ts/$stack/package.scaffold.json')
const missing = process.argv.slice(1).filter((d) => !s.scaffoldDevDependencies.includes(d))
if (missing.length) { console.error(missing.join(' ')); process.exit(1) }
if (!s.scripts.quality.includes('pnpm run audit')) process.exit(1)
" $deps || err "$stack scaffold: expected exact specifiers [$deps] and quality calling 'pnpm run audit'"
}
pin_check frontend 'typescript@^6 eslint@^9 @eslint/js@^9 @types/node eslint-import-resolver-typescript'
pin_check node 'typescript@^6 eslint @eslint/js @types/node'
for stack in frontend node; do
  node -e "
const d = require('$SCRIPT_DIR/ts/$stack/package.scaffold.json').scaffoldDevDependencies
const names = d.map((x) => x.replace(/(.)@.*/, '\$1'))
process.exit(names.length === new Set(names).size ? 0 : 1)
" || err "$stack scaffold: a dependency is listed twice"
done
node -e "
const s = require('$SCRIPT_DIR/ts/node/package.scaffold.json')
process.exit(s.scaffoldDevDependencies.some((d) => /^eslint@/.test(d)) ? 1 : 0)
" || err "node scaffold: eslint must be unpinned"

# Static template checks.
FE_ESLINT="$SCRIPT_DIR/ts/frontend/eslint.config.mjs"
grep -q "'import/resolver'" "$FE_ESLINT" || err "frontend eslint: no import resolver (boundaries never fires)"
grep -q "'boundaries/no-unknown-dependencies'" "$FE_ESLINT" || err "frontend eslint: missing boundaries/no-unknown-dependencies"
grep -q "'boundaries/no-unknown'" "$FE_ESLINT" && err "frontend eslint: deprecated boundaries/no-unknown still present"
for stack in frontend node; do
  grep -q '"vitest/globals"' "$SCRIPT_DIR/ts/$stack/tsconfig.json" || err "$stack tsconfig: types must list vitest/globals"
done

if [[ "$fail" -eq 0 ]]; then
  echo "OK"
  exit 0
fi
exit 1
