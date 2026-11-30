#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=SCRIPTDIR/lib.sh
. "$ROOT/tests/lib.sh"
CODEX_CONFIG="$ROOT/.codex/user-config.toml"
CODEX_HOOKS="$ROOT/.codex/user-hooks.json"
PASS=0

run_hook() {
  local hook=$1 input=$2
  HOME=${HOME} bash "$ROOT/.codex/hooks/$hook" <<< "$input"
}

assert_decision() {
  local name=$1 hook=$2 command=$3 expected=$4 workdir=${5:-} cwd=${6:-$ROOT} output decision payload
  if [[ -n "$workdir" ]]; then
    payload=$(jq -cn --arg c "$command" --arg cwd "$cwd" --arg w "$workdir" '{cwd:$cwd,tool_input:{command:$c,workdir:$w}}')
  else
    payload=$(jq -cn --arg c "$command" --arg cwd "$cwd" '{cwd:$cwd,tool_input:{command:$c}}')
  fi
  output=$(run_hook "$hook" "$payload")
  if [[ -n "$output" ]]; then
    decision=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // "allow"')
  else
    decision=allow
  fi
  [[ "$decision" == "$expected" ]] || { echo "FAIL $name: expected $expected, got $decision: $output" >&2; exit 1; }
  PASS=$((PASS + 1))
}

jq empty "$CODEX_HOOKS"
jq -e '.hooks.SessionStart[] | select(.matcher == "compact")' "$CODEX_HOOKS" >/dev/null
[[ ! -e "$ROOT/.codex/hooks.json" ]]
grep -q 'CODEX_USER_HOOKS=".codex/user-hooks.json"' "$ROOT/setup.sh"

