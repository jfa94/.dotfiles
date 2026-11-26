#!/usr/bin/env bash
# shellcheck disable=SC2088  # "~/..." in labels/messages is display text, not a path
# --- Resolve paths ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$SCRIPT_DIR"

# --- Files to symlink ---
DOTFILES=(
  .zshrc
  .zprofile
  .gitconfig
  .gitignore
  .vimrc
  .ideavimrc
  .tmux.conf
)

# This tracked file is user-level Codex config, not project-local config.
# Its non-standard source name prevents Codex loading it twice in this repo.
CODEX_USER_CONFIG=".codex/user-config.toml"
CODEX_LEGACY_CONFIG=".codex/config.toml"
# This tracked manifest is user-level too. Its source name must not be one of
# Codex's project-discovered hook manifest names inside this repository.
CODEX_USER_HOOKS=".codex/user-hooks.json"
CODEX_LEGACY_HOOKS=".codex/hooks.json"
AGENT_INSTRUCTIONS="instructions/AGENTS.md"
AGENT_INSTRUCTION_DESTS=(.claude/CLAUDE.md .codex/AGENTS.md)

# --- Helpers ---
info()    { printf '[INFO] %s\n' "$1"; }
success() { printf '[OK]   %s\n' "$1"; }
warn()    { printf '[WARN] %s\n' "$1"; }
error()   { printf '[ERR]  %s\n' "$1" >&2; }

# --- Tracking ---
linked=()
replaced=()
skipped=()

# --- Mode-aware symlink creation ---
link_file() {
  local src="$1"
  local dest="$2"
  local label="$3"

  if [[ ! -e "$src" ]]; then
    warn "$label source not found, skipping"
    skipped+=("$label (source missing)")
    return
  fi

  if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
    skipped+=("$label")
    success "$label already linked"
    return
  fi

  if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ "$MODE" == "skip" ]]; then
      skipped+=("$label")
      success "$label skipped (conflict)"
      return
    elif [[ "$MODE" == "prompt" ]]; then
      read -rp "  $label already exists. Replace? [y/n]: " answer < /dev/tty
      if [[ "$answer" != "y" ]]; then
        skipped+=("$label")
        success "$label skipped (user chose)"
        return
      fi
    fi
    if [[ -L "$dest" ]]; then
      rm -f "$dest"
      replaced+=("$label")
    else
      if [[ -e "${dest}.bak" || -L "${dest}.bak" ]]; then
        warn "Replacing existing backup ${dest}.bak (only one generation retained)"
      fi
      rm -rf "${dest}.bak"
      mv "$dest" "${dest}.bak"
      replaced+=("$label (prior saved to $label.bak)")
    fi
  fi

  ln -s "$src" "$dest"
  linked+=("$label")
  success "$label linked"
}

link_codex_user_config() {
  local src="$DOTFILES_DIR/$CODEX_USER_CONFIG"
  local dest="$HOME/.codex/config.toml"
  local legacy_src="$DOTFILES_DIR/$CODEX_LEGACY_CONFIG"

  mkdir -p "$(dirname "$dest")"
  if [[ -L "$dest" && "$(readlink "$dest")" == "$legacy_src" ]]; then
    rm -f "$dest"
    ln -s "$src" "$dest"
    replaced+=("~/.codex/config.toml (legacy link migrated)")
    success "~/.codex/config.toml legacy link migrated"
    return
  fi
  link_file "$src" "$dest" "~/.codex/config.toml"
}

link_codex_user_hooks() {
  local src="$DOTFILES_DIR/$CODEX_USER_HOOKS"
  local dest="$HOME/.codex/hooks.json"
  local legacy_src="$DOTFILES_DIR/$CODEX_LEGACY_HOOKS"

  mkdir -p "$(dirname "$dest")"
  if [[ -L "$dest" && "$(readlink "$dest")" == "$legacy_src" ]]; then
    rm -f "$dest"
    ln -s "$src" "$dest"
    replaced+=("~/.codex/hooks.json (legacy link migrated)")
    success "~/.codex/hooks.json legacy link migrated"
    return
  fi
  link_file "$src" "$dest" "~/.codex/hooks.json"
}

link_agent_instructions() {
  local src="$DOTFILES_DIR/$AGENT_INSTRUCTIONS"
  local path dest legacy_src

  if [[ ! -f "$src" ]]; then
    error "Global agent instructions source not found: $src"
    return 1
  fi
  for path in "${AGENT_INSTRUCTION_DESTS[@]}"; do
    dest="$HOME/$path"
    legacy_src="$DOTFILES_DIR/$path"
    mkdir -p "$(dirname "$dest")"
    if [[ -L "$dest" && "$(readlink "$dest")" == "$legacy_src" ]]; then
      rm "$dest"
      ln -s "$src" "$dest"
      replaced+=("~/$path (legacy link migrated)")
      success "~/$path legacy link migrated"
    else
      link_file "$src" "$dest" "~/$path"
    fi
  done
}

