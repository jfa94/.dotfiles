#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZSHRC="$ROOT/.zshrc"
CLAUDE="$ROOT/instructions/AGENTS.md"
CLAUDE_PLUGINS="$ROOT/.claude/plugins.txt"
CLAUDE_SETTINGS="$ROOT/.claude/settings.json"
AWS_DOC="$ROOT/docs/reference/aws-agent-toolkit.md"
PARITY_DOC="$ROOT/docs/reference/codex-claude-parity.md"

grep -qxF "export PATH=\"\$HOME/.local/bin:\$PATH\"" "$ZSHRC"
grep -qxF "command -v direnv &>/dev/null && eval \"\$(direnv hook zsh)\"" "$ZSHRC"
grep -qxF '## AWS' "$CLAUDE"
sed -n '/^## Claude Code$/,/^## Codex$/p' "$CLAUDE" | grep -qF 'Prefer the AWS MCP Server for AWS interactions'
sed -n '/^## Codex$/,$p' "$CLAUDE" | grep -qF 'Use the ordinary AWS CLI for authenticated AWS resource access'
if sed -n '1,/^## Claude Code$/p' "$CLAUDE" | grep -qF 'Prefer the AWS MCP Server'; then
  echo 'Claude AWS routing leaked into shared instructions' >&2
  exit 1
fi
grep -qF 'check whether a relevant AWS skill is available' "$CLAUDE"
grep -qF 'verify against documentation rather than guessing' "$CLAUDE"
grep -qF 'prefer infrastructure-as-code (AWS CDK or CloudFormation)' "$CLAUDE"
grep -qF 'follow AWS Well-Architected Framework principles' "$CLAUDE"
grep -qF 'Do not use em dashes in AWS resource names or descriptions' "$CLAUDE"
grep -qF "MUST load the \`aws-secrets-manager\` skill first" "$CLAUDE"
grep -qF "MUST NOT call \`secretsmanager get-secret-value\` or \`batch-get-secret-value\`" "$CLAUDE"
grep -qF "MUST use \`{{resolve:secretsmanager:secret-id:SecretString:json-key}}\` with \`asm-exec\`" "$CLAUDE"

grep -qxF "aws-core@agent-toolkit-for-aws" "$CLAUDE_PLUGINS"
if grep -qF "aws-serverless@claude-plugins-official" "$CLAUDE_PLUGINS"; then
  echo "Retired aws-serverless plugin remains in Claude inventory" >&2
  exit 1
fi

plugin_count="$(
  sed '/^[[:space:]]*#/d; /^[[:space:]]*$/d' "$CLAUDE_PLUGINS" |
    sort -u |
    wc -l |
    tr -d '[:space:]'
)"
[[ "$plugin_count" == "17" ]]

jq -e '
  .enabledPlugins["aws-core@agent-toolkit-for-aws"] == false and
  (.enabledPlugins | has("aws-serverless@claude-plugins-official") | not) and
  .extraKnownMarketplaces["agent-toolkit-for-aws"].source.source == "github" and
  .extraKnownMarketplaces["agent-toolkit-for-aws"].source.repo == "aws/agent-toolkit-for-aws"
' "$CLAUDE_SETTINGS" >/dev/null

grep -qF 'official AWS CLI in user-local storage when it is absent or older than 2.35.0' "$AWS_DOC"
grep -qF "Setup does not edit \`~/.aws/config\`, \`~/.aws/credentials\`, run \`aws login\`" "$AWS_DOC"
grep -qF "Repository hooks deny authenticated AWS MCP \`call_aws\`, \`run_script\`, and presigned-URL operations" "$AWS_DOC"
grep -qF "Trusted workspace \`.env*\` files are readable by Codex" "$AWS_DOC"
# shellcheck disable=SC2016 # Backticks are literal Markdown.
grep -qF 'Exact Claude parity intentionally permits Codex to read `~/.aws/credentials`' "$AWS_DOC"
# shellcheck disable=SC2016 # Backticks are literal Markdown.
grep -qF 'account ID (`<outsidey-account-id>`) and IAM user (`<outsidey-iam-user>`)' "$AWS_DOC"
grep -qF 'No wrapper or login command is involved' "$AWS_DOC"

grep -qF 'Claude'\''s inventory contains 17 plugins' "$PARITY_DOC"
grep -qF "Outsidey pins project 107700" "$PARITY_DOC"
grep -qF "GitHub is deliberately CLI-only through \`gh\`" "$PARITY_DOC"
grep -qF "Root filesystem read access includes \`.env*\` outside trusted workspaces" "$PARITY_DOC"

echo "OK"
