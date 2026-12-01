{
  pkgs,
  lib,
  config,
  osConfig ? null,
  ...
}:
let
  ai = import ../ai/models.nix { inherit lib; };
  inherit (import ../../addresses.nix) hosts;
  hostName = if osConfig == null then null else osConfig.networking.hostName;
  onYifuwuqi = hostName == "yifuwuqi";
  # yifuwuqi's router is loopback-only. --models-max 1 unloads the resident
  # preset before loading the requested one, so Ornith and Starry Ocean are
  # the two options. dsh on that host defaults to Ornith.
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

  toolModels = host: lib.filterAttrs (_: m: m.tools && m.reasoning) (ai.modelsForHost host);

  defaultRoute =
    if onYifuwuqi then
      {
        provider = llamaProviders.yifuwuqi.id;
        model = ai.defaultModels.opencodeResearch.name;
      }
    else
      {
        provider = llamaProviders.yitaishi.id;
        model = lib.elemAt (lib.attrNames (toolModels "yitaishi")) 0;
      };

  provider =
    host: p:
    let
      models = toolModels host;
      opencodeModels = ai.opencodeModelsForHost host;
    in
    {
      displayName = p.name;
      apiKeyEnv = "LLAMA_CPP_API_KEY";
      api = "openai-completions";
      baseURL = "http://${
        if hostName == host then "127.0.0.1" else hosts.${host}.network.vpn.ipv4.host
      }:${toString hosts.${host}.services.llama-cpp.port}/v1";
      # llama-server rejects the developer role and max_completion_tokens.
      # qwen-chat-template is what turns the effort menu into enable_thinking.
      compat = {
        supportsDeveloperRole = false;
        maxTokensField = "max_tokens";
        thinkingFormat = "qwen-chat-template";
      };
      # Capability ceiling, not per-model `maxTokens`: a model-level cap stamps
      # a fixed request max_tokens and makes compaction-basic subtract it on top
      # of headroomTokens; provider-level defaultMaxTokens lets pi-ai's
      # clampMaxTokensToContext fit max_tokens dynamically to remaining context
      # up to this ceiling.
      defaultMaxTokens = lib.foldl' lib.max 0 (
        lib.mapAttrsToList (modelId: _: opencodeModels.${modelId}.limit.output) models
      );
      reasoning = lib.findFirst (effort: effort != null) "high" (
        lib.mapAttrsToList (_: m: m.reasoningEffort or null) models
      );
      models = lib.mapAttrsToList (
        modelId: m:
        let
          limit = opencodeModels.${modelId}.limit;
        in
        {
          id = modelId;
          name = modelId;
          contextWindow = limit.context;
          input = [ "text" ];
          reasoningEfforts = {
            off = null;
          }
          // lib.optionalAttrs ((m.reasoningEffort or null) == null) { high = "high"; }
          // lib.optionalAttrs ((m.reasoningEffort or null) != null) {
            low = "low";
            medium = "medium";
            ${m.reasoningEffort} = m.reasoningEffort;
          };
        }
      ) models;
    };
