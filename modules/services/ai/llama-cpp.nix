# On-demand llama.cpp router server driven by the AI model registry.
#
# Runs a single `llama-server` in router mode (`--models-preset` + `--models-max 1`)
# so multiple models on one host share a single port and LRU-evict before loading
# a second model into VRAM. Idle children sleep on a host-specific timer; a service
# watching `/models/sse` then unloads them, because sleep leaves the process and
# its swap resident.
{
  config,
  lib,
  pkgs,
  addresses,
  systemdHardening,
  ...
}:
let
  cfg = config.services.llama-cpp-node;
  ai = import ./models.nix { inherit lib; };
  localModels = ai.modelsForHost config.networking.hostName;

  # b13685 override lives in the llama.cpp package; `backend` keeps the unused
  # GPU backend disabled so hosts with global `rocmSupport = true` (yitaishi)
  # share the cached Vulkan-only derivation instead of compiling HIP too.
  package = pkgs.callPackage ../../../packages/llama-cpp {
    inherit (cfg) backend;
    sources = pkgs.callPackage ../../../nix/sources.nix { };
  };

  modelPresets =
    trial: name: m:
    let
      repo = quant: "${m.llamaCpp.hfRepo}:${quant}";
      preset = {
        hf-repo = repo m.llamaCpp.quant;
        ctx-size = m.contextLength;
        # Both context and GPU layer count are fixed; auto-fit cannot adjust them.
        fit = "off";
        temp = m.sampler.temperature;
        top-p = m.sampler.topP;
        top-k = m.sampler.topK;
        min-p = m.sampler.minP;
        reasoning = if m.reasoning then "on" else "off";
      }
      // lib.optionalAttrs (m ? reasoningBudget) { reasoning-budget = m.reasoningBudget; }
      // lib.optionalAttrs (m ? reasoningEffort) { reasoning-effort = m.reasoningEffort; }
      // m.llamaCpp.extraArgs or { };
    in
    {
      # A saved connection must never resolve to an experimental preset.
      ${name} = preset;
    }
    // lib.optionalAttrs trial (
      lib.genAttrs' (m.llamaCpp.trialQuants or [ ]) (
        quant: lib.nameValuePair "${name}-${quant}" (preset // { hf-repo = repo quant; })
      )
      // lib.mapAttrs' (
        suffix: alt:
        lib.nameValuePair "${name}-${suffix}" (
          # An alternative is another model: drop the base model's repo-specific extraArgs.
          removeAttrs preset (lib.attrNames (m.llamaCpp.extraArgs or { }))
          // {
            hf-repo = "${alt.hfRepo}:${alt.quant}";
          }
          // alt.args or { }
        )
      ) (m.llamaCpp.trialAlts or { })
      // lib.genAttrs' (m.llamaCpp.trialMtpDepths or [ ]) (
        depth: lib.nameValuePair "${name}-mtp${toString depth}" (preset // { spec-draft-n-max = depth; })
      )
      // lib.optionalAttrs (m.llamaCpp ? trialMtpDepths) {
        "${name}-no-mtp" = removeAttrs preset [
          "spec-type"
          "spec-draft-n-max"
        ];
      }
    );

  presetsFor =
    trial:
    pkgs.writeText "llama-cpp-presets.ini" (
      lib.generators.toINIWithGlobalSection { } {
        globalSection = {
          version = 1;
        };
        sections = {
          "*" = {
            device = if cfg.backend == "vulkan" then "Vulkan0" else "ROCm0";
            n-gpu-layers = 99;
            split-mode = "none";
            flash-attn = "on";
            cache-type-k = "q8_0";
            cache-type-v = "q8_0";
            parallel = 1;
            jinja = true;
            no-mmproj = true;
            dedup-cache-models = true;
            sleep-idle-seconds = cfg.sleepIdleSeconds;
            cache-ram = cfg.cacheRamMiB;
          };
        }
        // lib.concatMapAttrs (modelPresets trial) localModels;
      }
    );
  presetsFile = presetsFor cfg.enableTrialPresets;

  reposFor =
    trial:
    lib.unique (
      lib.concatLists (
        lib.mapAttrsToList (
          _: m:
          [ m.llamaCpp.hfRepo ]
          ++ lib.optionals trial (lib.mapAttrsToList (_: alt: alt.hfRepo) (m.llamaCpp.trialAlts or { }))
        ) localModels
      )
    );

  # Prune unused Hugging Face model caches for this host's active presets.
  # Dry run by default; `--delete` removes unused entries and restarts the router.
  cachePruneFor =
    trial:
    let
      reposFile = pkgs.writeText "llama-cache-prune-repos" (
        lib.concatStringsSep "\n" (reposFor trial) + "\n"
      );
    in
    pkgs.writeShellApplication {
      name = "llama-cache-prune";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.systemd
      ];
      text = ''
        export LLAMA_CACHE_REPOS_FILE=${reposFile}
        ${builtins.readFile ../../../nix/scripts/llama-cache-prune.sh}
      '';
    };
  cachePrune = cachePruneFor cfg.enableTrialPresets;

  tailscaleDeps = lib.optional (
    config.services.tailscale.enable
    && lib.any (addr: addr != "127.0.0.1" && addr != "::1") cfg.listenAddresses
  ) "tailscaled.service";
