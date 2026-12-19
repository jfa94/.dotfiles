autoload -Uz vcs_info
precmd() { vcs_info }

alias python='python3'
alias pip='pip3'

export TERM="xterm-256color"
export COLORTERM="truecolor"
#if which tmux >/dev/null 2>&1; then
#    test -z "$TMUX" && (tmux attach || tmux new-session)
#fi

zstyle ':vcs_info:*' enable git
zstyle ':vcs_info:*' check-for-changes true
zstyle ':vcs_info:*' unstagedstr '*'
zstyle ':vcs_info:*' stagedstr '+'
zstyle ':vcs_info:*' formats '(%b%u%c)'

setopt PROMPT_SUBST
# Show the full home path at home; abbreviate paths beneath it.
PROMPT='%F{208}%n%f in %F{247}%2(~.%~.%/)%f ${vcs_info_msg_0_}> '

# User-local binaries take precedence over system-wide installs.
typeset -U path PATH
export PATH="$HOME/.local/bin:$PATH"

command -v direnv &>/dev/null && eval "$(direnv hook zsh)"

# Secret references are resolved only inside the external runner process.
export AGENT_ENV_FILE="${AGENT_ENV_FILE:-$HOME/.config/agent-env/personal.env}"
if command -v op &>/dev/null && [[ -x "$HOME/.config/agent-env/agent-env-run" ]]; then
  codex() { "$HOME/.config/agent-env/agent-env-run" codex "$@"; }
  supabase() { "$HOME/.config/agent-env/agent-env-run" supabase "$@"; }
  posthog-cli() { "$HOME/.config/agent-env/agent-env-run" posthog-cli "$@"; }
  # Prime the op-read-locked Keychain cache before Claude Code's MCP
  # headersHelper needs it — that helper gets a hard 10s budget, too
  # short for a cold `op read` to prompt and resolve interactively.
  # Sources: the project's .mcp.json and this checkout's local-scope servers.
  claude() {
    local root=$(git rev-parse --show-toplevel 2>/dev/null || print .) refs
    refs=$({
      [[ -r $root/.mcp.json ]] && grep -o "op://[^']*" $root/.mcp.json
      command -v jq &>/dev/null && [[ -r $HOME/.claude.json ]] &&
        jq -r --arg p "$root" '.projects[$p].mcpServers // {} | .[] | .headersHelper // empty' $HOME/.claude.json |
        grep -o "op://[^']*"
    } 2>/dev/null | sort -u)
    [[ -n $refs ]] && print -r -- "$refs" |
      "$HOME/.config/agent-env/op-read-locked" --batch >/dev/null || true
    command claude "$@"
  }
fi

# Ctrl+Left/Right word-jump. Windows Terminal sends the native Ctrl-arrow
# CSI sequence (1;5D/C) normally, and the Alt-arrow one (1;3D/C) once Ctrl+Left/
# Right is remapped to it in WT settings.json (done for Claude Code, which has
# no rebindable word-motion action). Bind both so word-jump works either way.
bindkey '^[[1;5D' backward-word
bindkey '^[[1;5C' forward-word
bindkey '^[[1;3D' backward-word
bindkey '^[[1;3C' forward-word

# 1Password Shell Plugins choose their config root per platform. Source the
# first generated alias file that exists without making shell startup depend on it.
for _op_plugins in "${XDG_CONFIG_HOME:-$HOME/.config}/op/plugins.sh" "$HOME/.op/plugins.sh"; do
  if [[ -r "$_op_plugins" ]]; then
    source "$_op_plugins"
    break
  fi
done
unset _op_plugins
