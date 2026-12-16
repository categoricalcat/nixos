{
  config,
  lib,
  pkgs,
  allAddresses,
  systemdHardening,
  ...
}:

let
  ai = import ../models.nix { inherit lib; };
  yamlFormat = pkgs.formats.yaml { };
  jsonFormat = pkgs.formats.json { };

  cfg = config.yi.services.sillytavern;
  stPackagePath = "lib/node_modules/sillytavern";
  stRoot = "${cfg.package}/${stPackagePath}";
  yifuwuqiSt = allAddresses.hosts.yifuwuqi.services.sillytavern;
  stateDir = "/var/lib/SillyTavern";
  dataDir = "${stateDir}/data";
  userDataDir = "${dataDir}/${cfg.userHandle}";
  presetsDir = "${userDataDir}/OpenAI Settings";

  entriesForService =
    service: mkHostEntries:
    lib.pipe allAddresses.hosts [
      (lib.filterAttrs (_: h: (h.services or { }) ? ${service}))
      (lib.mapAttrsToList (
        hostName: hostCfg:
        let
          host =
            if hostName == config.networking.hostName then "127.0.0.1" else hostCfg.network.vpn.ipv4.host;
          endpoint = "http://${host}:${toString hostCfg.services.${service}.port}";
        in
        mkHostEntries hostName endpoint
      ))
      lib.concatLists
    ];

  modelPresets = {
    "starry-ocean-12b-uncensored" = {
      # Gemma 4 RP baseline: Temp 0.9 + MinP 0.05 without extra penalties.
      temperature = 0.9;
      topP = 1.0;
      topK = 0;
      minP = 0.05;
      presencePenalty = 0.0;
      promptPostProcessing = "merge";
      reasoningTemplate = "Blank";
    };
    "paintedfantasy-v4.1-24b-uncensored" = {
      # v4.1's card admits residual pattern repetition. Its DPO did not remove
      # verbatim phrase reuse, so use DRY to break repeated n-grams without the
      # flat prose a high repetition penalty causes.
      temperature = 0.9;
      topP = 0.95;
      topK = 0;
      minP = 0.05;
      presencePenalty = 0.0;
      promptPostProcessing = "merge";
      reasoningTemplate = "Blank";
      dry = {
        multiplier = 0.8;
        base = 1.75;
        allowedLength = 2;
        penaltyLastN = 4096;
      };
    };
    "ornith-1.5-9b-uncensored" = {
      # Qwen3.5 post-train: use its thinking samplers and normalize unsupported
      # non-leading system roles with `semi_tools`.
      temperature = 1.0;
      topP = 0.95;
      topK = 20;
      minP = 0.0;
      presencePenalty = 0.0;
      promptPostProcessing = "semi_tools";
      reasoningTemplate = "Think XML";
    };
    "smaug-27b-uncensored" = {
      # Qwen3.8 thinking-mode samplers; Smaug's template throws on non-leading
      # system roles, so normalize them with `semi_tools`.
      temperature = 1.0;
      topP = 0.95;
      topK = 20;
      minP = 0.0;
      presencePenalty = 0.0;
      promptPostProcessing = "semi_tools";
      reasoningTemplate = "Think XML";
    };
  };

  hostedModels = entriesForService "llama-cpp" (
    hostName: endpoint:
    lib.mapAttrsToList (model: modelCfg: {
      inherit
        hostName
        endpoint
        model
        modelCfg
        ;
    }) (ai.modelsForHost hostName)
  );

  specFor =
    model:
    assert lib.assertMsg (
      modelPresets ? ${model}
    ) "yi.services.sillytavern: model '${model}' has no SillyTavern preset.";
    modelPresets.${model};
  presetNameFor = model: "Nix - ${model}";
  profileIdFor =
    hostName: model: modelCfg:
    "nix:${hostName}:${modelCfg.legacyId or model}";
  maxTokensFor = modelCfg: if modelCfg.reasoning then 16384 else 4096;

  configuredModels = map (
    entry:
    entry
    // {
      spec = specFor entry.model;
      presetName = presetNameFor entry.model;
    }
  ) hostedModels;

  # SillyTavern's `custom` Chat Completions backend omits top_k, min_p, repeat_penalty,
  # and DRY from its OpenAI body and merges custom_include_body last.
  formatCustomIncludeBody =
    spec:
    lib.concatStringsSep "\n" (
      [
        "top_k: ${builtins.toJSON spec.topK}"
        "min_p: ${builtins.toJSON spec.minP}"
        "repeat_penalty: 1"
      ]
      ++ lib.optionals (spec ? dry) [
        "dry_multiplier: ${builtins.toJSON spec.dry.multiplier}"
        "dry_base: ${builtins.toJSON spec.dry.base}"
        "dry_allowed_length: ${builtins.toJSON spec.dry.allowedLength}"
        "dry_penalty_last_n: ${builtins.toJSON spec.dry.penaltyLastN}"
      ]
    );

  mkSharedOaiConfig = modelCfg: spec: {
    max_context_unlocked = true;
    openai_max_tokens = maxTokensFor modelCfg;
    stream_openai = true;
    show_thoughts = modelCfg.reasoning;
    reasoning_effort = modelCfg.reasoningEffort or "auto";
    custom_include_body = formatCustomIncludeBody spec;
    custom_prompt_post_processing = spec.promptPostProcessing;
    media_inlining = false;
  };

  mkOaiSettings =
    model: modelCfg: spec:
    (mkSharedOaiConfig modelCfg spec)
    // {
      preset_settings_openai = presetNameFor model;
      temp_openai = spec.temperature;
      top_p_openai = spec.topP;
      top_k_openai = spec.topK;
      min_p_openai = spec.minP;
      top_a_openai = 0.0;
      freq_pen_openai = 0.0;
      pres_pen_openai = spec.presencePenalty;
      repetition_penalty_openai = 1.0;
      bind_preset_to_connection = true;
    };

  mkOaiPreset =
    modelCfg: spec:
    (mkSharedOaiConfig modelCfg spec)
    // {
      openai_max_context = modelCfg.contextLength;
      inherit (spec) temperature;
      top_p = spec.topP;
      top_k = spec.topK;
      min_p = spec.minP;
      top_a = 0.0;
      frequency_penalty = 0.0;
      presence_penalty = spec.presencePenalty;
      repetition_penalty = 1.0;
    };

  profiles = map (entry: {
    id = profileIdFor entry.hostName entry.model entry.modelCfg;
    mode = "cc";
    name = "${entry.hostName} / ${entry.model}";
    api = "custom";
    "api-url" = "${entry.endpoint}/v1";
    inherit (entry) model;
    preset = entry.presetName;
    "prompt-post-processing" = entry.spec.promptPostProcessing;
    "reasoning-template" = entry.spec.reasoningTemplate;
    # Transient Nix metadata stripped by overlayScript before writing settings.json.
    inherit (entry.modelCfg) contextLength;
    oaiSettings = mkOaiSettings entry.model entry.modelCfg entry.spec;
    reasoningSettings = reasoningTemplateData.${entry.spec.reasoningTemplate};
    exclude = [ ];
  }) configuredModels;

  llamaRoutes = map (profile: {
    endpoint = profile."api-url";
    inherit (profile) model;
  }) profiles;

  presetBaseFile = if cfg.presetBase == null then null else cfg.presetBase.file;
  presetBiasFile =
    if cfg.presetBase == null || cfg.presetBase.bias == null then null else cfg.presetBase.bias.file;
  communityPreset =
    if presetBaseFile == null then
      null
    else
      pkgs.runCommand "sillytavern-community-preset.json" { nativeBuildInputs = [ pkgs.jq ]; } ''
        jq -e --slurpfile base ${lib.escapeShellArg presetBaseFile} \
          --slurpfile bias ${
            lib.escapeShellArg (if presetBiasFile == null then "/dev/null" else presetBiasFile)
          } \
          --argjson hasBias ${lib.boolToString (presetBiasFile != null)} \
          -f ${./community-preset.jq} "${nixOverlayBaseJson}" > "$out"
      '';

  presetFiles = lib.mergeAttrsList (
    map (
      entry:
      let
        name = "sillytavern-oai-preset-${entry.model}.json";
        nixPreset = jsonFormat.generate (if communityPreset == null then name else "nix-${name}") (
          mkOaiPreset entry.modelCfg entry.spec
        );
        file =
          if communityPreset == null then
            nixPreset
          else
            pkgs.runCommand name { nativeBuildInputs = [ pkgs.jq ]; } ''
              jq -e --slurpfile community "${communityPreset}" '
                $community[0] as $base
                | $base.preset.bias_preset_selected as $selected
                | ($base.biasSettings.bias_presets[$selected] // null) as $entries
                | $base.preset + . + (if $entries == null then {} else {bias_presets: {($selected): $entries}} end)
              ' "${nixPreset}" > "$out"
            '';
      in
      lib.genAttrs (
        [ entry.presetName ]
        ++ lib.optional (entry.modelCfg ? legacyId) (presetNameFor entry.modelCfg.legacyId)
      ) (_: file)
    ) configuredModels
  );

  sdEntries = entriesForService "sd-cpp" (
    hostName: endpoint:
    lib.mapAttrsToList (
      model: imageCfg:
      {
        source = "sdcpp";
        sdcpp_url = endpoint;
        inherit model;
        inherit (imageCfg) width height steps;
        scale = builtins.fromJSON imageCfg.cfgScale;
        sampler = imageCfg.samplingMethod;
        refine_mode = true;
      }
      // lib.optionalAttrs (imageCfg ? promptPrefix) { prompt_prefix = imageCfg.promptPrefix; }
      // lib.optionalAttrs (imageCfg ? negativePrompt) { negative_prompt = imageCfg.negativePrompt; }
    ) (ai.imageModelsForHost hostName)
  );

  defaultModel = ai.defaultModels.sillytavern;
  defaultProfileId = profileIdFor defaultModel.targetHost defaultModel.name defaultModel;
  defaultProfile = lib.findFirst (p: p.id == defaultProfileId) null profiles;
  defaultSpec = specFor defaultModel.name;

  reasoningTemplateData = {
    Blank = {
      name = "Blank";
      prefix = "";
      suffix = "";
      separator = "";
    };
    "Think XML" = {
      name = "Think XML";
      prefix = "<think>";
      suffix = "</think>";
      separator = "\n";
    };
  };

  overlayScript = pkgs.writeShellApplication {
    name = "sillytavern-settings-overlay";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = builtins.readFile ./settings-overlay.sh;
  };

  # Bundled Noto Sans has no CJK, so Chinese falls back to another face.
  # These four files are the text faces in maple-mono.NF-CN-unhinted.
  mapleMono = (import ../../../theme-assets.nix { inherit pkgs; }).fonts.mapleMono;
  themeFontCss = pkgs.writeText "sillytavern-theme-font.css" (
    ''
      /* nix-theme-font:start */
    ''
    +
      lib.concatMapStrings
        (face: ''
          @font-face {
            font-family: "${mapleMono.name}";
            font-style: ${face.style};
            font-weight: ${toString face.weight};
            font-display: swap;
            src: local("${mapleMono.name} ${face.local}"), url("/theme-fonts/${face.file}") format("truetype");
          }
        '')
        [
          {
            weight = 400;
            style = "normal";
            local = "Regular";
            file = "MapleMono-NF-CN-Regular.ttf";
          }
          {
            weight = 400;
            style = "italic";
            local = "Italic";
            file = "MapleMono-NF-CN-Italic.ttf";
          }
          {
            weight = 700;
            style = "normal";
            local = "Bold";
            file = "MapleMono-NF-CN-Bold.ttf";
          }
          {
            weight = 700;
            style = "italic";
            local = "Bold Italic";
            file = "MapleMono-NF-CN-BoldItalic.ttf";
          }
        ]
    + ''
      :root {
        --mainFontFamily: "${mapleMono.name}", "Noto Sans", sans-serif;
        --monoFontFamily: "${mapleMono.name}", "Noto Sans Mono", ui-monospace, monospace;
      }
      /* nix-theme-font:end */
    ''
  );
  themeFontScript = pkgs.writeShellApplication {
    name = "sillytavern-theme-font";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
    ];
    text = builtins.readFile ./theme-font.sh;
  };

  configYaml = yamlFormat.generate "sillytavern-config.yaml" cfg.config;

  nixOverlayBaseJson = jsonFormat.generate (
    if presetBaseFile == null then
      "sillytavern-nix-overlay.json"
    else
      "sillytavern-nix-overlay-base.json"
  ) cfg.settings;
  # SillyTavern does not apply the selected preset file while loading settings.
  nixOverlayJson =
    if communityPreset == null then
      nixOverlayBaseJson
    else
      pkgs.runCommand "sillytavern-nix-overlay.json" { nativeBuildInputs = [ pkgs.jq ]; } ''
        jq -e --slurpfile community "${communityPreset}" '
          $community[0] as $base
          | .oai_settings = ((.oai_settings // {}) + $base.preset + $base.biasSettings)
        ' "${nixOverlayBaseJson}" > "$out"
      '';
in
{
  options.yi.services.sillytavern = {
    enable = lib.mkEnableOption "SillyTavern local AI companion";

    userHandle = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9_-]+";
      default = "default-user";
      description = "SillyTavern user data directory handle under dataRoot.";
    };

    config = lib.mkOption {
      inherit (yamlFormat) type;
      default = { };
      description = "Declarative SillyTavern config.yaml overrides (missing upstream defaults are populated by SillyTavern on startup).";
    };

    settings = lib.mkOption {
      inherit (jsonFormat) type;
      default = { };
      description = "Declarative Nix-owned subset overlaid into SillyTavern settings.json (do not set list-valued mutable keys such as oai_settings.prompts or prompt_order, as jq * replaces arrays wholesale).";
    };

    presetBase = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            file = lib.mkOption {
              type = lib.types.pathInStore;
              description = "Community chat-completion preset file path.";
            };
            bias = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    file = lib.mkOption {
                      type = lib.types.pathInStore;
                      description = "Optional logit-bias JSON file path.";
                    };
                  };
                }
              );
              default = null;
              description = "Optional logit-bias array for the community preset's bias_preset_selected. Without it, a selection not declared by Nix or built into SillyTavern falls back to Default (none).";
            };
          };
        }
      );
      default = null;
      description = ''
        Community chat-completion preset merged beneath the per-model Nix presets:
        the community supplies prompts and supported non-connection options;
        Nix owns transport, samplers, context, and token limits. The pinned
        community text is fetched at build time. The community defaults also
        apply to settings.json at startup when a Nix profile is active.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default =
        if cfg.presetBase == null then
          pkgs.sillytavern
        else
          pkgs.sillytavern.overrideAttrs (old: {
            postInstall = (old.postInstall or "") + ''
              root="$out/${stPackagePath}"
              extension="$root/public/scripts/extensions/third-party/nix-llama-bias"
              install -Dm0644 ${./logit-bias-manifest.json} "$extension/manifest.json"
              install -Dm0644 ${./logit-bias-client.js} "$extension/index.js"
              install -Dm0644 ${pkgs.writeText "sillytavern-llama-routes.js" "export default ${builtins.toJSON llamaRoutes};"} "$extension/routes.js"
              install -Dm0644 ${./managed-logit-bias.js} "$root/plugins/nix-llama-bias.mjs"
            '';
          });
      description = "SillyTavern package used by the service and its flake checks.";
    };

    settingsOverlay = lib.mkOption {
      type = lib.types.attrsOf lib.types.pathInStore;
      internal = true;
      readOnly = true;
      default = {
        package = overlayScript;
        file = nixOverlayJson;
        presets = jsonFormat.generate "sillytavern-presets.json" (lib.mapAttrs (_: toString) presetFiles);
      }
      // lib.optionalAttrs (presetBaseFile != null) { communityBase = presetBaseFile; }
      // lib.optionalAttrs (presetBiasFile != null) { communityBias = presetBiasFile; };
      description = "Overlay and preset artifacts shared with flake checks.";
    };

    themeFont = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      internal = true;
      readOnly = true;
      default = {
        package = themeFontScript;
        file = themeFontCss;
      };
      description = "user.css theme-font splice and the CSS block it installs.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (
          entry: maxTokensFor entry.modelCfg < entry.modelCfg.contextLength
        ) hostedModels;
        message = "yi.services.sillytavern: every model context must exceed its SillyTavern output-token cap.";
      }
      {
        assertion = defaultProfile != null;
        message = "yi.services.sillytavern: default profile '${defaultProfileId}' missing from models.nix + allAddresses.";
      }
      {
        assertion = lib.length sdEntries == 1;
        message = "yi.services.sillytavern: expected exactly 1 sd-cpp image model in models.nix + allAddresses, found ${toString (lib.length sdEntries)}.";
      }
      {
        assertion = !(cfg.config.basicAuthMode or false) || (cfg.config.listen or false);
        message = "yi.services.sillytavern: config.basicAuthMode = true requires config.listen = true (otherwise SillyTavern does not attach basicAuthMiddleware).";
      }
      {
        assertion =
          !(cfg.settings.oai_settings or { } ? prompts) && !(cfg.settings.oai_settings or { } ? prompt_order);
        message = "yi.services.sillytavern: settings.oai_settings must not define prompts or prompt_order (mutable arrays overwritten by jq *).";
      }
    ];

    yi.services.sillytavern = {
      config = lib.mapAttrsRecursive (_: lib.mkDefault) (
        {
          inherit (yifuwuqiSt) port;
          dataRoot = dataDir;
          listen = false;
          browserLaunch.enabled = false;
          whitelistMode = false;
          enableUserAccounts = false;
          basicAuthMode = false;
          hostWhitelist = {
            enabled = true;
            scan = false;
            hosts = [ yifuwuqiSt.domain ];
          };
          logging.minLogLevel = 1;
          extensions = {
            enabled = true;
            autoUpdate = false;
          };
        }
        // lib.optionalAttrs (cfg.presetBase != null) {
          enableServerPlugins = true;
          enableServerPluginsAutoUpdate = false;
        }
      );

      settings = lib.mapAttrsRecursive (_: lib.mkDefault) {
        main_api = "openai";
        seedPowerUser = {
          auto_fix_generated_markdown = true;
          reasoning = reasoningTemplateData.${defaultSpec.reasoningTemplate} // {
            auto_parse = true;
          };
        };
        oai_settings = (mkOaiSettings defaultModel.name defaultModel defaultSpec) // {
          chat_completion_source = "custom";
          custom_url = if defaultProfile != null then defaultProfile."api-url" else "";
          custom_model = defaultModel.name;
          openai_max_context = if defaultProfile != null then defaultProfile.contextLength else 4095;
        };
        extension_settings =
          lib.optionalAttrs (sdEntries != [ ]) {
            sd = lib.head sdEntries;
          }
          // {
            connectionManager = {
              inherit profiles;
              selectedProfile = defaultProfileId;
            };
          };
      };
    };

    users.users.sillytavern = {
      isSystemUser = true;
      group = "sillytavern";
    };
    users.groups.sillytavern = { };

    systemd.services.sillytavern = {
      description = "Silly Tavern";
      after = [
        "network.target"
        "llama-cpp.service"
      ];
      wants = [ "llama-cpp.service" ];
      wantedBy = [ "multi-user.target" ];
      confinement.enable = true;

      restartTriggers = [
        configYaml
        nixOverlayJson
        themeFontCss
      ];

      environment = {
        HOME = stateDir;
        XDG_DATA_HOME = "/var/lib";
      }
      // lib.optionalAttrs (cfg.presetBase != null) {
        YI_SILLYTAVERN_LLAMA_ROUTES = builtins.toJSON llamaRoutes;
      };

      preStart = ''
        install -d -m 0700 ${lib.escapeShellArg dataDir}
        chmod 0700 ${
          lib.escapeShellArgs [
            stateDir
            dataDir
          ]
        }

        # Copy rather than symlink config.yaml so startup default backfills and
        # atomic writes succeed under 0600 ownership.
        rm -f ${lib.escapeShellArg "${stateDir}/config.yaml"}
        install -m 0600 "${configYaml}" ${lib.escapeShellArg "${stateDir}/config.yaml"}

        presets_dir=${lib.escapeShellArg presetsDir}
        install -d -m 0700 "$presets_dir"
        rm -f -- "$presets_dir"/Nix\ -\ *.json
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            name: file:
            "install -m 0600 ${lib.escapeShellArg "${file}"} ${lib.escapeShellArg "${presetsDir}/${name}.json"}"
          ) presetFiles
        )}

        ${lib.escapeShellArg (lib.getExe overlayScript)} \
          ${lib.escapeShellArg "${userDataDir}/settings.json"} \
          ${lib.escapeShellArg "${stRoot}/default/content/settings.json"} \
          "${nixOverlayJson}"

        ${lib.escapeShellArg (lib.getExe themeFontScript)} \
          ${lib.escapeShellArg "${dataDir}/_css/user.css"} \
          ${themeFontCss}

        chmod -R go= ${lib.escapeShellArg dataDir}
      '';

      serviceConfig = {
        # Client-facing hosted service (sillytavern.aset.love) behind the local
        # ingress: loopback-only (listen = false in config.yaml) and
        # whitelistMode = false so LAN clients forwarded through nginx pass.
        ExecStart = lib.getExe cfg.package;
        User = "sillytavern";
        Group = "sillytavern";
        StateDirectory = "SillyTavern";
        StateDirectoryMode = "0700";
        UMask = "0077";
        WorkingDirectory = stateDir;

        Restart = "always";
        Type = "simple";
      }
      # Node.js JIT needs writable executable mappings, and its fs layer
      # chowns (@chown sits outside @system-service; same exception as the
      # Arr apps in servarrHardening).
      // removeAttrs systemdHardening [
        "MemoryDenyWriteExecute"
        "ProcSubset"
      ]
      // {
        SystemCallFilter = lib.splitString " " "@system-service ~@privileged @chown";
        # Node resolves users and may dial external APIs by name: the passwd
        # set, an optional resolver/localtime, and the CA bundle (bound to the
        # path Node and clients expect) keep that working inside the chroot.
        BindReadOnlyPaths = [
          "/etc/passwd"
          "/etc/group"
          "/etc/nsswitch.conf"
          "-/etc/resolv.conf"
          "-/etc/localtime"
          "${config.security.pki.caBundle}:/etc/ssl/certs/ca-certificates.crt"
        ];
      };
    };

    # local() skips the download when the face is installed.
    services.nginx.virtualHosts.${yifuwuqiSt.domain}.locations."/theme-fonts/".alias =
      "${mapleMono.package}/share/fonts/truetype/";
  };
}
