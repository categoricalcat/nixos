# Add Railway, Figma, and Jira MCP servers to OpenCode

Status: Config evaluated. Waiting on Home Manager activation and OAuth sign-in.

## Objective

Register Railway, Figma, and Jira as remote MCP servers on the `yifuwuqi` OpenCode daemon, using the OpenCode 2 `mcp.servers` shape.

## Current state

- Host: `yifuwuqi`. OpenCode runs only here (`users/programs/opencode.nix`).
- Live `~/.config/opencode/opencode.json` has one MCP server: local `firecrawl`.
- Shared Home Manager MCP (`users/home/mcp.nix`) also only declares `firecrawl`. Cursor, Claude Code, Codex, and Antigravity consume that file. DSH maps only servers with a `command`.
- OpenCode mapping in `users/programs/opencode.nix` currently treats every `programs.mcp.servers` entry as `type = "local"` with `command`. A URL-only server would fail evaluation.
- The requested Railway snippet uses the v1 shape `mcp.railway`. This flake pins OpenCode 2.6.7, whose docs require `mcp.servers.<name>` ([OpenCode MCP docs](https://opencode.ai/docs/mcp-servers/), scraped 2026-12-29).
- Unrelated staged networking/docs work is already in the index. This change must stay unstaged and leave that work alone.

Official endpoints (scraped 2026-12-29):

| Server  | URL                                | Auth                                                                                                                                                                                                                                 |
| ------- | ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Railway | `https://mcp.railway.com`          | OAuth; user-supplied URL matches [Railway MCP docs](https://docs.railway.com/ai/mcp-server)                                                                                                                                          |
| Figma   | `https://mcp.figma.com/mcp`        | OAuth; [Figma remote MCP docs](https://developers.figma.com/docs/figma-mcp-server/remote-server-installation/)                                                                                                                       |
| Jira    | `https://mcp.atlassian.com/v2/mcp` | OAuth 2.1; official Atlassian MCP, covers Jira plus Confluence and other Atlassian products ([Atlassian getting started](https://support.atlassian.com/atlassian-ai-gateway/docs/get-started-with-the-atlassian-remote-mcp-server/)) |

Figma's catalog now lists OpenCode with remote read/write ([Figma MCP catalog](https://www.figma.com/mcp-catalog)). An older third-party note said Figma OAuth rejected OpenCode; that is counterevidence, not current catalog status.

OpenCode remote servers use OAuth by default. The daemon is the web UI at `https://opencode.aset.love`. After activation, each server still needs a user sign-in (`/mcps` or `opencode mcp auth <name>`). If the browser callback cannot reach the daemon, OpenCode asks for the callback URL to be pasted back.

## Decisions

- Keep these three servers OpenCode-only in `users/programs/opencode.nix`. Do not add them to shared `programs.mcp.servers`, so Cursor/Claude/Codex/Antigravity stay Firecrawl-only unless later requested. Confirmed 2026-12-29.
- Emit OpenCode 2 entries: `type = "remote"`, the official URL, `codemode = false` (same as Firecrawl, so tools stay native for llama.cpp grammar).
- Keep the user's Railway URL `https://mcp.railway.com` and OAuth. Do not switch to the CLI stdio path `railway mcp`.
- Leave the `research` agent Firecrawl-only. `build`/`plan` inherit MCP tools.
- Do not install the Railway CLI or store OAuth tokens in Nix.

Proposed OpenCode entries:

```nix
railway = {
  type = "remote";
  url = "https://mcp.railway.com";
  codemode = false;
};
figma = {
  type = "remote";
  url = "https://mcp.figma.com/mcp";
  codemode = false;
};
jira = {
  type = "remote";
  url = "https://mcp.atlassian.com/v2/mcp";
  codemode = false;
};
```

Merge these into the existing `mcp.servers` attrset next to mapped `firecrawl`.

## Phases

### 1. Config

- [x] (AI) Merge `railway`, `figma`, and `jira` remote servers into `users/programs/opencode.nix` `mcp.servers`.
- [x] (AI) Update `docs/src/services/ai-rocm.md` OpenCode MCP notes.
- [x] (AI) Evaluate `yifuwuqi` OpenCode settings and confirm the four servers plus `validateFiles.config`.
- [x] (AI) `statix check` / `deadnix` on edited Nix files; `git diff` audit.

### 2. Activation and sign-in

- [ ] (User) Home Manager activation for `yi` on `yifuwuqi`, then confirm `opencode.service` restarted from the settings trigger.
- [ ] (User) Sign in each remote server from the OpenCode UI (`/mcps`) or `opencode mcp auth railway|figma|jira`.
- [ ] (AI) After the user reports results, confirm live `opencode.json` contains the three remote servers.

## Rollout order

1. Review this plan, including the open questions.
1. Edit OpenCode config and docs.
1. Evaluate.
1. User activates Home Manager and signs in.

## Open questions

1. Resolved 2026-12-29: OpenCode-only.
1. Resolved 2026-12-29: name the server `jira`. The URL remains Atlassian MCP `https://mcp.atlassian.com/v2/mcp`, so Confluence and other Atlassian tools still appear.
1. Resolved 2026-12-29: add Figma.
