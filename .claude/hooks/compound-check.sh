#!/bin/bash
set -euo pipefail
# Shared by both runtimes: .codex/hooks/compound-check.sh runs this with "codex".
RUNTIME=${1:-claude}
CMD=$(jq -r '.tool_input.command // empty' 2>/dev/null) || CMD=""
[ -n "$CMD" ] || exit 0
# Normalize newlines to ';' (multiline commands chain the same way), then strip
# quoted strings so operators inside quotes don't trigger false positives.
STRIPPED=$(printf '%s' "$CMD" | tr '\n' ';' | sed -E 's/"[^"]*"//g' | sed -E "s/'[^']*'//g")
# Block cd/pushd + git/gh compound in either order, via any chaining operator (&&, ;, ||, &).
# Word boundary before cd avoids false positives on argocd/etcd/--cd-style tokens.
grep -qE '((^|[^[:alnum:]_-])(cd|pushd)[[:space:]]+[^[:space:]]+.*(&&|;|\|\||&).*\b(git|gh)\b|\b(git|gh)\b.*(&&|;|\|\||&).*(^|[^[:alnum:]_-])(cd|pushd)[[:space:]]+[^[:space:]]+)' <<< "$STRIPPED" || exit 0
if [ "$RUNTIME" = codex ]; then
  R='cd plus git/gh compound command blocked. Set the exec tool workdir to the repository and run an ordinary git/gh command (for example, git status) so approval rules apply.'
else
  R='cd + git/gh compound detected. Use git -C <dir> <cmd> (or gh -R <repo>) instead so permission rules apply.'
fi
jq -cn --arg r "$R" \
  '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":$r}}'
