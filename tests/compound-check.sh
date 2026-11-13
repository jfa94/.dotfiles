#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# Runs every case against both runtimes' compound-check hooks.
RUNTIME=${1:-}
if [[ -z "$RUNTIME" ]]; then
  bash "$0" claude
  exec bash "$0" codex
fi
HOOK="$ROOT/.$RUNTIME/hooks/compound-check.sh"
PASS=0

assert_decision() {
  local name=$1 command=$2 expected=$3 output decision
  output=$(CLAUDE_PROJECT_DIR=/tmp "$HOOK" \
    <<< "$(jq -cn --arg c "$command" '{cwd:"/tmp",tool_input:{command:$c}}')" 2>/dev/null)
  if [[ -n "$output" ]]; then
    decision=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision')
  else
    decision=allow
  fi
  [[ "$decision" == "$expected" ]] || { echo "FAIL $RUNTIME / $name: expected $expected, got $decision: $output" >&2; exit 1; }
  PASS=$((PASS + 1))
}

assert_decision "cd then git" "cd /tmp && git status" deny
assert_decision "git then cd" "git status && cd /tmp" deny
assert_decision "cd and git on separate lines" $'cd /tmp\ngit status' deny
# Heredoc bodies fed to a shell execute, so they must stay in scope.
assert_decision "heredoc piped to bash" $'bash <<\'EOF\'\ncd /tmp\ngit status\nEOF' deny
assert_decision "git -C" "git -C /tmp status" allow
assert_decision "cd without git" "cd /tmp && ls" allow
assert_decision "quoted compound text" 'echo "cd /tmp && git status"' allow
# Accepted false positive (heredoc written to a file); see docs/reference/codex-claude-parity.md.
assert_decision "heredoc written to a file" $'cat > /tmp/x.sh <<\'EOF\'\ncd /tmp\ngit status\nEOF' deny

echo "compound-check ($RUNTIME): $PASS checks passed"
