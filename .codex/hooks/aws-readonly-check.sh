#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=hook-lib.sh
if ! . "$(dirname "${BASH_SOURCE[0]}")/hook-lib.sh" 2>/dev/null; then
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"hook-lib.sh is missing; aws-readonly-check.sh blocked the command. Re-run setup.sh."}}'
  exit 0
fi

INPUT=$(cat)
CMD=$(json_get "$INPUT" '.tool_input.command // empty')
[[ -z "$CMD" ]] && exit 0

set +e
read -r -a ARGS <<< "$CMD"
set -e

[[ "${ARGS[0]:-}" == "aws" ]] || exit 0

i=1
while [[ $i -lt ${#ARGS[@]} && "${ARGS[$i]}" == --* ]]; do
  case "${ARGS[$i]}" in
    --profile|--region|--output|--endpoint-url|--query|--cli-input-json)
      i=$((i + 2))
      ;;
    *)
      i=$((i + 1))
      ;;
  esac
done

SERVICE="${ARGS[$i]:-}"
OP="${ARGS[$((i + 1))]:-}"
[[ -n "$SERVICE" ]] || exit 0

# Approval routing lives in the execpolicy rules (aws-read.rules auto-allows
# enumerated reads; everything else prompts). This hook only enforces the
# secret-safety invariant: secret values must never enter the model context,
# so approving the prompt is not an option.
if [[ "$SERVICE" == "secretsmanager" ]]; then
  case "$OP" in
    get-secret-value|batch-get-secret-value)
      deny "Secret values must never enter the context. Use asm-exec with {{resolve:secretsmanager:secret-id:SecretString:json-key}} so the secret resolves at runtime."
      ;;
  esac
fi
REST=" ${ARGS[*]:$((i + 2))} "
if [[ "$SERVICE" == "ssm" ]]; then
  case "$OP" in
    get-parameter|get-parameters|get-parameters-by-path)
      case "$REST" in
        *" --with-decryption "*|*" --with-decryption="*)
          deny "Decrypted SSM parameter values must never enter the context."
          ;;
      esac
      ;;
  esac
fi
if [[ "$SERVICE" == "configure" && "$OP" == "get" ]] &&
  [[ "$(printf '%s' "$REST" | tr '[:upper:]' '[:lower:]')" == *secret* ]]; then
  deny "AWS secret keys must never enter the context."
fi
exit 0
