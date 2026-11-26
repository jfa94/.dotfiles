# Claude Code cloud environments

`cloud-setup.sh` sets up most of the local Claude Code workflow (shared global instructions,
skills, hooks, plugins, permission rules, Codex/Supabase toolchain) on claude.ai/code cloud VMs.
What it leaves out is listed under [Not set up in cloud](#not-set-up-in-cloud).

Tasks: [set up a cloud environment](../guides/set-up-cloud-environment.md),
[maintain cloud setup](../guides/maintain-cloud-setup.md).

## How it works

Cloud environments run a per-environment setup script as root once per build
(cached ~7 days), **before** Claude Code launches. `cloud-setup.sh` clones this
repo and recreates `~/.claude` + `~/.codex` via symlinks — same mechanism as
`setup.sh` locally — then installs CLIs and plugins.

Codex user configuration is stored in the clone under the non-discovered
source names `.codex/user-config.toml` and `.codex/user-hooks.json`, then linked
to the runtime paths `~/.codex/config.toml` and `~/.codex/hooks.json`. This keeps
the delivery clone from also treating the same files as project-local config.

Global instructions are authored once in `instructions/AGENTS.md` and linked to
both `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md`. Frontend/backend guidance
stays alongside the canonical file and is referenced on demand. Repeat setup
relinks both instruction destinations; it leaves pre-2026-10 stack-guidance
links in `~/.claude` alone. Missing sources, destination directories, and failed
instruction links are reported in the failure summary; cloud setup still exits 0.

Of `.config`, only `.config/git/ignore` is linked (to `~/.config/git/ignore`,
git's default global excludes file); it ignores `.superpowers/` in every repo.
The rest of `.config` (agent-env) is local-only.

Claude skills are an exception to the path-for-path file linking. Section 3 of
`cloud-setup.sh` skips every tracked path under `.claude/skills/*/*`, then links
each skill directory containing a `SKILL.md` as one symlink into
`~/.claude/skills/<name>` (mirroring `link_claude_skills` in `setup.sh`). Files
added to a skill after the last setup run therefore appear at runtime without
re-running setup.

Claude hooks are likewise an exception. Section 3 skips every tracked path
under `.claude/hooks/*` and links `~/.claude/hooks` as one directory symlink to
`.claude/hooks` (`ln -sfn`, mirroring `link_claude_hooks` in `setup.sh`), so
hooks added later need no setup re-run.

## Platform facts

Spike-verified 2026-08:

- Build and session both run as root with `HOME=/root`; a `~/.claude` created
  at build time is fully honored (CLAUDE.md, skills, hooks, settings).
  Re-checked 2026-10-05 on Claude Code 2.1.289 despite Anthropic's docs saying
  cloud sessions run hooks only from the repo and server-managed settings:
  user-level hooks run (`npm install x` is denied) and a plugin SessionStart hook's
  `CLAUDE_ENV_FILE` export reaches Bash.
- The session harness sets `SKIP_PLUGIN_MARKETPLACE=true`, so plugins **must**
  be installed at build time — session-start auto-install never happens.
- **Environment UI env vars reach the session only, NOT the setup script.**
  Anything needing a token at build time can't have it; `cloud-setup.sh`
  therefore never writes credentialed MCP entries from setup-time variables.
  Managed connectors or project-native MCP files are authoritative.
- Setup-script stdout is **not persisted** anywhere on the VM — the script
  tees everything to `/tmp/cloud-setup.log`; read that in-session to diagnose
  build failures.
- Anonymous `api.github.com` is rate-limited (403) from shared cloud egress
  IPs — installers that resolve "latest" via the API fail. `github.com`
  release URLs, including the `releases/latest/download/...` redirect, work
  fine, so `cloud-setup.sh` downloads the latest Supabase CLI that way. The
  version is fixed at build time and kept for the ~7-day cache; a project that
  needs an exact CLI version (outsidey's `db dump`) may refuse it.
- Under Trusted network access, `chatgpt.com` is blocked at the gateway
  (CONNECT 403) → **Codex CLI cannot install** unless the environment uses a
  Custom allowlist including `chatgpt.com` (and `auth.openai.com` for login).
- The session injects its own MCP servers (github, Supabase connector scoped
  to the claude.ai project, PostHog, Google suite) from a per-session config.
- The session repo checkout (`/home/user/<repo>`) is separate from
  `/root/.dotfiles`; the dotfiles clone is config-delivery only.
- Fresh VM per session: nothing persists mid-session → Codex auth repeats per
  session; env vars are the only durable per-environment state.
- Preinstalled: Node 20/21/22 (22 on PATH), npm, pnpm, uvx, git, jq, nvm
  (`/opt/nvm`), claude (`/opt/node22/bin/claude`). No `gh` — GitHub access goes through the
  session-injected github MCP server instead.
- Sessions reuse the cached env snapshot — a dotfiles push does NOT reach
  cloud sessions until the env rebuilds. Force a rebuild by editing the
  environment config (e.g. bump the cache-bust comment in the shim).
- Hook `systemMessage` output is not rendered by the cloud UI (cosmetic only).
  The npm→pnpm hook denies `npm`/`npx` and suggests the pnpm command; verify by
  running `npm install x` and checking the deny reason.

## Project variables from 1Password

A project's variables live in one 1Password Environment (1Password → Developer →
Environments), which stays the single source of truth. A cloud environment (the
claude.ai/code settings) needs two inputs, set as its environment variables:

| Variable                   | Value                                                                                                     |
| -------------------------- | --------------------------------------------------------------------------------------------------------- |
| `OP_SERVICE_ACCOUNT_TOKEN` | A service account with read access to that 1Password Environment only. Access is fixed when the account is created. |
| `OP_ENVIRONMENT_ID`        | Developer → View Environments → Manage environment → Copy environment ID.                                 |

`.claude/hooks/sessionstart-op-env.sh` (cloud only; matcher
`startup|resume|clear|fork`) runs `cloud/op-env/fetch-variables.mjs`, which reads
the Environment with the pinned `@1password/sdk` that `cloud-setup.sh` installs
from `cloud/op-env/pnpm-lock.yaml`. The hook atomically replaces
`$CLAUDE_PROJECT_DIR/.env.local` (mode 0600), the file the 1Password desktop
"Local .env file" destination provides locally. Nothing is exported to the
shell: earlier versions sourced the values into every Bash command, which leaked
them into test runs and every child process. A leftover
`~/.local/state/claude-op-env/exports.sh` from those versions is deleted on success.

- **Guards.** The hook writes only when `.env.local` is git-ignored in the
  project (`git check-ignore`; a project directory that is not a git repository
  is refused) and is absent or carries the hook's marker first line. A
  user-created file or a symlink is left unchanged and reported.
- **Format.** The marker line, then one `NAME='value'` line per variable, which
  Next.js (`@next/env`) and outsidey's `scripts/ads-gaql.py` both read back exactly.

- **Refresh.** On startup, resume, `/clear` and fork; not on compaction, where
  the session's env files persist. One read costs 2 of the token's 1000 hourly reads.
- **Failure.** The session continues with a warning in its context. A failed
  refresh keeps the last values ("may be stale"); a fresh VM has none ("no
  project variables are loaded"). The read times out after 45 s (hook timeout
  60 s). Setting only one of the two inputs is a failure ("configuration
  incomplete"), not an opt-out. A successful refresh removes variables deleted
  in 1Password, so a same-named variable in the cloud UI reappears: remove duplicates.
- **Validation is all-or-nothing.** Names must match `[A-Za-z_][A-Za-z0-9_]*`
  and be unique; `OP_*`, `CLAUDE_*`, `HOME`, `PATH`, `BASH_ENV`, `ENV`,
  `SHELLOPTS` and `BASHOPTS` are reserved; values may not contain NUL, CR, LF,
  `'` or `$`. Neither reader handles multi-line values or an embedded quote, and
  `@next/env` expands `$` even inside single quotes, while `\$` would reach
  `ads-gaql.py` with the backslash. The warning reports only a count, never
  names or values. Other values round-trip exactly (`"`, `\`, `#`, backticks,
  spaces, non-ASCII, empty).
- **Opting out.** Removing both inputs stops loading in sessions created afterwards.
- **Scope.** Values reach only tools that read `.env.local`, as locally. Scripts
  that read secrets only from the process environment (for example outsidey's
  `pnpm e2e:cleanup` and backfill scripts) need them passed explicitly. The
  token itself is visible to Bash, like every cloud UI variable.
- **SDK status.** `@1password/sdk` is 0.x, its README labels Environments reading
  beta, and it publishes no support policy, so the version is pinned exactly in
  `cloud/op-env/package.json`. To bump it, see
  [Bump the 1Password SDK](../guides/maintain-cloud-setup.md#bump-the-1password-sdk).
- **Build time.** The SDK install uses no credentials. Failures appear in the
  setup summary as "1Password SDK install failed" or "1Password SDK skipped (no pnpm)".

## Project Node and dependencies

`.claude/hooks/sessionstart-node-project.sh` (cloud only; matcher
`startup|resume|clear|fork`) prepares `$CLAUDE_PROJECT_DIR` in one script,
because Claude Code runs matching hooks in parallel and the install must follow
the Node switch.

1. **Node.** With an `.nvmrc`, it runs `nvm install`, then adds one
   `export PATH=<version bin>:"$PATH"` line to the session's `CLAUDE_ENV_FILE`,
   so Bash commands (including `pnpm`) use that Node. nvm reads `.nvmrc` each
   session, so version bumps need no rebuild.
2. **Dependencies.** With a `pnpm-lock.yaml`, it runs
   `pnpm install --frozen-lockfile` under that Node (output discarded). Other
   package managers are not handled.

- **Failure.** nvm missing, a failed or timed-out Node install (90 s), or an
  unwritable env file leaves the image default Node and adds a warning naming
  the cause; the dependency install is then skipped rather than run on the
  wrong Node. A failed, timed-out (240 s) or pnpm-less install adds
  "Dependencies not installed: <cause>". Hook timeout is 360 s; the session
  always continues.
- **Scope.** Neither file at the project root (including multi-repo sessions,
  whose project directory sits above the clones) is a silent no-op. Like the
  1Password variables, the PATH change reaches Bash commands and their
  children only; hooks and MCP servers keep Node 22. The install runs in the
  hook's environment, without the 1Password variables.
- **Network.** Node downloads come from `nodejs.org`, packages from
  `registry.npmjs.org`.

## Not set up in cloud

- **Home dotfiles** — `.zshrc`, `.zprofile`, `.gitconfig`, `.gitignore`, `.vimrc`,
  `.ideavimrc` and `.tmux.conf` are not linked; only `.config/git/ignore` is.
- **`~/.agents/skills`** — shared skills are linked into `~/.claude/skills` only, so
  Codex in cloud sees no shared skills.
- **Codex plugins** — the Codex CLI is installed, but no Codex plugin is.
- **AWS CLI** — SSO creds last 12–24h; per-session ritual judged not worth it.
  AWS work stays local.
- **claude-in-chrome** — no browser on the VM.
- **Local 1Password injection** — personal `op://` references, `agent-env-run`
  and the `op` CLI are not used in cloud. Project variables come from a
  project-scoped 1Password Environment (see above); everything else uses
  managed connectors.
