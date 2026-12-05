{
  config,
  pkgs,
  lib,
  osConfig ? null,
  ...
}:
let
  ai = import ../../modules/services/ai/models.nix { inherit lib; };
  inherit (import ../../modules/addresses.nix) hosts;
  hostName = if osConfig == null then null else osConfig.networking.hostName;
  # Firecrawl's API listens on yifuwuqi's localhost only, so the MCP (declared
  # in users/home/mcp.nix via programs.mcp) and the research agent exist there
  # alone; other hosts keep only the built-in agents.
  onYifuwuqi = hostName == "yifuwuqi";

  # yifuwuqi's router listens on loopback only, so only yifuwuqi can reach it.
  llamaProviders = lib.filterAttrs (host: _: host != "yifuwuqi" || onYifuwuqi) {
    yifuwuqi = {
      id = "local";
      name = "Local (yifuwuqi)";
    };
    yitaishi = {
      id = "yitaishi";
      name = "Workstation (yitaishi)";
    };
  };
  researchModel = ai.defaultModels.opencodeResearch;
  researchVariant = "research";
  cloudModel = "deepseek/deepseek-flash";

  rule = action: resource: effect: { inherit action resource effect; };
  allow = action: resource: rule action resource "allow";
  deny = action: resource: rule action resource "deny";
  # Scoped to build and plan only; putting this globally would override
  # explore/general's built-in `subagent * deny`. `ask` would park the
  # background job before `jobs.start` until someone approves it.
  subagentAllow = [ (allow "subagent" "*") ];
in
{
  config = {
    programs.opencode = {
      enable = true;
      package = pkgs.opencode;
      # Fails the build when a key no longer exists in the OpenCode 2 schema
      # (`contextWindow`, `tools`, `variant`, … were all silently dropped in
      # the v1 → v2 migration and only surfaced at runtime).
      validateFiles.config = true;

      settings = {
        model = cloudModel;
        # Research is read-only/web-only and cannot edit or run shell commands,
        # so it is opt-in rather than the default for every session.
        default_agent = "build";
        # Built-in websearch ships Exa (mcp.exa.ai); disable it on all hosts
        # (yifuwuqi serves local SearXNG via firecrawl_search).
        websearch = false;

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
          [ "deepseek" ] ++ lib.mapAttrsToList (_: p: p.id) llamaProviders
        )
        # OpenCode 2's wildcard matcher turns `*` into `.*` with no globstar
        # semantics, and FileAccess resolves interior paths relative without a
        # leading `/` while directory reads have no trailing `/`. The 4 forms
        # match exact dirs and descendants both relative and absolute (so
        # `*/secrets*` also covers `/run/secrets`) without blocking
        # `docs/src/services/secrets.md` or `ai-ssh.md`. `external_directory`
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

        # Plain values only: settings is a JSON option, so host-conditional
        # agents use `lib.optionalAttrs` rather than `mkIf`. `build` and `plan`
        # inherit built-in `* * allow` (covering MCP `firecrawl_*` on yifuwuqi)
        # and only add `subagent * allow`; omitting top-level `permissions` keeps
        # `summary`, `title`, `explore`, and `general` at their built-in bounds.
        agents = {
          build.permissions = subagentAllow;
          # `#max` selects the model variant; v2 dropped the agent-level `variant` key.
          plan = {
            model = "${cloudModel}#max";
            permissions = subagentAllow;
          };
        }
        // lib.optionalAttrs onYifuwuqi {
          research = {
            description = "Rigorous evidence-first research through local SearXNG and Firecrawl";
            # `all` lets build/plan delegate to it as a subagent too.
            mode = "all";
            # Follow the registry default so model upgrades do not require a
            # second agent edit. Agent `request.body` is never sent in v2, so
            # sampling lives on the model variant.
            model = "${llamaProviders.${researchModel.targetHost}.id}/${researchModel.name}#${researchVariant}";
            system = builtins.readFile ../../modules/services/ai/research-prompt.md;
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

        providers = {
          deepseek.settings.apiKey = "{file:/run/secrets/tokens/deepseek}";
        }
        // lib.mapAttrs' (
          host: p:
          lib.nameValuePair p.id {
            inherit (p) name;
            package = "@opencode/ai/providers/openai-compatible";
            settings.baseURL = "http://${
              if hostName == host then "127.0.0.1" else hosts.${host}.network.vpn.ipv4.host
            }:${toString hosts.${host}.services.llama-cpp.port}/v1";
            models = lib.recursiveUpdate (ai.opencodeModelsForHost host) (
              lib.optionalAttrs (host == researchModel.targetHost) {
                ${researchModel.name}.variants = [
                  {
                    id = researchVariant;
                    body.temperature = 0.2;
                  }
                ];
              }
            );
          }
        ) llamaProviders;
      }
      # Shared servers from programs.mcp (users/home/mcp.nix) in the v2
      # `mcp.servers` shape; Home Manager's `enableMcpIntegration` still
      # emits the deprecated v1 `mcp.<name>` form. Code Mode stays off so
      # tools remain native for llama.cpp's grammar and research's allow-list.
      // lib.optionalAttrs (config.programs.mcp.servers != { }) {
        mcp.servers = lib.mapAttrs (_: s: {
          type = "local";
          command = [ s.command ] ++ s.args;
          environment = s.env;
          codemode = false;
        }) config.programs.mcp.servers;
      };
    };

    xdg.configFile."opencode/plugins/rtk.ts".source = "${pkgs.rtk.src}/hooks/opencode/rtk.ts";
  };
}
