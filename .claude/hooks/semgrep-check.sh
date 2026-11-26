#!/bin/bash
set -uo pipefail
# Shared by both runtimes: .codex/hooks/semgrep-check.sh runs this with "codex".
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
# A scan that cannot run: Codex denies ($2), Claude warns on stderr ($1) and allows.
degrade() {
  if [ "$RUNTIME" = codex ]; then deny "$2"; else echo "$1" >&2; fi
  exit 0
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

BASE_DIR=$(base_dir)
# Only main/develop pushes are scanned. Any other result, or a missing library, scans.
# shellcheck source=push-target.sh
if . "$(dirname "${BASH_SOURCE[0]}")/push-target.sh" 2>/dev/null; then
  [ "$(push_target_classify "$BASE_DIR" "$CMD")" = unprotected ] && exit 0
fi

# --- Graceful degradation: skip if semgrep not installed ---
# NOTE: --config auto requires network access on first use to fetch rules.
command -v semgrep >/dev/null 2>&1 || degrade "semgrep not found; skipping SAST scan" \
  "Semgrep gate requires semgrep, but semgrep is unavailable."

# Honor git -C <dir>: scan the repo being pushed, not just the session project.
DIR=$(printf '%s' "$CMD" | grep -oE "git[[:space:]]+-C[[:space:]]+(\"[^\"]*\"|'[^']*'|[^[:space:]]+)" | head -1 | sed -E 's/^git[[:space:]]+-C[[:space:]]+//')
case "$DIR" in \"*\"|\'*\') DIR=${DIR:1:${#DIR}-2};; esac
case "$DIR" in
  '') TARGET=$BASE_DIR;;
  '~') TARGET=$HOME;;
  '~/'*) TARGET=$HOME/${DIR#\~/};;
  /*) TARGET=$DIR;;
  *) TARGET=$BASE_DIR/$DIR;;
esac
# The payload cwd may be a subdirectory; scan from the repo root.
TOP=$(git -C "$TARGET" rev-parse --show-toplevel 2>/dev/null) && TARGET=$TOP
if ! cd "$TARGET" 2>/dev/null; then
  deny "Semgrep gate cannot enter target repository: $TARGET"
  exit 0
fi

# Base: origin/HEAD target, then origin/main, then origin/master. With no base
# the whole tree is new, so scan every tracked file.
BASE=""
for ref in "$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null | sed 's|^refs/remotes/||')" origin/main origin/master; do
  if [ -n "$ref" ] && git rev-parse --verify --quiet "$ref" >/dev/null; then BASE=$ref; break; fi
done
if [ -n "$BASE" ]; then
  if ! CHANGED=$(git diff --diff-filter=ACMR --name-only "${BASE}...HEAD" 2>/dev/null); then
    degrade "semgrep: could not diff against ${BASE}; SAST scan skipped, not blocking" \
      "Semgrep gate could not diff against ${BASE}; refusing to treat an unscanned push as clean."
  fi
else
  CHANGED=$(git ls-files)
fi
if [ -z "$CHANGED" ]; then
  exit 0
fi

# Cache key: repository path hash, base commit and HEAD. No HEAD: no cache.
CACHE_DIR=${TMPDIR:-/tmp}
CACHE_DIR=${CACHE_DIR%/}
CACHE_FILE=""
HEAD_SHA=$(git rev-parse HEAD 2>/dev/null || true)
if [[ -n "$HEAD_SHA" ]]; then
  REPO_KEY=$(pwd -P | tr -d '\n' | git hash-object --stdin | cut -c1-12)
  BASE_SHA=none
  [ -n "$BASE" ] && BASE_SHA=$(git rev-parse "$BASE" 2>/dev/null || echo none)
  CACHE_NAME="semgrep-cache-v3-${REPO_KEY}-${BASE_SHA}-${HEAD_SHA}.json"
  CACHE_FILE="$CACHE_DIR/$CACHE_NAME"
  # Stale entries of this repository only.
  find "$CACHE_DIR" -maxdepth 1 -name "semgrep-cache-v3-${REPO_KEY}-*.json" ! -name "$CACHE_NAME" -delete 2>/dev/null || true
fi

if [[ -n "$CACHE_FILE" ]] && [ -f "$CACHE_FILE" ] && [ ! -L "$CACHE_FILE" ] && [ -O "$CACHE_FILE" ]; then
  SEMGREP_OUT=$(cat "$CACHE_FILE")
else
  # Run semgrep on changed files only; use array to handle paths with spaces.
  # Pre-filter against .semgrepignore: when semgrep receives explicit file paths
  # it bypasses .semgrepignore, so we enforce it here manually.
  exclude_patterns=()
  if [[ -f .semgrepignore ]]; then
    while IFS= read -r line; do
      [[ -z "$line" || "$line" == \#* ]] && continue
      exclude_patterns+=("${line%/}")  # strip trailing slash for prefix matching
    done < .semgrepignore
  fi
  args=()
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    skip=false
    for pat in "${exclude_patterns[@]+"${exclude_patterns[@]}"}"; do
      if [[ "$f" == "$pat" || "$f" == "$pat/"* ]]; then
        skip=true; break
      fi
    done
    $skip || args+=("$f")
  done <<< "$CHANGED"
  [[ ${#args[@]} -eq 0 ]] && exit 0
  SEMGREP_OUT=$(semgrep --config auto --severity ERROR --severity WARNING --json "${args[@]}" 2>/dev/null)
  SEMGREP_RC=$?
  if [ "$SEMGREP_RC" -ne 0 ]; then
    degrade "semgrep exited ${SEMGREP_RC}; SAST scan incomplete, not blocking" \
      "Semgrep scan failed (exit ${SEMGREP_RC}); refusing to treat an incomplete scan as success."
  fi
  # Only cache a clean run whose output has a .results array
  # Write a temp file and rename it; a planted symlink is removed, never followed
  # (mv onto a link to a directory would write inside it).
  [[ -n "$CACHE_FILE" && -L "$CACHE_FILE" ]] && rm -f "$CACHE_FILE"
  if [[ -n "$CACHE_FILE" ]] && [[ ! -e "$CACHE_FILE" || -f "$CACHE_FILE" ]] &&
    printf '%s' "$SEMGREP_OUT" | jq -e '.results | arrays' >/dev/null 2>&1 &&
    TMP_CACHE=$(mktemp "$CACHE_DIR/semgrep-cache-tmp.XXXXXX" 2>/dev/null); then
    { printf '%s' "$SEMGREP_OUT" > "$TMP_CACHE" && mv -f "$TMP_CACHE" "$CACHE_FILE"; } 2>/dev/null || rm -f "$TMP_CACHE"
  fi
fi

# --- Detect scan failure (don't let an errored scan look like a clean one) ---
if ! printf '%s' "$SEMGREP_OUT" | jq -e '.results | arrays' >/dev/null 2>&1; then
  degrade "semgrep returned no valid results — scan error or no network for --config auto; SAST scan incomplete, not blocking" \
    "Semgrep returned invalid output; refusing to treat an incomplete scan as success."
fi

# --- Parse findings ---
FINDING_COUNT=$(printf '%s' "$SEMGREP_OUT" | jq '.results | length' 2>/dev/null || echo 0)
if [ -z "$FINDING_COUNT" ] || [ "$FINDING_COUNT" -eq 0 ]; then
  exit 0
fi

FILE_COUNT=$(printf '%s' "$SEMGREP_OUT" | jq '[.results[].path] | unique | length' 2>/dev/null || echo "?")

deny "Semgrep found ${FINDING_COUNT} finding(s) in ${FILE_COUNT} file(s). Fix before pushing."
exit 0