EXPECTED_BASH_HOOKS=$(cat <<'EOF'
$HOME/.codex/hooks/compound-check.sh|
bash $HOME/.codex/hooks/critical-rm-check.sh|
$HOME/.codex/hooks/git-exec-check.sh|
bash $HOME/.codex/hooks/aws-readonly-check.sh|
$HOME/.codex/hooks/npm-to-pnpm.sh|
$HOME/.codex/hooks/pre-commit-check.sh|600
$HOME/.codex/hooks/pre-push-check.sh|900
$HOME/.codex/hooks/semgrep-check.sh|120
EOF
)
ACTUAL_BASH_HOOKS=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | [.command, (.timeout // "")] | join("|")' "$CODEX_HOOKS")
[[ "$ACTUAL_BASH_HOOKS" == "$EXPECTED_BASH_HOOKS" ]]
[[ $(jq '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[]] | length' "$CODEX_HOOKS") -eq 8 ]]
[[ $(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].statusMessage] | unique | length' "$CODEX_HOOKS") -eq 1 ]]
[[ $(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].statusMessage' "$CODEX_HOOKS") == "Checking shell command policy" ]]

RM_SCRATCH=$(mktemp -d)
trap 'rm -rf "$RM_SCRATCH"' EXIT
git -C "$RM_SCRATCH" init -q
printf 'coverage/\n.stryker-tmp/\nnode_modules/\n' > "$RM_SCRATCH/.gitignore"
mkdir -p "$RM_SCRATCH/coverage" "$RM_SCRATCH/.stryker-tmp" "$RM_SCRATCH/node_modules/.cache"

while IFS='|' read -r name hook command expected; do
  assert_decision "$name" "$hook" "$command" "$expected"
done <<'CASES'
aws secret value|aws-readonly-check.sh|aws secretsmanager get-secret-value --secret-id id|deny
aws secret value batch|aws-readonly-check.sh|aws secretsmanager batch-get-secret-value --secret-id-list id|deny
aws secret value with flags|aws-readonly-check.sh|aws --profile prod secretsmanager get-secret-value --secret-id id|deny
aws secret metadata passes hook|aws-readonly-check.sh|aws secretsmanager list-secrets|allow
aws write passes hook to rules prompt|aws-readonly-check.sh|aws ec2 terminate-instances --instance-ids i-1|allow
aws ssm decrypted parameter|aws-readonly-check.sh|aws ssm get-parameter --name p --with-decryption|deny
aws ssm decrypted parameters|aws-readonly-check.sh|aws --region x ssm get-parameters --with-decryption --names p|deny
aws ssm decrypted path|aws-readonly-check.sh|aws ssm get-parameters-by-path --path /p --with-decryption|deny
aws ssm decryption flag with value|aws-readonly-check.sh|aws ssm get-parameter --name p --with-decryption=true|deny
aws ssm parameter without decryption|aws-readonly-check.sh|aws ssm get-parameter --name p|allow
aws ssm describe with decryption word|aws-readonly-check.sh|aws ssm describe-parameters|allow
aws configure secret|aws-readonly-check.sh|aws configure get aws_secret_access_key|deny
aws configure secret uppercase|aws-readonly-check.sh|aws configure get AWS_SECRET_ACCESS_KEY --profile p|deny
aws configure profile secret|aws-readonly-check.sh|aws configure get profile.p.aws_secret_access_key|deny
aws configure region|aws-readonly-check.sh|aws configure get region|allow
CASES

assert_decision "rm critical root" critical-rm-check.sh "rm -rf /" deny "$RM_SCRATCH"
assert_decision "rm critical system tree" critical-rm-check.sh "rm -fr /etc" deny "$RM_SCRATCH"
assert_decision "rm repository target passes to confirmation" critical-rm-check.sh \
  "rm -rf $RM_SCRATCH" allow "$RM_SCRATCH"
assert_decision "quoted rm diagnostic" critical-rm-check.sh \
  "printf '%s' 'rm -rf /'" allow "$RM_SCRATCH"

rm -rf "$RM_SCRATCH"
trap - EXIT

# --- npm-to-pnpm: deny with the pnpm command, never an allow/updatedInput ---
assert_npm_suggestion() {
  local command=$1 suggestion=$2 output
  assert_decision "npm-to-pnpm denies: $command" npm-to-pnpm.sh "$command" deny
  output=$(run_hook npm-to-pnpm.sh "$(jq -cn --arg c "$command" '{tool_input:{command:$c}}')")
  jq -e --arg s "$suggestion" '(.hookSpecificOutput.permissionDecisionReason | contains($s)) and (.hookSpecificOutput.updatedInput == null)' \
    <<< "$output" >/dev/null || { echo "FAIL npm-to-pnpm suggestion for '$command': $output" >&2; exit 1; }
}
assert_npm_suggestion "npm install" "pnpm install"
assert_npm_suggestion "npx foo" "pnpm dlx foo"
assert_npm_suggestion "echo hi && npm test" "pnpm test"
assert_decision "npm-to-pnpm ignores pnpm" npm-to-pnpm.sh "pnpm install" allow
assert_decision "npm-to-pnpm ignores mentions" npm-to-pnpm.sh "echo npm" allow
assert_npm_suggestion "ls && npm ci" "pnpm install --frozen-lockfile"
assert_decision "npm-to-pnpm ignores npm-check-updates" npm-to-pnpm.sh "npm-check-updates -u" allow
assert_decision "npm-to-pnpm ignores a quoted alternation" npm-to-pnpm.sh "grep -E 'yarn\|npm' f" allow

# --- codex-dir-check: user-level .codex config needs confirmation ----------
assert_path_decision() {
  local name=$1 path=$2 expected=$3 output decision
  output=$(run_hook codex-dir-check.sh "$(jq -cn --arg p "$path" --arg cwd "$ROOT" '{cwd:$cwd,tool_input:{file_path:$p}}')")
  decision=allow
  [[ -z "$output" ]] || decision=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision // "allow"')
  [[ "$decision" == "$expected" ]] || { echo "FAIL codex-dir-check $name: expected $expected, got $decision: $output" >&2; exit 1; }
  PASS=$((PASS + 1))
}
assert_path_decision "user config" "$HOME/.codex/config.toml" deny
assert_path_decision "project-local .codex" "$ROOT/.codex/x" allow
assert_path_decision "relative project-local .codex" ".codex/x" allow
assert_path_decision "user log dir" "$HOME/.codex/log/x" allow
assert_path_decision "user cache dir" "$HOME/.codex/cache/x" allow
assert_path_decision "user system skills" "$HOME/.codex/skills/.system/x" allow
assert_path_decision "non-.codex path" "$HOME/notes.md" allow
assert_decision "apply_patch on user hooks" codex-dir-check.sh \
  "$(printf '*** Begin Patch\n*** Update File: %s/.codex/hooks.json\n*** End Patch' "$HOME")" deny
assert_decision "apply_patch on project file" codex-dir-check.sh \
  "$(printf '*** Begin Patch\n*** Update File: %s/.codex/x\n*** End Patch' "$ROOT")" allow

# --- pre-commit gate: per-command workdir, not stale session cwd ---------
# Codex passes each command's working directory as tool_input.workdir and
# tells the model to always set it; sessions are commonly started outside
# the target repo, so the session-level cwd alone is the wrong signal.
# Regression for: "Pre-commit gate could not inspect staged files" when a
# session's cwd isn't a git repo but the command's workdir is.
assert_decision "pre-commit uses command workdir over stale session cwd" \
  pre-commit-check.sh "git commit -m x" allow "$ROOT" "$HOME"
assert_decision "pre-commit falls back to session cwd when workdir absent" \
  pre-commit-check.sh "git commit -m x" allow "" "$ROOT"

# --- git exec options: Codex hook decides exactly like Claude's dangerous-patterns ---
while IFS='|' read -r name command expected; do
  assert_decision "git-exec $name" git-exec-check.sh "$command" "$expected"
  claude=$(jq -cn --arg c "$command" '{tool_input:{command:$c}}' | "$ROOT/.claude/hooks/dangerous-patterns-check.sh" |
    jq -r '.hookSpecificOutput.permissionDecision // "allow"')
  [[ "${claude:-allow}" == "$expected" ]] || { echo "FAIL git-exec parity $name: claude $claude" >&2; exit 1; }
  PASS=$((PASS + 1))
done <<'EXEC_CASES'
rebase --exec|git rebase --exec=sh main|deny
rebase -ix|git rebase -ix sh main|deny
fetch --upload-pack|git fetch --upload-pack=sh origin|deny
ls-remote --upload-pack|git ls-remote --upload-pack=sh origin|deny
ls-remote --exec|git ls-remote --exec=sh origin|deny
ls-remote --exe|git ls-remote --exe=sh origin|deny
-C ls-remote --exec|git -C /x ls-remote --exec=sh origin|deny
push --receive-pack|git push --receive-pack=sh origin|deny
push --exec|git push origin --exec=sh|deny
-c rebase --exec|git -c core.x=1 rebase --exec=sh main|deny
--no-pager fetch --upload-pack|git --no-pager  fetch --upload-pack=sh origin|deny
quoted rebase --exec|git rebase "--exec=sh" main|deny
quoted rebase -x|git rebase "-x" sh main|deny
quoted fetch --upload-pack|git fetch '--upload-pack=sh' origin|deny
quoted push --receive-pack|git push "--receive-pack=sh" origin|deny
escaped rebase --exec|git rebase \--exec=sh main|deny
ls-remote --exit-code|git ls-remote --exit-code origin main|allow
rebase -X strategy|git rebase -X theirs main|allow
fetch|git fetch origin|allow
EXEC_CASES

# Every translatable Claude AWS allowance must auto-allow. Argument-dependent
# S3 copies remain reviewable because prefixes cannot constrain destinations.
if command -v codex >/dev/null 2>&1; then
  RULES=(--rules "$ROOT/.codex/rules/default.rules" --rules "$ROOT/.codex/rules/aws-read.rules")
  rules_decision() {
    # shellcheck disable=SC2086
    codex execpolicy check "${RULES[@]}" $1 2>/dev/null | jq -r '.decision // "prompt"'
  }
  while IFS='|' read -r name command expected; do
    decision=$(rules_decision "$command")
    [[ "$decision" = "$expected" ]] || {
      echo "FAIL rules $name: expected $expected, got $decision for '$command'" >&2
      exit 1
    }
    PASS=$((PASS + 1))
  done <<'RULE_CASES'
force push|git push --force origin main|prompt
force with lease|git push --force-with-lease origin main|prompt
mirror push|git push --mirror origin|prompt
push bypass|git push --no-verify origin main|prompt
commit bypass|git commit --no-verify -m test|prompt
commit short bypass|git commit -n -m test|prompt
signing bypass|git commit --no-gpg-sign -m test|prompt
rebase bypass|git rebase --no-verify main|prompt
pnpm publish|pnpm publish|prompt
npm publish|npm publish|prompt
yarn publish|yarn publish|prompt
recursive force rm|rm -rf build|prompt
separate recursive force rm|rm -r -f build|prompt
long recursive force rm|rm --recursive --force build|prompt
root recursive force rm|rm -rf /|forbidden
chmod world writable|chmod 777 file|prompt
database client|psql app_test|prompt
ordinary commit|git commit -m test|allow
feature push|git push origin feature/x|allow
feature push upstream|git push -u origin feature/main-menu|allow
protected push main|git push origin main|prompt
protected push develop|git push origin develop|prompt
protected push HEAD:main|git push origin HEAD:main|prompt
protected push refs|git push origin HEAD:refs/heads/develop|prompt
protected push delete|git push origin :main|prompt
protected push upstream|git push -u origin develop|prompt
protected push set-upstream|git push --set-upstream origin main|prompt
ordinary status|git status --short|allow
ordinary test|pnpm test|allow
playwright|pnpm exec playwright test|allow
xargs|xargs rm x|prompt
xargs help|xargs --help|prompt
pnpm dlx unlisted|pnpm dlx lint|prompt
pnpm dlx package|pnpm dlx some-package|prompt
pnpm dlx vitest|pnpm dlx vitest run|allow
pnpm dlx prettier|pnpm dlx prettier --check .|allow
RULE_CASES
  USED_SERVICES=$(grep -oE 'pattern = \["aws", "[a-z0-9-]+"' "$ROOT/.codex/rules/aws-read.rules" | grep -oE '"[a-z0-9-]+"$' | tr -d '"')
  service_ops() {
    local var
    var="AWS_$(echo "$1" | tr '[:lower:]-' '[:upper:]_')_READ_OPS"
    awk -v v="$var = [" '$0 == v {f=1; next} f && /^\]/ {exit} f {gsub(/[", ]/, ""); print}' "$ROOT/.codex/rules/aws-read.rules"
  }

  while IFS= read -r entry; do
    cmd=${entry#Bash(}
    cmd=${cmd%)}
    service=$(printf '%s' "$cmd" | awk '{print $2}')
    op=$(printf '%s' "$cmd" | awk '{print $3}')
    [[ "$service" == help ]] && { [[ "$(rules_decision "aws help")" == allow ]]; continue; }
    [[ "$cmd" == "aws s3 cp"* ]] && continue
    grep -qx "$service" <<< "$USED_SERVICES"
    if [[ "$op" == *\* ]]; then
      # Wildcard verb: every real op with that prefix must be enumerated.
      candidates=$(service_ops "$service" | grep -E "^${op%\*}" || true)
      [[ -n "$candidates" ]] || {
        echo "FAIL aws read parity: no enumerated ops match Claude entry '$entry'" >&2
        exit 1
      }
    else
      candidates=$op
    fi
    while IFS= read -r candidate; do
      concrete="aws $service $candidate"
      decision=$(rules_decision "$concrete")
      [[ "$decision" == "allow" ]] || {
        echo "FAIL aws read parity: '$concrete' is '$decision' in Codex but allowed in Claude ($entry)" >&2
        exit 1
      }
      assert_decision "aws hook passes read: $concrete" aws-readonly-check.sh "$concrete" allow
    done <<< "$candidates"
  done < <(jq -r '.permissions.allow[] | select(startswith("Bash(aws "))' "$ROOT/.claude/settings.json")

  while IFS='|' read -r name command; do
    decision=$(rules_decision "$command")
    [[ "$decision" != "allow" ]] || {
      echo "FAIL aws write must prompt: '$command' is auto-allowed" >&2
      exit 1
    }
    PASS=$((PASS + 1))
  done <<'WRITES'
ce write|aws ce delete-anomaly-monitor --monitor-arn arn
iam write|aws iam create-user --user-name x
logs write|aws logs delete-log-group --log-group-name x
configure write|aws configure set region us-east-1
sts session token mints credentials|aws sts get-session-token
sts federation token mints credentials|aws sts get-federation-token
s3 upload|aws s3 cp local.txt s3://bucket/key
amplify write|aws amplify delete-app --app-id x
ec2 write|aws ec2 terminate-instances --instance-ids i-1
rds write|aws rds delete-db-instance --db-instance-identifier x
s3 stdout remains reviewed|aws s3 cp s3://bucket/key -
ecr credentials|aws ecr get-login-password
sts assume role|aws sts assume-role --role-arn arn --role-session-name x
WRITES
else
  skip "codex binary absent: AWS rules-layer parity sweep not run"
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ROLLOUT="$TMP/rollout.jsonl"
printf '%s\n' \
  '{"type":"event_msg","payload":{"type":"user_message","message":"first ask"}}' \
  '{"type":"event_msg","payload":{"type":"agent_message","message":"noise"}}' \
  '{"type":"event_msg","payload":{"type":"user_message","message":"latest ask"}}' > "$ROLLOUT"
OUT=$(run_hook sessionstart-compact-restore.sh "$(jq -cn --arg p "$ROLLOUT" '{rollout_path:$p}')")
printf '%s' "$OUT" | jq -e '.hookSpecificOutput.additionalContext | contains("first ask") and contains("latest ask")' >/dev/null
PASS=$((PASS + 1))

OUT=$(run_hook sessionstart-compact-restore.sh '{"rollout_path":"/missing/rollout.jsonl"}')
printf '%s' "$OUT" | jq -e '.hookSpecificOutput.additionalContext | contains("warning")' >/dev/null
PASS=$((PASS + 1))

EXPECTED_STATUS='status_line = ["model", "current-dir", "git-branch", "branch-changes", "context-used", "context-window-size", "five-hour-limit", "weekly-limit"]'
grep -Fxq "$EXPECTED_STATUS" "$CODEX_CONFIG"
grep -Fxq 'approvals_reviewer = "auto_review"' "$CODEX_CONFIG"
grep -Fxq 'model_reasoning_effort = "medium"' "$CODEX_CONFIG"
grep -Fxq 'plan_mode_reasoning_effort = "xhigh"' "$CODEX_CONFIG"
sed -n '/^\[skills\]$/,/^\[/p' "$CODEX_CONFIG" | grep -Fxq 'max_context_tokens = 10000'
NEWLINE_KEYS=$(sed -n '/^\[tui\.keymap\.editor\]$/,/^\[/p' "$CODEX_CONFIG")
[[ "$NEWLINE_KEYS" == *'insert_newline = ["shift-enter", "ctrl-enter"]'* ]]
FILTERED_CONFIG=$("$ROOT/.codex/strip-hooks-state.sh" < "$CODEX_CONFIG")
[[ "$FILTERED_CONFIG" == *'notify = '* && "$FILTERED_CONFIG" != *'[hooks.state'* ]]
# Sections after [hooks.state] survive; volatile marketplace keys do not.
FILTERED_SAMPLE=$("$ROOT/.codex/strip-hooks-state.sh" <<'EOF'
notify = ["x"]

[hooks.state."a"]
trusted_hash = "sha256:x"

[marketplaces.m]
last_updated = "2026-01-01T00:00:00Z"
last_revision = "abc"
source_type = "git"
source = "https://example.com/m.git"
EOF
)
[[ "$FILTERED_SAMPLE" == *'[marketplaces.m]'* && "$FILTERED_SAMPLE" == *'source = '* ]]
[[ "$FILTERED_SAMPLE" != *'trusted_hash'* && "$FILTERED_SAMPLE" != *'last_updated'* && "$FILTERED_SAMPLE" != *'last_revision'* ]]
[[ ! -e "$ROOT/.codex/config.toml" ]]
grep -q 'CODEX_USER_CONFIG=".codex/user-config.toml"' "$ROOT/setup.sh"
grep -Fxq 'aws-core@agent-toolkit-for-aws' "$ROOT/.codex/plugins.txt"
grep -Fxq 'javier-plugins jfa94/web-designer' "$ROOT/.codex/plugin-marketplaces.txt"
grep -Fxq 'web-designer@javier-plugins' "$ROOT/.codex/plugins.txt"
if grep -Eq '^(superpowers|codex-security|ponytail)@' "$ROOT/.codex/plugins.txt"; then
  exit 1
fi
for plugin in \
  aws-core@agent-toolkit-for-aws \
  visualize@openai-bundled \
  computer-use@openai-bundled \
  browser@openai-bundled \
  web-designer@javier-plugins \
  chrome@openai-bundled \
  documents@openai-primary-runtime \
  pdf@openai-primary-runtime \
  spreadsheets@openai-primary-runtime \
  presentations@openai-primary-runtime \
  template-creator@openai-primary-runtime \
  codex-app-tools@openai-bundled
do
  [[ $(grep -A1 "^\[plugins\\.\"$plugin\"\]$" "$CODEX_CONFIG" | tail -1) == "enabled = true" ]]
done
for plugin in stripe@openai-curated posthog@openai-curated; do
  if grep -qF "[plugins.\"$plugin\"]" "$CODEX_CONFIG"; then
    exit 1
  fi
done
for plugin in \
  superpowers@openai-curated \
  codex-security@openai-curated \
  ponytail@ponytail \
  github@openai-curated-remote
do
  if grep -qF "[plugins.\"$plugin\"]" "$CODEX_CONFIG"; then
    exit 1
  fi
done
[[ -f "$ROOT/.claude/hooks/superpowers-compact-reinject.sh" ]]
PASS=$((PASS + 1))

WORKSPACE_PROFILE=$(sed -n '/^\[permissions\.workspace-net\.filesystem\.\":workspace_roots"\]$/,/^\[/p' "$CODEX_CONFIG")
[[ "$WORKSPACE_PROFILE" == *'".git" = "write"'* ]]
PASS=$((PASS + 1))

echo "codex parity: $PASS checks passed"