link_skills_for_codex() {
  local skills_dest="$HOME/.agents/skills"
  local legacy_src="$DOTFILES_DIR/.claude/skills"
  local codex_src="$DOTFILES_DIR/.codex/skills/code-review"
  local skill src name target answer

  mkdir -p "$HOME/.agents"

  # Migrate the previously managed whole-tree link without treating it as a
  # user conflict. Other root conflicts retain setup's normal policy.
  if [[ -L "$skills_dest" && "$(readlink "$skills_dest")" == "$legacy_src" ]]; then
    rm "$skills_dest"
    mkdir -p "$skills_dest"
    replaced+=("~/.agents/skills (migrated to per-skill links)")
  elif [[ ! -d "$skills_dest" ]]; then
    if [[ -e "$skills_dest" || -L "$skills_dest" ]]; then
      if [[ "$MODE" == "skip" ]]; then
        skipped+=("~/.agents/skills")
        success "~/.agents/skills skipped (conflict)"
        return
      elif [[ "$MODE" == "prompt" ]]; then
        read -rp "  ~/.agents/skills already exists. Replace? [y/n]: " answer < /dev/tty
        if [[ "$answer" != "y" ]]; then
          skipped+=("~/.agents/skills")
          success "~/.agents/skills skipped (user chose)"
          return
        fi
      fi
      if [[ -L "$skills_dest" ]]; then
        rm "$skills_dest"
        replaced+=("~/.agents/skills")
      else
        if [[ -e "${skills_dest}.bak" || -L "${skills_dest}.bak" ]]; then
          warn "Replacing existing backup ${skills_dest}.bak (only one generation retained)"
        fi
        rm -rf "${skills_dest}.bak"
        mv "$skills_dest" "${skills_dest}.bak"
        replaced+=("~/.agents/skills (prior saved to ~/.agents/skills.bak)")
      fi
    fi
    mkdir -p "$skills_dest"
  fi

  # Remove only links previously owned by this setup. This cleans deleted
  # skills and removes the two Claude Workflow skills from Codex discovery.
  while IFS= read -r skill; do
    target="$(readlink "$skill")"
    name="$(basename "$skill")"
    if [[ "$target" == "$legacy_src/"* || "$target" == "$DOTFILES_DIR/.codex/skills/"* ]]; then
      if [[ ! -e "$target" || "$name" == "comprehensive-code-review" || "$name" == "focused-code-review" ]]; then
        rm "$skill"
        info "Pruned Codex skill link: ${skill/#$HOME/~}"
      fi
    fi
  done < <(find "$skills_dest" -mindepth 1 -maxdepth 1 -type l 2>/dev/null)

  while IFS= read -r src; do
    name="$(basename "$src")"
    [[ "$name" == "comprehensive-code-review" || "$name" == "focused-code-review" ]] && continue
    link_file "$src" "$skills_dest/$name" "~/.agents/skills/$name"
  done < <(find "$legacy_src" -mindepth 1 -maxdepth 1 -type d -exec test -f '{}/SKILL.md' \; -print | sort)

  link_file "$codex_src" "$skills_dest/code-review" "~/.agents/skills/code-review"
}

# Claude Code skills are linked per-directory (like ~/.agents/skills), not per
# file: new tracked files inside a skill then appear at runtime without
# re-running setup. The Section 4 loop excludes .claude/skills/*/* for this.
link_claude_skills() {
  local src name
  mkdir -p "$HOME/.claude/skills"
  while IFS= read -r src; do
    name="$(basename "$src")"
    link_file "$src" "$HOME/.claude/skills/$name" "~/.claude/skills/$name"
  done < <(find "$DOTFILES_DIR/.claude/skills" -mindepth 1 -maxdepth 1 -type d -exec test -f '{}/SKILL.md' \; -print | sort)
}

