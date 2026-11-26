#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=hook-lib.sh
if ! . "$(dirname "${BASH_SOURCE[0]}")/hook-lib.sh" 2>/dev/null; then
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"hook-lib.sh is missing; codex-dir-check.sh blocked the command. Re-run setup.sh."}}'
  exit 0
fi

INPUT=$(cat)
CWD=$(project_dir "$INPUT")

while IFS= read -r fp; do
  [[ -z "$fp" ]] && continue
  grep -qE '(^|/)\.codex(/|$)' <<< "$fp" || continue

  case "$fp" in
    /*) ABS="$fp" ;;
    *) ABS="$CWD/$fp" ;;
  esac

  if [[ "$ABS" == "$CWD/.codex" || "$ABS" == "$CWD/.codex/"* ]]; then
    continue
  fi

  grep -qE '(^|/)\.codex/(logs?|cache|shell_snapshots|\.tmp|skills/\.system)(/|$)' <<< "$fp" && continue
  deny "Accessing .codex-managed config requires explicit user confirmation. Retry only after the user confirms this exact Codex config change."
  exit 0
done < <(extract_paths "$INPUT")
