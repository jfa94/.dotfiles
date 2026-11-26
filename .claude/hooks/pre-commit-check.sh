#!/bin/bash
set -uo pipefail
# Shared by both runtimes: .codex/hooks/pre-commit-check.sh runs this with "codex".
RUNTIME=${1:-claude}
PAYLOAD=$(cat)
CMD=$(printf '%s' "$PAYLOAD" | jq -r '.tool_input.command // empty' 2>/dev/null)
# Match git commit at start or after a chain operator (&&, ;, ||, &, |) — Claude
# routinely writes `git add -A && git commit`, which a ^-anchored trigger skipped.
# git (also /path/git, \git) at a segment start, inside ( ) / { }, after then/do/else/!,
# NAME=value words or a command wrapper. A -C value may be one quoted string.
GIT_RE='[[:space:]({]*((then|do|else|!)[[:space:]]+)*([A-Za-z_][A-Za-z0-9_]*=([^[:space:];&|"'\'']*|"[^"]*"|'\''[^'\'']*'\'')[[:space:]]+)*((env|command|exec|nice|nohup|sudo|time|xargs)([[:space:]]+[^;&|]*)?[[:space:]]+)?(\\|[^[:space:];&|]*/)?git([[:space:]]+-[^[:space:]]*([[:space:]]+([^-[:space:]][^[:space:]]*|"[^"]*"|'\''[^'\'']*'\''))?)*[[:space:]]+'
grep -qE "(^|;|&|\|)${GIT_RE}commit" <<< "$CMD" || exit 0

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