# Hooks are linked as one directory so a newly registered hook never lacks its
# file on a machine that has not re-run setup. The Section 4 loop excludes
# .claude/hooks/* for this.
# True when ~/.claude/hooks is the previous per-file layout: a real directory
# holding only links into this repo's hooks.
claude_hooks_dir_is_legacy() {
  local dir="$HOME/.claude/hooks" entry
  [[ -d "$dir" && ! -L "$dir" ]] || return 1
  for entry in "$dir"/* "$dir"/.[!.]*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    [[ -L "$entry" && "$(readlink "$entry")" == "$DOTFILES_DIR/.claude/hooks/"* ]] || return 1
  done
  return 0
}

link_claude_hooks() {
  local entry
  if claude_hooks_dir_is_legacy; then
    for entry in "$HOME/.claude/hooks"/* "$HOME/.claude/hooks"/.[!.]*; do
      if [[ -L "$entry" ]]; then rm "$entry"; fi
    done
    rmdir "$HOME/.claude/hooks"
    replaced+=("~/.claude/hooks (migrated to directory link)")
  fi
  link_file "$DOTFILES_DIR/.claude/hooks" "$HOME/.claude/hooks" "~/.claude/hooks"
}

# --- Linux package lists (native, in-repo packages only) ---
# Name deltas: python3<->python, golang-go<->go, default-jdk<->jdk-openjdk.
# gh and nodejs need apt-repo bootstraps on Ubuntu (stale/absent by default),
# so they're excluded from APT_PACKAGES and handled by install_gh_apt/install_node_apt.
# Keep this list, PACMAN_PACKAGES below, and Brewfile in sync when adding a tool.
APT_PACKAGES=(zsh git vim python3 cmake tmux direnv golang-go default-jdk build-essential python3-dev pipx unzip jq graphviz gnupg shellcheck)
PACMAN_PACKAGES=(zsh git vim python cmake tmux direnv go jdk-openjdk base-devel nodejs npm github-cli python-pipx unzip jq graphviz gnupg shellcheck)

install_gh_apt() {
  command -v gh &>/dev/null && return
  info "Adding GitHub CLI apt repo..."
  if sudo mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null \
    && sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null \
    && sudo apt-get update \
    && sudo apt-get install -y gh; then
    return 0
  fi
  # ponytail: repo/keyring partially written above; wipe it so a re-run
  # re-derives cleanly instead of re-failing the same broken state forever.
  warn "GitHub CLI apt repo setup failed; cleaning up partial state"
  sudo rm -f /etc/apt/sources.list.d/github-cli.list /etc/apt/keyrings/githubcli-archive-keyring.gpg
  return 1
}

install_node_apt() {
  command -v node &>/dev/null && return
  info "Adding NodeSource apt repo..."
  # ponytail: paths below are NodeSource's own install locations, not ours;
  # re-check if their setup script changes them.
  if (curl -fsSL https://deb.nodesource.com/setup_lts.x | sudo bash -) \
    && sudo apt-get install -y nodejs; then
    return 0
  fi
  warn "NodeSource apt repo setup failed; cleaning up partial state"
  sudo rm -f /etc/apt/sources.list.d/nodesource.list /etc/apt/keyrings/nodesource.gpg
  return 1
}

install_onepassword_cli_apt() {
  command -v op &>/dev/null && return
  info "Adding the official 1Password CLI apt repo..."
  if sudo mkdir -p -m 755 /usr/share/keyrings \
    && curl -sS https://downloads.1password.com/linux/keys/1password.asc \
      | sudo gpg --dearmor --batch --yes --output /usr/share/keyrings/1password-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/1password-archive-keyring.gpg] https://downloads.1password.com/linux/debian/$(dpkg --print-architecture) stable main" \
      | sudo tee /etc/apt/sources.list.d/1password.list >/dev/null \
    && sudo mkdir -p /etc/debsig/policies/AC2D62742012EA22 /usr/share/debsig/keyrings/AC2D62742012EA22 \
    && curl -sS https://downloads.1password.com/linux/debian/debsig/1password.pol \
      | sudo tee /etc/debsig/policies/AC2D62742012EA22/1password.pol >/dev/null \
    && curl -sS https://downloads.1password.com/linux/keys/1password.asc \
      | sudo gpg --dearmor --batch --yes --output /usr/share/debsig/keyrings/AC2D62742012EA22/debsig.gpg \
    && sudo apt-get update \
    && sudo apt-get install -y 1password-cli; then
    return 0
  fi
  warn "1Password CLI apt repo setup failed; cleaning up partial state"
  sudo rm -f /etc/apt/sources.list.d/1password.list \
    /usr/share/keyrings/1password-archive-keyring.gpg
  return 1
}

onepassword_arch() {
  case "$1" in
    x86_64) printf 'amd64\n' ;;
    aarch64 | arm64) printf 'arm64\n' ;;
    armv7l | armv6l) printf 'arm\n' ;;
    i386 | i686) printf '386\n' ;;
    *) return 1 ;;
  esac
}

install_onepassword_cli_archive() {
  command -v op &>/dev/null && return
  local arch version archive base tmp
  arch=$(onepassword_arch "$(uname -m)") || { warn "unsupported 1Password CLI architecture: $(uname -m)"; return 1; }
  version=$(curl -fsSL https://app-updates.agilebits.com/check/1/0/CLI2/en/0.0.0/N | jq -r '.version // empty')
  [[ -n "$version" ]] || { warn "could not resolve the latest 1Password CLI version"; return 1; }
  archive="op_linux_${arch}_v${version}.zip"
  base="https://cache.agilebits.com/dist/1P/op2/pkg/v${version}"
  tmp=$(mktemp -d)
  if (
    set -e
    cd "$tmp"
    curl -fsSLO "$base/$archive"
    curl -fsSL "$base/op.sig" -o op.sig
    unzip -q "$archive"
    mkdir -m 700 gnupg
    curl -fsSL https://downloads.1password.com/linux/keys/1password.asc -o 1password.asc
    GNUPGHOME="$tmp/gnupg" gpg --batch --import 1password.asc >/dev/null 2>&1
    GNUPGHOME="$tmp/gnupg" gpg --batch --verify op.sig op
    sudo install -m 755 op /usr/local/bin/op
    sudo groupadd -f onepassword-cli
    sudo chgrp onepassword-cli /usr/local/bin/op
    sudo chmod g+s /usr/local/bin/op
  ); then
    rm -rf "$tmp"
    return 0
  fi
  rm -rf "$tmp"
  return 1
}

install_onepassword_cli() {
  command -v op &>/dev/null && return
  if [[ "$PKG" == "apt" ]]; then
    install_onepassword_cli_apt
  else
    install_onepassword_cli_archive
  fi
}

stripe_arch() {
  case "$1" in
    x86_64) printf 'x86_64\n' ;;
    aarch64 | arm64) printf 'arm64\n' ;;
    *) return 1 ;;
  esac
}

install_stripe() {
  command -v stripe &>/dev/null && return
  local arch tag version archive base tmp
  arch=$(stripe_arch "$(uname -m)") || { warn "unsupported Stripe CLI architecture: $(uname -m)"; return 1; }
  tag=$(curl -fsSL https://api.github.com/repos/stripe/stripe-cli/releases/latest | jq -r '.tag_name // empty')
  [[ "$tag" == v* ]] || { warn "could not resolve the latest Stripe CLI version"; return 1; }
  version="${tag#v}"
  archive="stripe_${version}_linux_${arch}.tar.gz"
  base="https://github.com/stripe/stripe-cli/releases/download/${tag}"
  tmp=$(mktemp -d)
  if (
    set -e
    cd "$tmp"
    curl -fsSLO "$base/$archive"
    curl -fsSL "$base/stripe-linux-checksums.txt" -o stripe-linux-checksums.txt
    grep -F "  $archive" stripe-linux-checksums.txt | sha256sum -c -
    tar -xzf "$archive"
    install -Dm755 stripe "$HOME/.local/bin/stripe"
  ); then
    rm -rf "$tmp"
    return 0
  fi
  rm -rf "$tmp"
  return 1
}

# --- Cross-distro installs (official scripts, identical on apt + pacman) ---
# ponytail: these, the gh keyring above, and the Homebrew/Claude/Codex installers in
# Sections 6-7 pull unpinned scripts/keys straight from upstream with no
# checksum/signature check - accepted risk for a personal dotfiles repo.
# Pin/verify if this ever runs somewhere that matters more.

# ponytail: these installers default to appending PATH blocks to the active
# shell rc file, which by Section 3 is a symlink into this repo - the env
# vars/flags below redirect or suppress that so a run never dirties the
# tracked .zshrc. Re-verify on major version bumps of each tool.
install_deno() {
  command -v deno &>/dev/null && return
  info "Installing deno..."
  # CI=1 skips deno's interactive shell-rc setup entirely.
  CI=1 DENO_INSTALL="$HOME/.deno" sh -c "$(curl -fsSL https://deno.land/install.sh)"
}
install_pnpm() {
  command -v pnpm &>/dev/null && return
  info "Installing pnpm..."
  # No official skip flag; pnpm's sh/dash path writes its PATH block to $ENV
  # instead of ~/.zshrc when SHELL=/bin/sh, so point $ENV at a throwaway file.
  local rc_sink
  rc_sink="$(mktemp)"
  SHELL=/bin/sh ENV="$rc_sink" PNPM_HOME="$HOME/.local/share/pnpm" sh -c "$(curl -fsSL https://get.pnpm.io/install.sh)"
  rm -f "$rc_sink"
}
install_trufflehog() { command -v trufflehog &>/dev/null || { info "Installing trufflehog..."; curl -fsSL https://raw.githubusercontent.com/trufflesecurity/trufflehog/main/scripts/install.sh | sudo sh -s -- -b /usr/local/bin; }; }
install_semgrep()    { command -v semgrep &>/dev/null    || { info "Installing semgrep...";    pipx install semgrep; }; }
install_supabase() {
  command -v supabase &>/dev/null && return
  info "Installing supabase CLI..."
  # SUPABASE_INSTALL_DIR is script-internal (not read for the skip decision);
  # --no-modify-path is the flag that actually suppresses the rc write.
  SUPABASE_INSTALL_DIR="$HOME/.supabase/bin" bash -c "$(curl -fsSL https://raw.githubusercontent.com/supabase/cli/main/install)" -- --no-modify-path
}
install_posthog_cli() {
  command -v posthog-cli &>/dev/null && return
  info "Installing PostHog CLI..."
  pnpm add --global @posthog/cli
}

ensure_pnpm_cli() {
  local executable="$1" package="$2"
  command -v "$executable" &>/dev/null && return
  command -v pnpm &>/dev/null || { warn "pnpm is required to install $package"; return 1; }
  info "Installing $package..."
  pnpm add --global "$package"
  command -v "$executable" &>/dev/null
}

install_typescript() { ensure_pnpm_cli tsc typescript; }
install_typescript_language_server() { ensure_pnpm_cli typescript-language-server typescript-language-server; }
install_npm_check_updates() { ensure_pnpm_cli ncu npm-check-updates; }

version_at_least() {
  local actual="$1" minimum="$2"
  awk -v actual="$actual" -v minimum="$minimum" '
    BEGIN {
      actual_count = split(actual, a, ".")
      minimum_count = split(minimum, m, ".")
      count = actual_count > minimum_count ? actual_count : minimum_count
      for (i = 1; i <= count; i++) {
        av = (i <= actual_count ? a[i] : 0) + 0
        mv = (i <= minimum_count ? m[i] : 0) + 0
        if (av > mv) exit 0
        if (av < mv) exit 1
      }
      exit 0
    }
  '
}

install_aws() {
  local minimum="2.35.0" actual="" installer=""
  if command -v aws &>/dev/null; then
    actual=$(aws --version 2>&1 | sed -nE 's#aws-cli/([0-9]+\.[0-9]+\.[0-9]+).*#\1#p' | head -1)
    if [[ -n "$actual" ]] && version_at_least "$actual" "$minimum"; then
      success "AWS CLI $actual satisfies >= $minimum"
      return 0
    fi
    info "AWS CLI ${actual:-unknown} is below $minimum; upgrading..."
  else
    info "Installing AWS CLI >= $minimum..."
  fi

  installer=$(mktemp)
  if ! curl -fsSL https://awscli.amazonaws.com/v2/install.sh -o "$installer"; then
    rm -f "$installer"
    error "AWS CLI installer download failed"
    return 1
  fi
  if ! bash "$installer"; then
    rm -f "$installer"
    error "AWS CLI installer failed"
    return 1
  fi
  rm -f "$installer"
  hash -r

  actual=$(aws --version 2>&1 | sed -nE 's#aws-cli/([0-9]+\.[0-9]+\.[0-9]+).*#\1#p' | head -1)
  if [[ -z "$actual" ]] || ! version_at_least "$actual" "$minimum"; then
    error "AWS CLI verification failed; expected >= $minimum, got ${actual:-missing}"
    return 1
  fi
  success "AWS CLI $actual installed"
}

install_uv() {
  local installer=""
  if command -v uvx &>/dev/null; then
    success "uvx already installed"
    return 0
  fi

  info "Installing uv/uvx..."
  installer=$(mktemp)
  if ! curl -fsSL https://astral.sh/uv/install.sh -o "$installer"; then
    rm -f "$installer"
    error "uv installer download failed"
    return 1
  fi
  if ! UV_INSTALL_DIR="$HOME/.local/bin" UV_NO_MODIFY_PATH=1 sh "$installer"; then
    rm -f "$installer"
    error "uv installer failed"
    return 1
  fi
  rm -f "$installer"
  hash -r
  command -v uvx &>/dev/null || {
    error "uvx verification failed"
    return 1
  }
  success "uv/uvx installed"
}

install_codex() {
  local codex_path="" resolved_path=""
  local managed_root="$HOME/.codex/packages/standalone"

  codex_path="$(command -v codex 2>/dev/null || true)"
  if [[ -n "$codex_path" ]]; then
    managed_root="$(realpath "$managed_root" 2>/dev/null || printf '%s' "$managed_root")"
    resolved_path="$(realpath "$codex_path" 2>/dev/null || true)"
    if [[ "$codex_path" == "$HOME/.local/bin/codex" \
      && "$resolved_path" == "$managed_root/releases/"*/bin/codex \
      && -x "$resolved_path" ]]; then
      codex_status="already installed"
      success "Codex CLI already installed (standalone), skipping"
      return 0
    fi

    error "Codex CLI is managed outside OpenAI's standalone installer: $codex_path"
    error "Remove it first (Homebrew: 'brew uninstall --cask codex'; npm: 'npm uninstall -g @openai/codex'), then re-run setup."
    return 1
  fi

  info "Installing Codex CLI..."
  CODEX_NON_INTERACTIVE=1 sh -c "$(curl -fsSL https://chatgpt.com/codex/install.sh)"
  codex_path="$(command -v codex 2>/dev/null || true)"
  managed_root="$(realpath "$managed_root" 2>/dev/null || printf '%s' "$managed_root")"
  resolved_path="$(realpath "$codex_path" 2>/dev/null || true)"
  if [[ "$codex_path" != "$HOME/.local/bin/codex" \
    || "$resolved_path" != "$managed_root/releases/"*/bin/codex \
    || ! -x "$resolved_path" ]]; then
    error "Codex standalone installer completed without a valid managed CLI."
    return 1
  fi
  codex_status="freshly installed"
}

