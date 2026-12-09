# Shared DeepSeek Harness Cordis patch builder consumed by interactive Home
# Manager profiles (home.nix) and headless auto-maintenance (forgejo-runner.nix).
{ lib, pkgs }:
let
  ai = import ../ai/models.nix { inherit lib; };
  inherit (import ../../addresses.nix) hosts;

  # yifuwuqi's router is loopback-only. --models-max 1 unloads the resident
  # preset before loading the requested one, so Ornith and Starry Ocean are
  # the two options. dsh on that host defaults to Ornith.
  allProviders = {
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
in
/**
  Generate a Cordis patch YAML derivation routing `dsh` to the `models.nix`
  `llama-cpp` endpoints, configuring 64k-safe compaction headroom, and
  mounting `auto-continue-max-tokens`.
*/
{
  name ? "dsh-cordis.patch.yml",
  hostName,
  localOnly ? false,
  extraRows ? [ ],
  extraInserts ? [ ],
}:
let
  onYifuwuqi = hostName == "yifuwuqi";
in
(pkgs.formats.yaml { }).generate name (
  [
    {
      id = "llm-pi-ai";
      config.providers =
        lib.mapAttrs'
          (
            host: p:
            let
              models = toolModels host;
              opencodeModels = ai.opencodeModelsForHost host;
            in
            lib.nameValuePair p.id {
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
              models = lib.mapAttrsToList (modelId: m: {
                id = modelId;
                name = modelId;
                contextWindow = opencodeModels.${modelId}.limit.context;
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
          )
          (
            lib.filterAttrs (
              host: _: (!localOnly || host == hostName) && (host != "yifuwuqi" || onYifuwuqi)
            ) allProviders
          );
    }
    {
      id = "agent-default-model";
      config =
        if onYifuwuqi then
          {
            provider = allProviders.yifuwuqi.id;
            model = ai.defaultModels.opencodeResearch.name;
          }
        else
          {
            provider = allProviders.yitaishi.id;
            model = lib.elemAt (lib.attrNames (toolModels "yitaishi")) 0;
          };
    }
    # Local models run 64k-96k windows; upstream's default headroomTokens
    # (65536) leaves `contextWindow - headroomTokens <= 0` on 64k Ornith.
    # 16384 triggers compaction at 78.6k/98.3k (80%) on Smaug and
    # 49.2k/65.5k (75%) on Ornith while defaulting compaction's summary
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
