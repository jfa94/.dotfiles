#!/usr/bin/env bash
# Router: the gate lives in .claude/hooks (shared). Deny if it cannot be found.
SHARED="$(dirname "${BASH_SOURCE[0]}")/../../.claude/hooks/compound-check.sh"
if [[ ! -r "$SHARED" ]]; then
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Shared hook compound-check.sh is missing; command blocked. Re-run setup.sh."}}'
  exit 0
fi
exec bash "$SHARED" codex