install_claude_code() {
  local claude_path=""
  claude_path="$(command -v claude 2>/dev/null || true)"
  if [[ -n "$claude_path" ]]; then
    # Reject a Homebrew-owned claude: its self-updater cannot run there.
    if [[ "$(realpath "$claude_path" 2>/dev/null || true)" == *"/Caskroom/"* ]]; then
      error "Claude Code is Homebrew-managed: $claude_path"
      error "Remove it first ('brew uninstall --cask claude-code@latest'), then re-run setup."
      return 1
    fi
    return 0
  fi
  info "Installing Claude Code..."
  curl -fsSL https://claude.ai/install.sh | bash
  command -v claude &>/dev/null
}

verify_homebrew_cli() {
  local kind="$1" package="$2" executable="$3"
  local active active_target expected expected_target
  if ! brew list "--$kind" "$package" &>/dev/null; then
    error "Homebrew $kind '$package' is not installed"
    return 1
  fi
  active="$(command -v "$executable" 2>/dev/null || true)"
  expected="$(brew --prefix)/bin/$executable"
  active_target="$(realpath "$active" 2>/dev/null || true)"
  expected_target="$(realpath "$expected" 2>/dev/null || true)"
  if [[ -z "$active_target" || "$active_target" != "$expected_target" ]]; then
    error "$executable is not Homebrew-owned: ${active:-missing} (expected $expected)"
    return 1
  fi
}

