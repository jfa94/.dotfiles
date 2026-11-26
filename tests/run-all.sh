#!/usr/bin/env bash
# Runs every tests/*.sh (continuing past failures) and the prd-to-spec node
# tests, lists each failure, and exits nonzero if any failed.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
failed=()
count=0

for t in "$ROOT"/tests/*.sh; do
  case $(basename "$t") in run-all.sh|lib.sh) continue ;; esac
  count=$((count + 1))
  bash "$t" || failed+=("tests/$(basename "$t")")
done

count=$((count + 1))
node --test "$ROOT/.claude/skills/prd-to-spec/validate-tasks.test.mjs" || failed+=("prd-to-spec/validate-tasks.test.mjs")

echo "run-all: $count suites, ${#failed[@]} failed"
if [[ ${#failed[@]} -gt 0 ]]; then
  printf 'FAILED: %s\n' "${failed[@]}"
  exit 1
fi
