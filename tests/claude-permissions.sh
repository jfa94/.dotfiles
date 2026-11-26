#!/usr/bin/env bash
# Pins the Claude permission decisions from the 2026-11-17 repo review.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SETTINGS="$ROOT/.claude/settings.json"
PASS=0
fail() { echo "FAIL $*" >&2; exit 1; }

has() { jq -e --arg l "$1" --arg r "$2" '.permissions[$l] | index($r)' "$SETTINGS" >/dev/null; }

for rule in 'Bash(* --help)' 'Bash(* --version)' 'Bash(xargs *)' 'Bash(pnpm dlx tsc *)' \
  'Bash(pnpm dlx typecheck *)' 'Bash(pnpm dlx lint *)' 'Bash(pnpm dlx depcruise *)' \
  'Bash(pnpm dlx stryker *)' 'mcp__plugin_playwright_playwright__browser_navigate' 'Bash(gh pr merge *)'; do
  ! has allow "$rule" || fail "$rule must not be in permissions.allow"
  PASS=$((PASS + 1))
done
for rule in 'Bash(find *)' 'Bash(pnpm dlx vitest *)' 'Bash(pnpm dlx eslint *)' 'Bash(pnpm dlx prettier *)' \
  'Bash(pnpm dlx tsc-alias *)' 'Bash(pnpm dlx madge *)' 'mcp__plugin_playwright_playwright__browser_navigate_back'; do
  has allow "$rule" || fail "$rule must stay in permissions.allow"
  PASS=$((PASS + 1))
done

ASK=('Bash(gh pr merge *)')
for form in 'checkout -- *' 'stash drop*' 'stash clear*' 'branch -D *' 'worktree remove --force*'; do
  ASK+=("Bash(git $form)" "Bash(git -C * $form)")
done
for rule in "${ASK[@]}"; do
  has ask "$rule" || fail "$rule must be in permissions.ask"
  PASS=$((PASS + 1))
done
for rule in 'Bash(aws ssm get-parameter* --with-decryption*)' 'Bash(aws configure get *secret*)'; do
  has deny "$rule" || fail "$rule must be in permissions.deny"
  PASS=$((PASS + 1))
done

OVERLAP=$(jq -r '.permissions as $p | ($p.ask + $p.deny)[] | select(. as $r | $p.allow | index($r))' "$SETTINGS")
[[ -z "$OVERLAP" ]] || fail "rules in both allow and ask/deny: $OVERLAP"
PASS=$((PASS + 1))

echo "claude-permissions: $PASS checks passed"