install_docker() {
  command -v docker &>/dev/null && return
  info "Installing Docker..."
  if [[ "$PKG" == "apt" ]]; then
    # Docker's official apt repo (download.docker.com), same keyring pattern as
    # install_gh_apt/install_node_apt above. Distro id/codename from /etc/os-release.
    local distro codename
    distro="$(. /etc/os-release && echo "${ID}")"
    codename="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")"
    if sudo install -m 0755 -d /etc/apt/keyrings \
      && curl -fsSL "https://download.docker.com/linux/${distro}/gpg" | sudo tee /etc/apt/keyrings/docker.asc >/dev/null \
      && sudo chmod a+r /etc/apt/keyrings/docker.asc \
      && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/${distro} ${codename} stable" | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null \
      && sudo apt-get update \
      && sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; then
      :
    else
      warn "Docker apt repo setup failed; cleaning up partial state"
      sudo rm -f /etc/apt/sources.list.d/docker.list /etc/apt/keyrings/docker.asc
      return 1
    fi
  else
    sudo pacman -S --needed --noconfirm docker   # Docker has no Arch repo
  fi
  command -v docker &>/dev/null || { warn "docker install failed"; return 1; }
  sudo usermod -aG docker "$(id -un)" || warn "usermod -aG docker failed"
  # systemd running (normal distros, Arch, WSL2+systemd) -> systemctl; else SysV (WSL2 no systemd).
  if [[ -d /run/systemd/system ]]; then
    sudo systemctl enable --now docker || warn "systemctl enable docker failed"
  else
    sudo service docker start || warn "service docker start failed"
  fi
}

install_packages_linux() {
  if [[ "$PKG" == "apt" ]]; then
    info "Installing packages via apt..."
    sudo apt-get update
    sudo apt-get install -y "${APT_PACKAGES[@]}"
    install_gh_apt
    install_node_apt
  else
    info "Installing packages via pacman..."
    sudo pacman -Syu --needed --noconfirm "${PACMAN_PACKAGES[@]}"
  fi

  install_onepassword_cli
  install_stripe

  install_docker || warn "docker install failed"

  optional_status=""
  for tool in deno pnpm trufflehog semgrep supabase; do
    declare -F "install_$tool" >/dev/null || { error "internal: install_$tool undefined"; exit 1; }
    if "install_$tool"; then :; else warn "$tool install failed"; fi
    if command -v "$tool" &>/dev/null; then
      optional_status+=" $tool=ok"
    else
      optional_status+=" $tool=missing"
    fi
  done

  for js_cli in typescript typescript_language_server npm_check_updates; do
    if "install_$js_cli"; then :; else warn "$js_cli install failed"; fi
  done
}

# =============================================================================
# Section 1: Preflight Checks
# =============================================================================

preflight() {
  case "$(uname -s)" in
    Darwin)
      OS="macos"
      if ! xcode-select -p &>/dev/null; then
        error "Xcode Command Line Tools not found. Install them with:"
        echo "  xcode-select --install"
        exit 1
      fi
      ;;
    Linux)
      OS="linux"
      if command -v apt-get &>/dev/null; then
        PKG="apt"
      elif command -v pacman &>/dev/null; then
        PKG="pacman"
      else
        error "Unsupported Linux distro (need apt or pacman)."
        exit 1
      fi
      if ! command -v sudo &>/dev/null; then
        error "sudo not found; required for native package installs."
        exit 1
      fi
      if ! command -v curl &>/dev/null; then
        error "curl not found; required for package and tool installs."
        exit 1
      fi
      ;;
    *)
      error "Unsupported OS: $(uname -s)"
      exit 1
      ;;
  esac

  if ! command -v git &>/dev/null; then
    error "git not found; required to enumerate the repo's tracked config files."
    exit 1
  fi
}

# =============================================================================
# Section 2: Conflict Detection
# =============================================================================

