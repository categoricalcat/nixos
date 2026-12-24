# Shared DeepSeek Harness Cordis patch builder consumed on yifuwuqi by the
# interactive Home Manager profile (home.nix) and headless auto-maintenance
# (forgejo-runner.nix).
{ lib, pkgs }:
let
  ai = import ../models.nix { inherit lib; };
in
/**
  Generate a Cordis patch YAML derivation routing `dsh` to the `models.nix`
  `llama-cpp` endpoints, configuring 64k-safe compaction headroom, and
  mounting `auto-continue-max-tokens`.
*/
{
  name ? "dsh-cordis.patch.yml",
  localOnly ? false,
  extraRows ? [ ],
  extraInserts ? [ ],
}:
(pkgs.formats.yaml { }).generate name (
  [
    {
      id = "llm-pi-ai";
      config.providers = lib.mapAttrs' (
        host: p:
        let
          models = ai.toolModelsForHost host;
          defaultReasoning = "high";
          modelEntries = lib.mapAttrsToList (
            modelId: m:
            {
              id = modelId;
              name = modelId;
              contextWindow = m.contextLength;
              input = [ "text" ];
            }
            // (
              # pi-ai's qwen-chat-template sends a boolean only. Models with
              # explicit efforts use openai reasoning_effort (including an
              # explicit "off" on Qwen4 to override its server-side xhigh default).
              if m ? reasoningEfforts then
                {
                  compat.thinkingFormat = "openai";
                  compat.supportsReasoningEffort = true;
                  reasoningEfforts = lib.genAttrs m.reasoningEfforts lib.id;
                }
              else
                {
                  compat.thinkingFormat = "qwen-chat-template";
                  reasoningEfforts = {
                    off = null;
                    high = "high";
                  };
                }
            )
          ) models;
          unsupported = map (m: m.id) (
            builtins.filter (m: !(m.reasoningEfforts ? ${defaultReasoning})) modelEntries
          );
        in
        assert lib.assertMsg (models != { }) "dsh/patch.nix: no tool models in models.nix target ${host}";
        assert lib.assertMsg (unsupported == [ ])
          "dsh/patch.nix: provider ${p.id} default reasoning '${defaultReasoning}' unsupported by: ${lib.concatStringsSep ", " unsupported}";
        lib.nameValuePair p.id {
          displayName = p.name;
          apiKeyEnv = "LLAMA_CPP_API_KEY";
          api = "openai-completions";
          inherit (p) baseURL;
          # llama-server rejects the developer role and max_completion_tokens.
          compat = {
            supportsDeveloperRole = false;
            maxTokensField = "max_tokens";
          };
          # Capability ceiling, not per-model `maxTokens`: a model-level cap stamps
          # a fixed request max_tokens and makes compaction-basic subtract it on top
          # of headroomTokens; provider-level defaultMaxTokens lets pi-ai's
          # clampMaxTokensToContext fit max_tokens dynamically to remaining context
          # up to this ceiling.
          defaultMaxTokens = lib.foldl' lib.max 0 (lib.mapAttrsToList (_: m: m.maxOutputTokens) models);
          # Explicit route-wide DSH default independent of Nix attrset key order;
          # validated above against every model on this provider.
          reasoning = defaultReasoning;
          models = modelEntries;
        }
      ) (if localOnly then { inherit (ai.llamaProviders) yifuwuqi; } else ai.llamaProviders);
    }
    {
      id = "agent-default-model";
      config = {
        inherit (ai.defaultModels.opencodeResearch) provider;
        model = ai.defaultModels.opencodeResearch.name;
      };
    }
    # Local models run 64k-96k windows; upstream's default headroomTokens
    # (65536) leaves `contextWindow - headroomTokens <= 0` on 64k Qwen3.5 9B.
    # With no fixed request cap, min(80% of context, context - 16384) is
    # 78643 on Qwen4 and 49152 on Qwen3.5. The web postPatch mirrors this.
    {
      id = "compaction-basic";
      config.headroomTokens = 16384;
    }
  ]
  # Web access goes only through the Firecrawl MCP (`mcp-manager`). The built-in
  # providers reach the DeepSeek Search/Fetch APIs with DEEPSEEK_API_KEY or fetch
  # any URL, loopback included. The `web` service stays: preset `tool-web` rows
  # inject it, so their web_search/web_fetch fail as WEB_PROVIDER_UNAVAILABLE.
  ++
    map
      (id: {
        inherit id;
        disabled = true;
      })
      [
        "web-search-deepseek"
        "web-deepseek-api"
        "web-fetch-http"
        "tool-web"
      ]
  ++ extraRows
  ++ [
    {
      insert = [
        {
          id = "auto-continue-max-tokens";
          name = pkgs.writeText "auto-continue-max-tokens.mjs" (
            builtins.readFile ./auto-continue-max-tokens.mjs
          );
        }
      ]
      ++ extraInserts;
    }
  ]
)
