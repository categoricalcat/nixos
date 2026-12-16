{
  pkgs,
  lib,
  config,
  osConfig ? null,
  ...
}:
let
  ai = import ../ai/models.nix { inherit lib; };
in
{
  # yifuwuqi is the sole agent orchestrator; client hosts access dsh through
  # https://dsh.aset.love and run zero local harnesses.
  config = lib.mkIf (osConfig != null && osConfig.networking.hostName == "yifuwuqi") {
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
      # truth as OpenCode/Cursor/Claude (users/home/mcp.nix). Only stdio
      # entries are declared.
      file.".dsh/cordis.patch.yml".source = import ./patch.nix { inherit lib pkgs; } {
        extraRows = [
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
          # Route first-prompt titles to yifuwuqi's 24/7 Qwen3.5 9B (selected at its
          # lowest effort, `off`) so heavy sessions never queue a 5-word title
          # behind yitaishi's `--parallel 1` slot. Restates dsh-base's required
          # execution bounds because a Cordis row patch replaces `config`.
          {
            id = "session-title-llm";
            config = {
              targetWords = 5;
              targetCjkCharacters = 10;
              maxInputBytes = 4096;
              maxOutputTokens = 4096;
              timeoutMs = 60000;
              inherit (ai.defaultModels.opencodeResearch) provider;
              model = ai.defaultModels.opencodeResearch.name;
            };
          }
          # Authorize cross-GPU subagent model selection in web sessions
          # (`preset-standard` already mounts `tool-subagent` with
          # `modelSelection = true` and `modelDiscovery = true`).
          {
            id = "subagent-model-selection-settings";
            config = {
              enabled = true;
              allowedModels = lib.concatLists (
                lib.mapAttrsToList (
                  host: p:
                  lib.mapAttrsToList (model: _: {
                    provider = p.id;
                    inherit model;
                  }) (ai.toolModelsForHost host)
                ) ai.llamaProviders
              );
            };
          }
        ]
        ++ lib.optional config.programs.mcp.enable {
          id = "mcp-manager";
          config.servers = lib.mapAttrs (_: s: {
            transport = "stdio";
            inherit (s) command args env;
          }) (lib.filterAttrs (_: s: s.command != null) config.programs.mcp.servers);
        };
        extraInserts = [
          {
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
                  config.prefix = builtins.readFile ../../../packages/ai-policies/prompts/research.md;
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
          }
        ];
      };
    };
  };
}
