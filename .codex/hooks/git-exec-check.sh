#!/usr/bin/env bash
set -uo pipefail

# shellcheck source=hook-lib.sh
if ! . "$(dirname "${BASH_SOURCE[0]}")/hook-lib.sh" 2>/dev/null; then
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"hook-lib.sh is missing; git-exec-check.sh blocked the command. Re-run setup.sh."}}'
  exit 0
fi

INPUT=$(cat)
CMD=$(json_get "$INPUT" '.tool_input.command // empty')
[[ -z "$CMD" ]] && exit 0

# Options that make git run an arbitrary program; prefix rules cannot match them
# in arbitrary positions or as --opt=value. Same patterns as the Claude
# dangerous-patterns hook (parity-checked by tests/codex-parity.sh).
JOINED=${CMD//$'\\\n'/}
STRIPPED=${JOINED//[\'\"\\]/}
GIT='git([[:space:]]+-[^[:space:]]*([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+'
ARGS='([^;&|]*[[:space:]])?'
for PAT in \
  "${GIT}rebase[[:space:]]${ARGS}--ex" \
  "${GIT}rebase[[:space:]]${ARGS}-[a-zA-Z]*x" \
  "${GIT}fetch[[:space:]]${ARGS}--upl" \
  "${GIT}ls-remote[[:space:]]${ARGS}--(u|exe)" \
  "${GIT}push[[:space:]]${ARGS}--(rece|e)"; do
  if grep -qE "$PAT" <<< "$JOINED" || grep -qE "$PAT" <<< "$STRIPPED"; then
    deny "git option executes an arbitrary command — run it manually"
    exit 0
  fi
done
