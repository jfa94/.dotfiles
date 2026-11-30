#!/usr/bin/env bash
# Every hook script named in .claude/settings.json exists, the deny/ask gates
# block on hook failure, and none of them trips on a harmless payload.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SETTINGS="$ROOT/.claude/settings.json"
PASS=0
fail() { echo "FAIL $*" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

while IFS= read -r name; do
  [[ -x "$ROOT/.claude/hooks/$name" ]] || fail "settings.json names ~/.claude/hooks/$name, which is missing or not executable"
  PASS=$((PASS + 1))
done < <(jq -r '.hooks[][].hooks[].command' "$SETTINGS" | grep -oE '^~/\.claude/hooks/[^[:space:]]+' | sed 's#^~/\.claude/hooks/##' | sort -u)

GATES=(protected-files-check sql-readonly-check playwright-plan-guard compound-check
  dangerous-patterns-check npm-to-pnpm pre-commit-check pre-push-check semgrep-check)
EXPECTED=$(printf '%s\n' "${GATES[@]}" | sort)
BLOCKING=$(jq -r '.hooks.PreToolUse[].hooks[] | select(.onFailure == "block") | .command' "$SETTINGS" \
  | sed -E 's#^~/\.claude/hooks/##; s#\.sh$##' | sort)
[[ "$BLOCKING" == "$EXPECTED" ]] || fail "onFailure block must be set on exactly the nine gates; got: $BLOCKING"
[[ -z "$(jq -r '.hooks | to_entries[] | select(.key != "PreToolUse") | .value[].hooks[] | select(.onFailure) | .command' "$SETTINGS")" ]] \
  || fail "onFailure set outside PreToolUse"
PASS=$((PASS + 2))

PRECOMMIT_TIMEOUT=$(jq -r '.hooks.PreToolUse[].hooks[] | select(.command | endswith("pre-commit-check.sh")) | .timeout' "$SETTINGS")
[[ "$PRECOMMIT_TIMEOUT" == 600 ]] || fail "pre-commit-check.sh timeout must be 600; got: $PRECOMMIT_TIMEOUT"
PASS=$((PASS + 1))

PAYLOAD=$(jq -cn --arg cwd "$TMP" '{tool_name:"Bash",tool_input:{command:"true"},cwd:$cwd,permission_mode:"default"}')
for gate in "${GATES[@]}"; do
  rc=0
  out=$(CLAUDE_PROJECT_DIR="$TMP" "$ROOT/.claude/hooks/$gate.sh" <<< "$PAYLOAD" 2>/dev/null) || rc=$?
  [[ "$rc" -eq 0 ]] || fail "$gate exited $rc on a harmless payload"
  if [[ -n "$out" ]]; then
    decision=$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<< "$out") || fail "$gate printed non-JSON: $out"
    [[ "$decision" != deny && "$decision" != ask ]] || fail "$gate returned $decision on a harmless payload"
  fi
  PASS=$((PASS + 1))
done

echo "claude-hook-wiring: $PASS checks passed"
