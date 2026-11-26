#!/bin/bash
set -uo pipefail
# Shared by both runtimes: .codex/hooks/pre-push-check.sh runs this with "codex".
RUNTIME=${1:-claude}
PAYLOAD=$(cat)
CMD=$(jq -r '.tool_input.command // empty' <<< "$PAYLOAD" 2>/dev/null)
# Match git push at start or after a chain operator — `git commit && git push`
# skipped a ^-anchored trigger entirely.
# git (also /path/git, \git) at a segment start, inside ( ) / { }, after then/do/else/!,
# NAME=value words or a command wrapper. A -C value may be one quoted string.
GIT_RE='[[:space:]({]*((then|do|else|!)[[:space:]]+)*([A-Za-z_][A-Za-z0-9_]*=([^[:space:];&|"'\'']*|"[^"]*"|'\''[^'\'']*'\'')[[:space:]]+)*((env|command|exec|nice|nohup|sudo|time|xargs)([[:space:]]+[^;&|]*)?[[:space:]]+)?(\\|[^[:space:];&|]*/)?git([[:space:]]+-[^[:space:]]*([[:space:]]+([^-[:space:]][^[:space:]]*|"[^"]*"|'\''[^'\'']*'\''))?)*[[:space:]]+'
grep -qE "(^|;|&|\|)${GIT_RE}push" <<< "$CMD" || exit 0

deny() {
  jq -cn --arg r "$1" \
    '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":$r}}'
}

# Base: tool_input.workdir (absolute, or relative to .cwd), else payload .cwd
# (follows earlier cd calls), else the session project directory, else pwd.
base_dir() {
  local cwd dir
  cwd=$(jq -r '.cwd // empty' <<< "$PAYLOAD" 2>/dev/null)
  dir=$(jq -r '.tool_input.workdir // empty' <<< "$PAYLOAD" 2>/dev/null)
  case "$dir" in
    '') ;;
    /*) printf '%s\n' "$dir"; return ;;
    *) printf '%s\n' "${cwd:-$(pwd)}/$dir"; return ;;
  esac
  if [ -n "$cwd" ]; then printf '%s\n' "$cwd"; else printf '%s\n' "${CLAUDE_PROJECT_DIR:-$(pwd)}"; fi
}

BASE=$(base_dir)
# Only main/develop pushes are gated. Any other result, or a missing library, gates.
# shellcheck source=push-target.sh
if . "$(dirname "${BASH_SOURCE[0]}")/push-target.sh" 2>/dev/null; then
  [ "$(push_target_classify "$BASE" "$CMD")" = unprotected ] && exit 0
fi

# Honor git -C <dir>: gate the repo being pushed, not just the session project.
DIR=$(printf '%s' "$CMD" | grep -oE "git[[:space:]]+-C[[:space:]]+(\"[^\"]*\"|'[^']*'|[^[:space:]]+)" | head -1 | sed -E 's/^git[[:space:]]+-C[[:space:]]+//')
case "$DIR" in \"*\"|\'*\') DIR=${DIR:1:${#DIR}-2};; esac
case "$DIR" in
  '') TARGET=$BASE;;
  '~') TARGET=$HOME;;
  '~/'*) TARGET=$HOME/${DIR#\~/};;
  /*) TARGET=$DIR;;
  *) TARGET=$BASE/$DIR;;
esac
# The payload cwd may be a subdirectory; gate from the repo root.
TOP=$(git -C "$TARGET" rev-parse --show-toplevel 2>/dev/null) && TARGET=$TOP
if ! cd "$TARGET" 2>/dev/null; then
  deny "Pre-push gate cannot enter target repository: $TARGET"
  exit 0
fi
[ -f package.json ] || exit 0
if ! command -v pnpm >/dev/null 2>&1; then
  if [ "$RUNTIME" = codex ]; then
    deny "Pre-push quality gate requires pnpm, but pnpm is unavailable."
  else
    echo "pnpm not found; skipping pre-push quality gate" >&2
  fi
  exit 0
fi

# Tails go to stderr and, for failing steps, into the deny reason: the agent never sees stderr.
FAILED=""
step() {
  local n=$1 out rc=0
  shift
  out=$("$@" 2>&1) || rc=$?
  out=$(printf '%s\n' "$out" | tail -n "$n")
  printf '%s\n' "$out" >&2
  [ "$rc" -eq 0 ] || FAILED="${FAILED}"$'\n'"\$ $*"$'\n'"${out}"
}

if grep -q '"quality"' package.json; then
  step 30 pnpm quality
else
  grep -q '"typecheck"' package.json && step 10 pnpm typecheck
  grep -q '"lint"' package.json && step 10 pnpm lint
  grep -q '"test"' package.json && step 20 pnpm test
  grep -q '"deps:validate"' package.json && step 10 pnpm deps:validate
fi

if [ -n "$FAILED" ]; then
  deny "Pre-push quality gate failed. Fix issues before pushing.${FAILED}"
fi
