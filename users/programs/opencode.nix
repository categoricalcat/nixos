{
  config,
  pkgs,
  lib,
  osConfig ? null,
  ...
}:
let
  ai = import ../../modules/services/ai/models.nix { inherit lib; };
  personal = config.home.username == "yi";
  researchModel = ai.defaultModels.opencodeResearch;
  localModel = researchModel.route;
  fastVariant = "fast";
  researchVariant = "research";
  # Max 3 tool rounds + 1 final text response on yifuwuqi's single-slot APU.
  lightWorkerSteps = 4;

  rule = action: resource: effect: { inherit action resource effect; };
  allow = action: resource: rule action resource "allow";
  deny = action: resource: rule action resource "deny";
  # Scoped to build and plan only; putting this globally would override
  # explore/general's built-in `subagent * deny`. `ask` would park the
  # background job before `jobs.start` until someone approves it.
  localAgent = {
    model = localModel;
    permissions = [ (allow "subagent" "*") ];
  };
  # Match built-in `general` subagent bounds; global `policies` enforce
  # secret, websearch, and privileged-shell denies on top.
  workerPermissions = [
    (deny "question" "*")
    (deny "subagent" "*")
  ];
  remoteMcp = url: {
    type = "remote";
    inherit url;
  };
in
{
  # yifuwuqi is the sole agent orchestrator; client hosts access OpenCode
  # through https://opencode.aset.love and run zero local harnesses.
  config = lib.mkIf (osConfig != null && osConfig.networking.hostName == "yifuwuqi") {
    programs.opencode = {
      enable = true;
      package = pkgs.opencode;
      # Fails the build when a key no longer exists in the OpenCode 2 schema
      # (`contextWindow`, `tools`, `variant`, … were all silently dropped in
      # the v1 → v2 migration and only surfaced at runtime).
      validateFiles.config = true;

      settings = {
        model = localModel;
        # Research is read-only/web-only and cannot edit or run shell commands,
        # so it is opt-in rather than the default for every session.
        default_agent = "build";
        # Built-in websearch ships Exa (mcp.exa.ai); disable it and serve local
        # SearXNG via firecrawl_search instead.
        websearch = false;

        # OpenCode sizes every request from `limit.context` (capped by
        # `limit.input`), keeps `buffer` of it free, and starts auto-compaction
        # at the rest. `buffer` is left at its default — the larger of 15% and
        # 16k, so 82,304 on the 96k Qwen4 window and 49,536 on 64k. Only
        # `keep.tokens` needs pinning: its default of 15000 is a fixed count,
        # so on starry-ocean's 32k window the summary plus the kept tail alone
        # exceed the 16,768-token trigger and compaction cannot fit. 8000 keeps
        # recent turns verbatim and fits every registered window.
        compaction = {
          auto = true;
          background = true;
          keep.tokens = 8000;
        };

        # Ordered policies: `tool.use` runs as a post-evaluation hook in
        # Permission.evaluate across every agent and after saved approvals, so
        # invariant secret/shell/websearch denies cannot be shadowed by agent
        # allows or leaked into locked-down built-in agents (summary/title).
        policies = [
          (deny "provider.use" "*")
          (deny "websearch.use" "*")
          (deny "tool.use" "websearch:*")
        ]
        ++ lib.map (id: allow "provider.use" id) (
          lib.optional personal "deepseek" ++ lib.mapAttrsToList (_: p: p.id) ai.llamaProviders
        )
        # OpenCode 2's wildcard matcher turns `*` into `.*` with no globstar
        # semantics, and FileAccess resolves interior paths relative without a
        # leading `/` while directory reads have no trailing `/`. The 4 forms
        # match exact dirs and descendants both relative and absolute (so
        # `*/secrets*` also covers `/run/secrets`) without blocking the secrets
        # or ai-ssh docs. `external_directory`
        # additionally gates grep/glob/shell outside the workspace.
        ++ lib.map (p: deny "tool.use" "${p.action}:${p.pattern}") (
          lib.cartesianProduct {
            action = [
              "read"
              "edit"
              "external_directory"
            ];
            pattern =
              lib.concatMap
                (dir: [
                  dir
                  "${dir}/*"
                  "*/${dir}"
                  "*/${dir}/*"
                ])
                [
                  "secrets"
                  "persist/keys"
                  ".ssh"
                ];
          }
        )
        # Remote-access and privileged binaries are denied outright; `ai-ssh`
        # is the only sanctioned remote lane (read-only, server-enforced).
        # The RTK plugin (below) judges rewrites only against `permissions`,
        # not these `policies`, and passes unknown commands through
        # (`sops x` -> `rtk sops x`), so every deny is mirrored under rtk's
        # passthrough and its argv-executing subcommands.
        ++ lib.map (p: deny "tool.use" "shell:${p.prefix}${p.cmd}") (
          lib.cartesianProduct {
            prefix = [
              ""
              "rtk "
              "rtk bypass "
              "rtk err "
              "rtk proxy "
              "rtk run "
              "rtk summary "
              "rtk test "
            ];
            cmd = [
              "mosh*"
              "nix switch*"
              "nixos-rebuild boot*"
              "nixos-rebuild switch*"
              "nixos-rebuild test*"
              "rsync*"
              "scp*"
              "sops*"
              "ssh*"
              "sshfs*"
              "sudo*"
            ];
          }
        );

        # `build` and `plan` inherit built-in `* * allow` (covering MCP
        # `firecrawl_*`) and only add `subagent * allow`. Auxiliary built-in
        # agents (`title`, `summary`, `explore`) pin `localModel` so heavy
        # sessions never queue titles, short summaries, or codebase searches on
        # yitaishi's `--parallel 1` slot (`title` and `summary` disable thinking
        # via `#fast`; the `compaction` agent stays unpinned so a heavy
        # transcript compacts on the session model, while the settings-level
        # `compaction` block above fixes the trigger and kept-tail budget).
        agents = {
          build = localAgent;
          plan = localAgent;
          title.model = "${localModel}#${fastVariant}";
          summary.model = "${localModel}#${fastVariant}";
          explore = {
            description = "Read-only search subagent on yifuwuqi's slow single-slot APU (Qwen3.5 9B, ~8.5 tok/s). Use ONLY with \"quick\" thoroughness for small 1-3 step pattern/keyword lookups (one at a time); never fan out parallel calls or use \"medium\"/\"very thorough\", which stalls the session";
            model = localModel;
            steps = lightWorkerSteps;
          };
          light = {
            description = "Light-work-only worker on yifuwuqi's slow APU (Qwen3.5 9B, ~8.5 tok/s, single slot, 24/7). Use ONLY for small, bounded 1-3 step lookups or short checks (one at a time); never delegate multi-file analysis, coding, or heavy tasks or the session will stall waiting to finish";
            mode = "subagent";
            model = localModel;
            steps = lightWorkerSteps;
            permissions = workerPermissions;
          };
          heavy = {
            description = "Cross-GPU worker on yitaishi (Qwen4-35B-A3B, 96k, xhigh reasoning) for deep architecture, debugging, and diff review offload when yitaishi is online";
            mode = "subagent";
            model = ai.defaultModels.workstationAgent.route;
            permissions = workerPermissions;
          };
          research = {
            description = "Rigorous evidence-first research through local SearXNG and Firecrawl";
            # `all` lets build/plan delegate to it as a subagent too.
            mode = "all";
            # Follow the registry default so model upgrades do not require a
            # second agent edit. Agent `request.body` is never sent in v2, so
            # sampling lives on the model variant.
            model = "${localModel}#${researchVariant}";
            system = builtins.readFile ../../packages/ai-policies/prompts/research.md;
            # OpenCode 2 evaluates agent permissions last-match-wins, so the
            # blanket deny comes first and explicit allows follow; invariant
            # secret denies apply globally via `policies` (`tool.use`).
            permissions = [
              (deny "*" "*")
            ]
            ++ lib.map (action: allow action "*") [
              "read"
              "grep"
              "glob"
              "skill"
              "webfetch"
              "question"
              # v2 names MCP tools `<server>_<tool>` (`firecrawl_firecrawl_search`).
              "firecrawl_*"
            ]
            ++ [
              (rule "read" "*.env" "ask")
              (rule "read" "*.env.*" "ask")
              (allow "read" "*.env.example")
            ];
          };
        };

        providers =
          lib.optionalAttrs personal {
            deepseek.settings.apiKey = "{file:/run/secrets/tokens/deepseek}";
          }
          // lib.mapAttrs' (
            host: p:
            lib.nameValuePair p.id {
              inherit (p) name;
              package = "@opencode/ai/providers/openai-compatible";
              settings.baseURL = p.baseURL;
              models = lib.recursiveUpdate (ai.opencodeModelsForHost host) (
                lib.optionalAttrs (host == researchModel.targetHost) {
                  ${researchModel.name}.variants = [
                    {
                      id = fastVariant;
                      body.chat_template_kwargs.enable_thinking = false;
                    }
                    {
                      id = researchVariant;
                      body.temperature = 0.2;
                    }
                  ];
                }
              );
            }
          ) ai.llamaProviders;
      }
      # Shared servers from programs.mcp in the v2
      # `mcp.servers` shape; Home Manager's `enableMcpIntegration` still
      # emits the deprecated v1 `mcp.<name>` form. Firecrawl keeps
      # `codemode = false`: its four tools cost ~1.9k tokens, llama.cpp's
      # grammar handles them natively, and `research` allows them by name.
      # Every other MCP server stays in Code Mode (the OpenCode default),
      # because a direct-listed server inlines its whole schema into every
      # request — Railway alone is 150 tools / ~65k tokens, which left a 96k
      # Qwen4 session only ~3k of headroom after compaction and re-triggered
      # it 31 times in one session. In Code Mode the same server costs one
      # namespace line and the agent resolves signatures with `search`.
      # Railway/Figma/Jira stay OpenCode-only remotes; shared mcp.json is
      # still Firecrawl for the other clients.
      // {
        mcp.servers =
          lib.mapAttrs (_: s: {
            type = "local";
            command = [ s.command ] ++ s.args;
            environment = s.env;
            codemode = false;
          }) config.programs.mcp.servers
          // {
            railway = remoteMcp "https://mcp.railway.com";
            figma = remoteMcp "https://mcp.figma.com/mcp";
            jira = remoteMcp "https://mcp.atlassian.com/v2/mcp";
          };
      };
    };

    xdg.configFile."opencode/plugins/rtk.ts".source = "${pkgs.rtk.src}/hooks/opencode/rtk.ts";
  };
}
