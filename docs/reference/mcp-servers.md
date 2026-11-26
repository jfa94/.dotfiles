# Credentialed MCP server snippets

Setup does not write project or user MCP configuration. Add these by hand. Replace each `<placeholder>` with the value for your account. Credential rules (why helpers call `op-read-locked`, `read_only=true` for Supabase) are in [agent-credentials.md](agent-credentials.md).

## Claude Code, project `.mcp.json`

```json
{
    "mcpServers": {
        "posthog": {
            "type": "http",
            "url": "https://mcp.posthog.com/mcp?mode=cli&project_id=<posthog-project-id>",
            "headersHelper": "printf '{\"Authorization\":\"Bearer %s\"}' \"$(\"$HOME/.config/agent-env/op-read-locked\" 'op://<vault>/<posthog-api-key-item>/credential')\""
        }
    }
}
```

## Claude Code, user scope

For projects without their own server list, and for worktrees:

```sh
claude mcp add-json --scope user posthog '{"type":"http","url":"https://mcp.posthog.com/mcp?mode=cli","headersHelper":"<helper as above, with the generic PostHog key item>"}'
claude mcp add-json --scope user supabase '{"type":"http","url":"https://mcp.supabase.com/mcp?project_ref=<supabase-project-ref>&read_only=true","headersHelper":"<helper as above, with the Supabase access token item>"}'
```

## Codex, project `.codex/config.toml`

Codex reads the token from the environment, set by the project's `.envrc` through `AGENT_ENV_FILE`:

```toml
[mcp_servers.posthog]
url = "https://mcp.posthog.com/mcp?mode=cli&project_id=<posthog-project-id>"
bearer_token_env_var = "POSTHOG_MCP_TOKEN"
required = false
```

A project that should not reach these servers disables them:

```toml
[mcp_servers.supabase]
enabled = false

[mcp_servers.posthog]
enabled = false
```