in
{
  options.services.llama-cpp-node = {
    enable = lib.mkEnableOption "llama.cpp router server from the models.nix registry";

    backend = lib.mkOption {
      type = lib.types.enum [
        "vulkan"
        "rocm"
      ];
      default = "vulkan";
      description = "GPU backend llama.cpp is built with.";
    };

    listenAddresses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "127.0.0.1" ];
      description = "IP addresses llama-server listens on.";
    };

    allowedClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Inbound tailnet client IPs admitted to `llama-cpp.port` via host
        nftables `extraInputRules`. Keeps outbound HuggingFace fetches open
        (unlike systemd `IPAddressDeny = "any"`, which filters egress too).
      '';
    };

    sleepIdleSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = "Seconds of inactivity before the child sleeps and the watcher unloads it.";
    };

    cacheRamMiB = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 512;
      description = "Host memory limit in MiB for saved prompt states, not weights or active KV. Zero disables this cache.";
    };

    enableTrialPresets = lib.mkEnableOption "additional on-demand A/B presets without changing client routes";
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = localModels != { };
        message = "services.llama-cpp-node: no models in modules/services/ai/models.nix target ${config.networking.hostName}.";
      }
    ];

    # Registers the RADV ICD under /run/opengl-driver so llama-server finds
    # the Vulkan driver without VK_DRIVER_FILES hacks.
    hardware.graphics.enable = true;
    environment.systemPackages = [ cachePrune ];
    system.build = {
      llamaCpp = package;
      # Functions so checks render both trial settings from one host evaluation.
      llamaCppPresetsFor = presetsFor;
      llamaCppCachePruneFor = cachePruneFor;
    };

    networking.firewall.extraInputRules = lib.mkIf (cfg.allowedClients != [ ]) ''
      iifname "${addresses.network.vpn.interface}" ip saddr { ${lib.concatStringsSep ", " cfg.allowedClients} } tcp dport ${toString addresses.services.llama-cpp.port} accept comment "allow llama-cpp clients over tailscale"
    '';

    systemd.services = {
      llama-cpp = {
        description = "llama.cpp router server (${lib.concatStringsSep ", " (lib.attrNames localModels)})";
        after = [ "network-online.target" ] ++ tailscaleDeps;
        wants = [ "network-online.target" ] ++ tailscaleDeps;
        wantedBy = [ "multi-user.target" ];

        # HF cache; also HOME so Mesa/RADV gets a writable shader cache (a
        # DynamicUser's HOME is /, read-only).
        environment = {
          LLAMA_CACHE = "/var/cache/llama-cpp";
          HOME = "/var/cache/llama-cpp";
        };

        postStart = ''
          until ${lib.getExe pkgs.curl} -fso /dev/null http://127.0.0.1:${toString addresses.services.llama-cpp.port}/health; do
            sleep 0.1
          done
        '';

        serviceConfig =
          removeAttrs systemdHardening [
            "PrivateDevices"
            "ProcSubset"
          ]
          // {
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe' package "llama-server")
              "--models-preset ${presetsFile}"
              "--models-max 1"
              "--host ${lib.concatStringsSep "," cfg.listenAddresses}"
              "--port ${toString addresses.services.llama-cpp.port}"
              "--no-ui"
            ];
            CacheDirectory = "llama-cpp";
            DeviceAllow = [ "char-drm rwm" ];
            DynamicUser = true;
            User = "llama-cpp";
            SupplementaryGroups = [
              "video"
              "render"
            ];
            Restart = "on-failure";
            RestartSec = 5;
          };
      };

      # Router has no idle unload: sleep-idle-seconds only drops weights inside the
      # child, which stays up (~744 MiB swap observed). Streaming /models/sse
      # unloads the child as soon as it enters sleeping state.
      llama-cpp-idle-unload = {
        description = "Unload llama.cpp models when they enter the idle sleeping state";
        bindsTo = [ "llama-cpp.service" ];
        after = [ "llama-cpp.service" ];
        wantedBy = [ "multi-user.target" ];
        enableStrictShellChecks = true;
        path = [
          pkgs.curl
          pkgs.jq
        ];
        serviceConfig = systemdHardening // {
          DynamicUser = true;
          IPAddressDeny = "any";
          IPAddressAllow = "localhost";
          Restart = "always";
          RestartSec = 2;
        };
        script = ''
          url=http://127.0.0.1:${toString addresses.services.llama-cpp.port}/models
          unload_sleeping() {
            models=$(curl -fsS --max-time 5 "$url")
            jq -c '.data[] | select(.status.value == "sleeping") | {model: .id}' <<< "$models" |
              while IFS= read -r body; do
                curl -fsS --max-time 60 -X POST "$url/unload" -H 'Content-Type: application/json' -d "$body"
              done
          }
          unload_sleeping
          curl -fsSN "$url/sse" |
            while IFS= read -r line; do
              if [[ $line == *'"sleeping"'* ]]; then
                unload_sleeping
              fi
            done
        '';
      };
    };
  };
}