# Global instruction conflicts (keep destinations in sync with the link helper).
detect_instruction_conflicts() {
  for path in "${AGENT_INSTRUCTION_DESTS[@]}"; do
    dest="$HOME/$path"
    if [[ -L "$dest" ]]; then
      target="$(readlink "$dest")"
      if [[ "$target" == "$DOTFILES_DIR/$AGENT_INSTRUCTIONS" || "$target" == "$DOTFILES_DIR/$path" ]]; then
        continue
      fi
    fi
    if [[ -e "$dest" || -L "$dest" ]]; then
      conflicts+=("~/$path")
    fi
  done
}

detect_conflicts() {
  conflicts=()

  for file in "${DOTFILES[@]}"; do
    src="$DOTFILES_DIR/$file"
    dest="$HOME/$file"
    if [[ -L "$dest" && "$(readlink "$dest")" == "$src" ]]; then
      continue
    fi
    if [[ -e "$dest" || -L "$dest" ]]; then
      conflicts+=("$file")
    fi
  done

  # Tracked files only (git ls-files): runtime junk that Claude Code/Codex drop
  # inside these dirs (worktrees/, auth.json, ...) is gitignored, so git already
  # knows what belongs to the repo — no hand-maintained exclusion lists.
  for prefix in .claude .codex .config; do
    while IFS= read -r -d '' path; do
      # Codex-only skills are exposed through ~/.agents/skills, not duplicated
      # under ~/.codex/skills by the path-for-path config linker.
      [[ "$path" == .codex/skills/* ]] && continue
      # Claude skill contents ride the per-skill directory links (see below).
      [[ "$path" == .claude/skills/*/* ]] && continue
      # Claude hooks ride the single ~/.claude/hooks directory link (see below).
      [[ "$path" == .claude/hooks/* ]] && continue
      [[ "$path" == "$CODEX_USER_CONFIG" || "$path" == "$CODEX_LEGACY_CONFIG" ]] && continue
      [[ "$path" == "$CODEX_USER_HOOKS" || "$path" == "$CODEX_LEGACY_HOOKS" ]] && continue
      rel="${path#"$prefix"/}"
      dest="$HOME/$prefix/$rel"
      if [[ -L "$dest" && "$(readlink "$dest")" == "$DOTFILES_DIR/$path" ]]; then
        continue
      fi
      if [[ -e "$dest" || -L "$dest" ]]; then
        conflicts+=("~/$prefix/$rel")
      fi
    done < <(git -C "$DOTFILES_DIR" ls-files -z -- "$prefix")
  done

  # Per-skill directory links (link_claude_skills).
  while IFS= read -r skill_src; do
    skill_dest="$HOME/.claude/skills/$(basename "$skill_src")"
    if [[ -L "$skill_dest" && "$(readlink "$skill_dest")" == "$skill_src" ]]; then
      continue
    fi
    if [[ -e "$skill_dest" || -L "$skill_dest" ]]; then
      conflicts+=("~/.claude/skills/$(basename "$skill_src")")
    fi
  done < <(find "$DOTFILES_DIR/.claude/skills" -mindepth 1 -maxdepth 1 -type d -exec test -f '{}/SKILL.md' \; -print 2>/dev/null)

  # Hooks directory link (link_claude_hooks). The previous per-file layout
  # migrates silently, so it is not a conflict.
  hooks_dest="$HOME/.claude/hooks"
  if [[ -L "$hooks_dest" && "$(readlink "$hooks_dest")" == "$DOTFILES_DIR/.claude/hooks" ]]; then
    :
  elif claude_hooks_dir_is_legacy; then
    :
  elif [[ -e "$hooks_dest" || -L "$hooks_dest" ]]; then
    conflicts+=("~/.claude/hooks")
  fi

  codex_config_src="$DOTFILES_DIR/$CODEX_USER_CONFIG"
  codex_config_dest="$HOME/.codex/config.toml"
  codex_legacy_config_src="$DOTFILES_DIR/$CODEX_LEGACY_CONFIG"
  if [[ ! -L "$codex_config_dest" || "$(readlink "$codex_config_dest")" != "$codex_config_src" ]]; then
    if [[ ! -L "$codex_config_dest" || "$(readlink "$codex_config_dest")" != "$codex_legacy_config_src" ]]; then
      if [[ -e "$codex_config_dest" || -L "$codex_config_dest" ]]; then
        conflicts+=("~/.codex/config.toml")
      fi
    fi
  fi

  codex_hooks_src="$DOTFILES_DIR/$CODEX_USER_HOOKS"
  codex_hooks_dest="$HOME/.codex/hooks.json"
  codex_legacy_hooks_src="$DOTFILES_DIR/$CODEX_LEGACY_HOOKS"
  if [[ ! -L "$codex_hooks_dest" || "$(readlink "$codex_hooks_dest")" != "$codex_hooks_src" ]]; then
    if [[ ! -L "$codex_hooks_dest" || "$(readlink "$codex_hooks_dest")" != "$codex_legacy_hooks_src" ]]; then
      if [[ -e "$codex_hooks_dest" || -L "$codex_hooks_dest" ]]; then
        conflicts+=("~/.codex/hooks.json")
      fi
    fi
  fi

  detect_instruction_conflicts

  # Codex discovers user-authored skills under ~/.agents/skills. Setup owns its
  # individual links while preserving unrelated entries in the real directory.
  shared_skills_src="$DOTFILES_DIR/.claude/skills"
  shared_skills_dest="$HOME/.agents/skills"
  if [[ -L "$shared_skills_dest" && "$(readlink "$shared_skills_dest")" == "$shared_skills_src" ]]; then
    : # Legacy setup-owned link; migrate automatically.
  elif [[ -e "$shared_skills_dest" && ! -d "$shared_skills_dest" || -L "$shared_skills_dest" ]]; then
    conflicts+=("~/.agents/skills")
  fi

  # DOTFILES_MODE=replace|skip|prompt skips the interactive conflict prompt
  # (headless/CI runs have no /dev/tty).
  MODE="${DOTFILES_MODE:-replace}"
  if [[ ! "$MODE" =~ ^(replace|skip|prompt)$ ]]; then
    error "Invalid DOTFILES_MODE '$MODE' (expected replace, skip, or prompt)."
    exit 1
  fi
  if [[ ${#conflicts[@]} -gt 0 && -z "${DOTFILES_MODE:-}" ]]; then
    echo "The following files already exist and will need replacement:"
    for c in "${conflicts[@]}"; do
      echo "  - $c"
    done
    echo ""
    echo "How would you like to handle conflicts?"
    echo "  1) Replace — overwrite all conflicts"
    echo "  2) Skip — only link files that don't exist yet"
    echo "  3) Prompt — decide file-by-file"
    echo ""
    read -rp "Choose [1/2/3]: " choice < /dev/tty

    case "$choice" in
      1) MODE="replace" ;;
      2) MODE="skip" ;;
      3) MODE="prompt" ;;
      *)
        error "Invalid choice. Aborting."
        exit 1
        ;;
    esac
  fi
}

# =============================================================================
# Section 3: Create Symlinks
# =============================================================================

link_home_dotfiles() {
  info "Creating symlinks..."

  for file in "${DOTFILES[@]}"; do
    link_file "$DOTFILES_DIR/$file" "$HOME/$file" "$file"
  done
}

# =============================================================================
# Section 4: Claude Code / Codex / XDG Config and Global Instruction Symlinks
# =============================================================================

# Prune symlinks whose repo target no longer exists (file deleted/renamed in
# dotfiles) — otherwise dead agents/hooks linger forever. Covers the same
# prefixes we link above.
prune_dangling_links() {
  for prefix in .claude .codex .config; do
    while IFS= read -r link; do
      target=$(readlink "$link")
      if [[ "$target" == "$DOTFILES_DIR/$prefix/"* && ! -e "$target" ]]; then
        rm "$link"
        info "Pruned dangling symlink: ${link/#$HOME/~}"
      fi
    done < <(find "$HOME/$prefix" -maxdepth 3 -type l -not -path "*/plugins/*" 2>/dev/null)
  done
}

link_config_dirs() {
  # Tracked files only — see the Section 2 comment.
  for prefix in .claude .codex .config; do
    info "Creating ~/$prefix symlinks..."
    while IFS= read -r -d '' path; do
      [[ "$path" == .codex/skills/* ]] && continue
      [[ "$path" == .claude/skills/*/* ]] && continue
      [[ "$path" == .claude/hooks/* ]] && continue
      [[ "$path" == "$CODEX_USER_CONFIG" || "$path" == "$CODEX_LEGACY_CONFIG" ]] && continue
      [[ "$path" == "$CODEX_USER_HOOKS" || "$path" == "$CODEX_LEGACY_HOOKS" ]] && continue
      rel="${path#"$prefix"/}"
      dest="$HOME/$prefix/$rel"
      mkdir -p "$(dirname "$dest")"
      link_file "$DOTFILES_DIR/$path" "$dest" "~/$prefix/$rel"
    done < <(git -C "$DOTFILES_DIR" ls-files -z -- "$prefix")
  done

  link_codex_user_config
  link_codex_user_hooks
  link_agent_instructions

  link_claude_skills
  link_claude_hooks
  link_skills_for_codex

  # Ensure hook scripts are executable (git may not preserve +x on all systems).
  # Trailing slash: find does not descend into a symlinked start directory.
  find "$HOME/.claude/hooks/" -name "*.sh" -exec chmod +x {} \; 2>/dev/null || true

  prune_dangling_links

  find "$HOME/.codex/hooks" -name "*.sh" -exec chmod +x {} \; 2>/dev/null || true

  # Register the git clean filter that strips Codex-managed [hooks.state] from
  # .codex/user-config.toml on commit. The working file (symlinked to
  # ~/.codex/config.toml) keeps
  # the section so hook-trust survives; git just never sees the machine-specific
  # churn. Filter definitions live in git config (not .gitattributes) for security.
  if command -v git >/dev/null 2>&1 && [[ -d "$DOTFILES_DIR/.git" ]]; then
    git -C "$DOTFILES_DIR" config filter.codex-strip-hooks-state.clean ".codex/strip-hooks-state.sh"
    git -C "$DOTFILES_DIR" config filter.codex-strip-hooks-state.smudge cat
    git -C "$DOTFILES_DIR" config filter.codex-strip-hooks-state.required false
  fi
}

# =============================================================================
# Section 5: Create Required Directories
# =============================================================================

make_vim_dirs() {
  mkdir -p ~/.vim/undodir
  mkdir -p ~/.vim/plugged
}

# =============================================================================
# Section 6: Install Packages
# =============================================================================

install_packages() {
  # Each tool's install dir, put on PATH now so presence checks later in this
  # run see it (mirrors what .zprofile does for future login shells:
  # pipx/Claude/Codex->~/.local/bin, deno->~/.deno/bin, pnpm->~/.local/share/pnpm/bin
  # (v11 shim layout), supabase->~/.supabase/bin; trufflehog installs straight to
  # /usr/local/bin, already on PATH).
  export PATH="$HOME/.local/bin:$HOME/.deno/bin:$HOME/.local/share/pnpm/bin:$HOME/.supabase/bin:$PATH"

  if [[ "$OS" == "macos" ]]; then
    brew_status="already installed"

    if ! command -v brew &>/dev/null; then
      info "Installing Homebrew..."
      /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
      brew_status="freshly installed"

      # Ensure brew is on PATH for the rest of this script
      if [[ -x /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
      elif [[ -x /usr/local/bin/brew ]]; then
        eval "$(/usr/local/bin/brew shellenv)"
      fi
    fi

    info "Running brew bundle without upgrading installed packages..."
    if brew bundle install --no-upgrade --file="$DOTFILES_DIR/Brewfile"; then
      pkg_summary="Homebrew: $brew_status"
    else
      warn "brew bundle failed; continuing with remaining sections"
      setup_failed=1
      pkg_summary="Homebrew: $brew_status (bundle FAILED — re-run 'brew bundle' manually)"
    fi
  else
    install_packages_linux
    pkg_summary="Packages ($PKG): installed"
  fi

  posthog_status="installed"
  if ! install_posthog_cli || ! command -v posthog-cli &>/dev/null; then
    warn "PostHog CLI install failed"
    posthog_status="FAILED"
    setup_failed=1
  fi

  aws_status="installed"
  uv_status="installed"
  if [[ "$OS" == "macos" ]]; then
    if ! verify_homebrew_cli formula awscli aws; then aws_status="FAILED"; setup_failed=1; fi
    if ! verify_homebrew_cli formula uv uv || ! verify_homebrew_cli formula uv uvx; then uv_status="FAILED"; setup_failed=1; fi
  else
    if ! install_aws; then aws_status="FAILED"; setup_failed=1; fi
    if ! install_uv; then uv_status="FAILED"; setup_failed=1; fi
  fi

  # All platforms use OpenAI's managed standalone layout (self-updating).
  # Install after package setup (curl is now available) and before Codex
  # plugin installation.
  codex_status="not installed"
  if ! install_codex; then codex_status="FAILED"; setup_failed=1; fi
}

# =============================================================================
# Section 7: Install Claude Code
# =============================================================================

setup_claude_code() {
  # All platforms use Anthropic's native installer (self-updating).
  if command -v claude &>/dev/null; then
    claude_status="already installed"
  else
    claude_status="freshly installed"
  fi
  if ! install_claude_code; then
    claude_status="FAILED"
    setup_failed=1
  fi
}

# =============================================================================
# Section 8: Install Vim Plugins
# =============================================================================

install_vim_plugins() {
  ycm_dir="$HOME/.vim/plugged/YouCompleteMe"
  vim_plugins_status="installed"
  if [[ -f "$ycm_dir/install.py" ]]; then
    vim_plugins_status="already installed"
    success "Vim plugins already installed, skipping"
  else
    info "Installing vim plugins..."
    vim +PlugInstall +qall
  fi

  ycm_status="installed"
  if [[ ! -f "$ycm_dir/install.py" ]]; then
    warn "YouCompleteMe install.py not found, skipping compilation"
    ycm_status="skipped (not found)"
  elif compgen -G "$ycm_dir/third_party/ycmd/ycm_core.*.so" > /dev/null 2>&1; then
    ycm_status="already compiled"
    success "YouCompleteMe already compiled, skipping"
  else
    info "Compiling YouCompleteMe..."
    python3 "$ycm_dir/install.py" --ts-completer
  fi
}

# =============================================================================
# Section 9: Install Claude Code Plugins
# =============================================================================

install_claude_plugins() {
  plugins_status="skipped (claude CLI not found)"

  if command -v claude &>/dev/null; then
    info "Installing and verifying Claude Code plugins..."
    if bash "$DOTFILES_DIR/.claude/install-plugins.sh" "$DOTFILES_DIR"; then
      plugins_status="installed"
    else
      plugins_status="FAILED"
      setup_failed=1
    fi
  fi
}

# =============================================================================
# Section 9b: Install Codex Plugins
# =============================================================================

install_codex_plugins() {
  # Plugin selection is declarative: .codex/plugins.txt is authoritative.
  codex_plugins_status="skipped (codex CLI not found)"

  if command -v codex &>/dev/null && [[ -f "$DOTFILES_DIR/.codex/plugins.txt" ]]; then
    info "Installing and verifying Codex plugins..."
    if bash "$DOTFILES_DIR/.codex/install-plugins.sh" "$DOTFILES_DIR"; then
      codex_plugins_status="installed"
    else
      codex_plugins_status="FAILED"
      setup_failed=1
    fi
  fi
}

# =============================================================================
# Section 10: Summary
# =============================================================================

print_summary() {
  echo ""
  echo "=== Summary ==="

  if [[ ${#linked[@]} -gt 0 ]]; then
    echo "Linked:"
    for f in "${linked[@]}"; do echo "  + $f"; done
  fi

  if [[ ${#replaced[@]} -gt 0 ]]; then
    echo "Replaced:"
    for f in "${replaced[@]}"; do echo "  ~ $f"; done
  fi

  if [[ ${#skipped[@]} -gt 0 ]]; then
    echo "Skipped (already correct):"
    for f in "${skipped[@]}"; do echo "  - $f"; done
  fi

  echo "$pkg_summary"
  [[ -n "${optional_status:-}" ]] && echo "Optional tools:$optional_status"
  echo "Claude Code: $claude_status"
  echo "Codex CLI: $codex_status"
  echo "AWS CLI: $aws_status"
  echo "uv/uvx: $uv_status"
  echo "PostHog CLI: $posthog_status"
  echo "Vim plugins: $vim_plugins_status"
  echo "YouCompleteMe: $ycm_status"
  echo "Claude plugins: $plugins_status"
  echo "Codex plugins: $codex_plugins_status"
  echo ""
  if [[ "$aws_status" == "installed" ]]; then
    echo "Outsidey injects AWS_PROFILE from its project Codex config. After restarting Codex:"
    echo "  aws sts get-caller-identity"
  fi
  echo "Open Codex /hooks to review the new AWS MCP read-only hook by exact hash."
  echo "On each machine, enable 1Password desktop CLI integration and run 'op account list'."
  echo "Run 'direnv allow' once in each credential-scoped project checkout."
  echo "Run 'op plugin init stripe' from Outsidey if its transparent alias is not initialized."
  echo "Done."
}

main() {
  set -euo pipefail
  preflight
  detect_conflicts
  link_home_dotfiles
  link_config_dirs
  make_vim_dirs
  install_packages
  setup_claude_code
  install_vim_plugins
  install_claude_plugins
  install_codex_plugins
  print_summary
  exit "${setup_failed:-0}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
