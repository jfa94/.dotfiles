#!/usr/bin/env bash
# shellcheck disable=SC2034  # Variables are consumed by the sourced setup functions.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=SCRIPTDIR/../setup.sh
. "$ROOT/setup.sh"
success() { :; }
warn() { :; }

HOME="$TMP/fresh"
MODE=replace
link_codex_user_config
[[ "$(readlink "$HOME/.codex/config.toml")" == "$ROOT/.codex/user-config.toml" ]]

linked=()
replaced=()
skipped=()
link_codex_user_config
[[ "${skipped[*]}" == *"~/.codex/config.toml"* ]]

link_codex_user_hooks
[[ "$(readlink "$HOME/.codex/hooks.json")" == "$ROOT/.codex/user-hooks.json" ]]

linked=()
replaced=()
skipped=()
link_codex_user_hooks
[[ "${skipped[*]}" == *"~/.codex/hooks.json"* ]]

HOME="$TMP/legacy"
mkdir -p "$HOME/.codex"
ln -s "$ROOT/.codex/config.toml" "$HOME/.codex/config.toml"
linked=()
replaced=()
skipped=()
# Pre-2026-10 links are ordinary conflicts: skip keeps them, replace relinks.
MODE=skip
link_codex_user_config
[[ "$(readlink "$HOME/.codex/config.toml")" == "$ROOT/.codex/config.toml" ]]
[[ "${skipped[*]}" == *"~/.codex/config.toml"* ]]
MODE=replace
link_codex_user_config
[[ "$(readlink "$HOME/.codex/config.toml")" == "$ROOT/.codex/user-config.toml" ]]

HOME="$TMP/legacy-hooks"
mkdir -p "$HOME/.codex"
ln -s "$ROOT/.codex/hooks.json" "$HOME/.codex/hooks.json"
linked=()
replaced=()
skipped=()
MODE=skip
link_codex_user_hooks
[[ "$(readlink "$HOME/.codex/hooks.json")" == "$ROOT/.codex/hooks.json" ]]
[[ "${skipped[*]}" == *"~/.codex/hooks.json"* ]]
MODE=replace
link_codex_user_hooks
[[ "$(readlink "$HOME/.codex/hooks.json")" == "$ROOT/.codex/user-hooks.json" ]]

HOME="$TMP/user-owned"
mkdir -p "$HOME/.codex"
printf '%s\n' 'user-owned' > "$HOME/.codex/config.toml"
linked=()
replaced=()
skipped=()
MODE=skip
link_codex_user_config
[[ "$(cat "$HOME/.codex/config.toml")" == "user-owned" ]]
[[ "${skipped[*]}" == *"~/.codex/config.toml"* ]]

HOME="$TMP/user-owned-hooks"
mkdir -p "$HOME/.codex"
printf '%s\n' 'user-owned' > "$HOME/.codex/hooks.json"
linked=()
replaced=()
skipped=()
MODE=skip
link_codex_user_hooks
[[ "$(cat "$HOME/.codex/hooks.json")" == "user-owned" ]]
[[ "${skipped[*]}" == *"~/.codex/hooks.json"* ]]

echo "codex user config link checks passed"