# Honor git -C <dir>: scan the repo the commit targets, not just the session project.
# One target repo only: a later segment's own -C is not honored.
DIR=$(printf '%s' "$CMD" | grep -oE "git[[:space:]]+-C[[:space:]]+(\"[^\"]*\"|'[^']*'|[^[:space:]]+)" | head -1 | sed -E 's/^git[[:space:]]+-C[[:space:]]+//')
case "$DIR" in \"*\"|\'*\') DIR=${DIR:1:${#DIR}-2};; esac
BASE=$(base_dir)
case "$DIR" in
  '') TARGET=$BASE;;
  '~') TARGET=$HOME;;
  '~/'*) TARGET=$HOME/${DIR#\~/};;
  /*) TARGET=$DIR;;
  *) TARGET=$BASE/$DIR;;
esac
if ! cd "$TARGET"; then deny "Pre-commit gate cannot enter target repository."; exit 0; fi

# Pinned to protected-files-check.sh by tests/codex-permissions-aws-mcp.sh. Key
# names keep the (^|/) anchor, not a leading '/': git yields repo-relative paths.
SECRET_PATH_RE='(^|/)\.env[^/]*($|/)|(^|/)secrets(/|$)|\.(pem|key|p12|pfx)$|(^|/)(id_rsa|id_ed25519|id_ecdsa|id_dsa)$'
SECRET_EXEMPT_RE='\.env\.(example|sample|template)$'
TEST_FILE_RE='\.(test|spec)\.[jt]sx?$|(^|/)(tests?|__tests__)/'

if ! STAGED=$(git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMRT 2>/dev/null); then
  deny "Pre-commit gate could not inspect staged files."
  exit 0
fi

# The gate runs BEFORE the command executes: `git add X && git commit` has
# nothing staged yet at hook time. Ask git (dry run, touches nothing) what this
# command's own `git add` would stage, before the cd below (pathspecs are cwd-relative).
PENDING=""
while IFS= read -r seg; do
  [[ -n "$seg" ]] || continue
  rest=$(printf '%s' "$seg" | sed -E "s#^${GIT_RE}(add|stage)[[:space:]]*##")
  # Fail closed: never eval what can execute, and deny when the dry run fails
  # (subshell parens, quotes split by the segmenter, ignored paths, xargs stdin).
  if grep -qE '[`$><]|(^|[[:space:]({])xargs[[:space:]]' <<< "$seg" || ! ADD_OUT=$(eval "git add --dry-run --ignore-missing $rest" 2>/dev/null); then
    deny "Pre-commit gate cannot resolve 'git add' arguments: $seg"
    exit 0
  fi
  PENDING+=$(printf '%s\n' "$ADD_OUT" | sed -nE "s/^add '(.*)'\$/\\1/p")$'\n'
done < <(printf '%s' "$CMD" | tr ';&|' '\n' | grep -E "^${GIT_RE}(add|stage)([[:space:]]|\$)")

# Git reports repo-root-relative paths; resolve every one from the root.
TOP=$(git rev-parse --show-toplevel 2>/dev/null) || TOP=""
if [[ -z "$TOP" ]] || ! cd "$TOP"; then
  deny "Pre-commit gate cannot enter target repository."
  exit 0
fi

# `commit -a/--all` also stages tracked modifications; a ` -…a…` token in any
# message over-matches, which only scans more. Residual: `commit <pathspec>`.
if grep -qE '[[:space:]]["'\'']?(--all|-[a-zA-Z]*a[a-zA-Z]*)([[:space:]"'\''`;&|()<>]|$)' <<< "$CMD"; then
  PENDING+=$(git -c core.quotePath=false diff --name-only --diff-filter=ACMRT 2>/dev/null)$'\n'
fi
PENDING=$(printf '%s\n' "$PENDING" | sed '/^$/d')

ALL_FILES=$(printf '%s\n%s\n' "$STAGED" "$PENDING" | sed '/^$/d' | sort -u)

BLOCKED=$(printf '%s\n' "$ALL_FILES" | grep -iE "$SECRET_PATH_RE" | grep -ivE "$SECRET_EXEMPT_RE" || true)
if [[ -n "$BLOCKED" ]]; then
  deny "Blocked: staged files contain secrets or env files: $(printf '%s' "$BLOCKED" | tr '\n' ' ')"
  exit 0
fi

# Scans the index or worktree version of $1 for verified secrets; denies on any
# read or scanner failure. Call directly, never in a subshell: it exits on deny.
scan_version() {
  local f=$1 version=$2 blob err out msg=""
  blob=$(mktemp)
  err=$(mktemp)
  if ! { if [[ "$version" == index ]]; then git show ":$f"; else cat -- "$f"; fi; } > "$blob" 2>"$err"; then
    msg="Pre-commit gate could not read the $version version of $f: $(tail -3 "$err" | tr '\n' ' ')"
  # No --fail: its exit code conflates findings with errors; JSON output is the finding.
  elif ! out=$(trufflehog filesystem "$blob" --only-verified --no-update --json 2>"$err"); then
    msg="TruffleHog failed while scanning $f: $(tail -3 "$err" | tr '\n' ' ')"
  elif [[ -n "$out" ]]; then
    msg="TruffleHog detected a verified secret in file: $f"
  fi
  rm -f "$blob" "$err"
  if [[ -n "$msg" ]]; then
    deny "$msg"
    exit 0
  fi
}

if [[ -n "$ALL_FILES" ]]; then
  command -v trufflehog >/dev/null 2>&1 || { deny "Pre-commit secret gate requires TruffleHog, but it is unavailable."; exit 0; }
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    # Staged and re-added: scan both, either may be committed. Submodule
    # pointers and symlinks commit no scannable content.
    if grep -qxF -- "$f" <<< "$STAGED" &&
      [[ "$(git --literal-pathspecs ls-files --stage -- "$f")" != 160000\ * ]]; then
      scan_version "$f" index
    fi
    if grep -qxF -- "$f" <<< "$PENDING" && [[ ! -L "$f" && ! -d "$f" ]]; then
      scan_version "$f" worktree
    fi
  done <<< "$ALL_FILES"
fi

# --- Regex sweep (catches unverified/offline secrets trufflehog skips) ---
# Added lines only: a commit that REMOVES a secret must not be blocked.
# Split in two: vendor-prefixed/high-signal patterns scan every file; the generic
# password/secret_key patterns skip test files, which routinely contain fixtures
# with dummy credentials that aren't secrets.
STAGED_ADDED=$(git diff --cached --diff-filter=ACMRT -U0 2>/dev/null | grep -E '^\+' || true)
STAGED_ADDED_NON_TEST=""
NON_TEST=$(printf '%s\n' "$STAGED" | grep -vE "$TEST_FILE_RE" || true)
if [ -n "$NON_TEST" ]; then
  STAGED_ADDED_NON_TEST=$(printf '%s\n' "$NON_TEST" | tr '\n' '\0' \
    | xargs -0 git diff --cached --diff-filter=ACMRT -U0 -- 2>/dev/null \
    | grep -E '^\+' || true)
fi
PENDING_ADDED=""
PENDING_ADDED_NON_TEST=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if git ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
    ADDED=$(git diff -U0 -- "$f" 2>/dev/null | grep -E '^\+' || true)
  else
    ADDED=$(git diff --no-index -U0 -- /dev/null "$f" 2>/dev/null | grep -E '^\+' || true)
  fi
  PENDING_ADDED+="$ADDED"$'\n'
  grep -qE "$TEST_FILE_RE" <<< "$f" || PENDING_ADDED_NON_TEST+="$ADDED"$'\n'
done <<< "$PENDING"
# Codex has no test-file exemption: the generic patterns scan every file.
if [ "$RUNTIME" = codex ]; then
  STAGED_ADDED_NON_TEST=$STAGED_ADDED
  PENDING_ADDED_NON_TEST=$PENDING_ADDED
fi

SECRETS=$(printf '%s\n%s\n' "$STAGED_ADDED" "$PENDING_ADDED" \
  | grep -iE '(AKIA[0-9A-Z]{16}|sk-[a-zA-Z0-9]{20,}|ghp_[a-zA-Z0-9]{36}|-----BEGIN (RSA |EC |DSA )?PRIVATE KEY)' \
  || true)
if [ -n "$SECRETS" ]; then
  deny 'Potential secrets detected in staged changes.'
  exit 0
fi

# Quoted env(NAME) values are references, not secrets: blank them to "" first.
# LC_ALL=C: BSD sed aborts on non-UTF-8 bytes, which would empty the scan.
SECRETS=$(printf '%s\n%s\n' "$STAGED_ADDED_NON_TEST" "$PENDING_ADDED_NON_TEST" \
  | LC_ALL=C sed -E 's/["'"'"'`]env\([A-Za-z_][A-Za-z0-9_]*\)["'"'"'`]/""/g' \
  | grep -iE '(password\s*[:=]\s*["'"'"'`][^"'"'"'`]+["'"'"'`]|secret_?key\s*[:=]\s*["'"'"'`][^"'"'"'`]+["'"'"'`])' \
  || true)
if [ -n "$SECRETS" ]; then
  deny 'Potential secrets detected in staged changes.'
  exit 0
fi