in
{
  config = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    home = {
      packages = [ pkgs.deepseek-harness ];

      # Placeholder only. The router has no auth; dsh refuses a route whose
      # named credential is unset. Any non-empty DSH_TELEMETRY_DISABLED opts
      # out of the feedback exporter.
      sessionVariables = {
        LLAMA_CPP_API_KEY = "local";
        DSH_TELEMETRY_DISABLED = "1";
      };

      # Home patch outranks every profile's cordis.patch.yml, including a
      # Models-page rewrite of that file. dsh 0.2.2-rc.3 has no
      # dsh-llm-pi-ai/provider subpath; the row override is the whole config.
      #
      # The web bundle mounts dsh-mcp-manager as row `mcp-manager` with no
      # servers; a patch replaces its whole `servers` map. Same source of
      # truth as OpenCode/Cursor/Claude (users/home/mcp.nix), so the row exists
      # only where that module enables it (yifuwuqi: Firecrawl/SearXNG are
      # loopback there). Only stdio entries are declared.
      file.".dsh/cordis.patch.yml".source = (pkgs.formats.yaml { }).generate "dsh-cordis.patch.yml" (
        [
          {
            id = "llm-pi-ai";
            config.providers = lib.mapAttrs' (host: p: lib.nameValuePair p.id (provider host p)) llamaProviders;
          }
          {
            id = "agent-default-model";
            config = defaultRoute;
          }
          # Local models run 64k-96k windows; upstream's default headroomTokens
          # (65536) leaves `contextWindow - headroomTokens <= 0` on 64k Ornith.
          # 16384 triggers compaction at 78.6k/98.3k (80%) on Smaug and
          # 49.2k/65.5k (75%) on Ornith while defaulting compaction's summary
          # maxTokens to 16384. Serves CLI/TUI profiles; web presets inherit the
          # same default from dsh.service's postPatch.
          {
            id = "compaction-basic";
            config.headroomTokens = 16384;
          }
          # bwrap mounts a fresh `--tmpfs /tmp` before binding each extra root;
          # granting `/tmp/ai` lets native file tools and sandboxed bash share
          # session scratch scripts per etiquette §8 (modules/common.nix creates
          # `/tmp/ai` on all hosts; dsh.service creates it inside PrivateTmp).
          {
            id = "sandbox-policy";
            config = {
              mode = "workspace-write";
              additionalWritableRoots = [ "/tmp/ai" ];
            };
          }
          {
            insert = [
              {
                id = "auto-continue-max-tokens";
                name = toString ./auto-continue-max-tokens.mjs;
              }
            ]
            ++ lib.optional onYifuwuqi {
              id = "preset-research";
              name = "@deepseek-ai/dsh-agent-preset";
              config = {
                id = "research";
                name = "Research";
                description = "Read-only, evidence-first research through Firecrawl";
                order = 5;
                plugins = [
                  {
                    id = "persona";
                    name = "@deepseek-ai/dsh-persona";
                    config.prefix = builtins.readFile ../ai/research-prompt.md;
                  }
                  {
                    id = "agent-instructions";
                    name = "@deepseek-ai/dsh-agent-instructions";
                    config.maxBytes = 65536;
                  }
                  {
                    id = "time-context";
                    name = "@deepseek-ai/dsh-time-context";
                  }
                  {
                    id = "tool-fs";
                    name = "@deepseek-ai/dsh-tool-fs";
                    config = {
                      readImage = false;
                      write = false;
                      edit = false;
                      applyPatch = false;
                    };
                  }
                  {
                    id = "tool-fs-search";
                    name = "@deepseek-ai/dsh-tool-fs-search";
                    config.sampleOverCapGlobResults = false;
                  }
                  {
                    id = "skill-filesystem";
                    name = "@deepseek-ai/dsh-skill-filesystem";
                  }
                  {
                    id = "tool-skill";
                    name = "@deepseek-ai/dsh-tool-skill";
                  }
                  {
                    id = "compaction";
                    name = "cordis:group";
                    group = true;
                    isolate = {
                      compaction = true;
                      toolResultPruner = true;
                    };
                    config = [
                      {
                        id = "compaction-basic";
                        name = "@deepseek-ai/dsh-compaction-basic";
                      }
                      {
                        id = "command-compact";
                        name = "@deepseek-ai/dsh-command-compact";
                      }
                      {
                        id = "tool-result-pruner";
                        name = "@deepseek-ai/dsh-compaction-tool-result-pruner";
                        config = {
                          thresholdChars = 8192;
                          headChars = 4096;
                          tailChars = 1024;
                        };
                      }
                    ];
                  }
                  {
                    id = "tool-ask-user";
                    name = "@deepseek-ai/dsh-tool-ask-user";
                  }
                ];
              };
            };
          }
        ]
        ++ lib.optional config.programs.mcp.enable {
          id = "mcp-manager";
          config.servers = lib.mapAttrs (_: s: {
            transport = "stdio";
            inherit (s) command args env;
          }) (lib.filterAttrs (_: s: s.command != null) config.programs.mcp.servers);
        }
      );
    };
  };
}
