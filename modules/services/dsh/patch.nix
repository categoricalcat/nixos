# Shared DeepSeek Harness Cordis patch builder consumed on yifuwuqi by the
# interactive Home Manager profile (home.nix) and headless auto-maintenance
# (forgejo-runner.nix).
{ lib, pkgs }:
let
  ai = import ../ai/models.nix { inherit lib; };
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
        in
        assert lib.assertMsg (models != { }) "dsh/patch.nix: no tool models in models.nix target ${host}";
        lib.nameValuePair p.id {
          displayName = p.name;
          apiKeyEnv = "LLAMA_CPP_API_KEY";
          api = "openai-completions";
          inherit (p) baseURL;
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
          defaultMaxTokens = lib.foldl' lib.max 0 (lib.mapAttrsToList (_: m: m.maxOutputTokens) models);
          reasoning = lib.findFirst (effort: effort != null) "high" (
            lib.mapAttrsToList (_: m: m.reasoningEffort or null) models
          );
          models = lib.mapAttrsToList (modelId: m: {
            id = modelId;
            name = modelId;
            contextWindow = m.contextLength;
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
          }) models;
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
    # 16384 triggers compaction at 26.2k/32.8k (80%) on Qwen4 and
    # 49.2k/65.5k (75%) on Qwen3.5 9B while defaulting compaction's summary
    # maxTokens to 16384. Serves CLI/TUI/headless profiles; web presets inherit
    # the same default from dsh.service's postPatch.
    {
      id = "compaction-basic";
      config.headroomTokens = 16384;
    }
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
