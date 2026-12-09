# Vulkan stable-diffusion.cpp HTTP server (`sd-server`) driven by modules/services/ai/models.nix.
#
# Runs `sd-server` with CPU-backed parameters so GPU replicas are prefetched,
# cached while sampling, and reclaimed afterward. This saturates `Vulkan0`
# during generation without permanently blocking llama.cpp from the GPU.
{
  config,
  lib,
  pkgs,
  addresses,
  systemdHardening,
  ...
}:
let
  cfg = config.services.sd-cpp-node;
  localModels = (import ./models.nix { inherit lib; }).imageModelsForHost config.networking.hostName;
  defaultModel = localModels.${builtins.head (lib.attrNames localModels)};
  cacheDir = "/var/cache/sd-cpp";

  # Map each model-file key to its sd-server flag; a key present in
  # defaultModel.files emits its flag, so a Flux model (t5xxl), an SDXL
  # model split into clipL/clipG, and a full checkpoint (model) share one code
  # path.
  # NOTE: the pinned sd-cpp CLI takes the clip flags with underscores
  # (`--clip_l`/`--clip_g`), not hyphens; anything else is rejected with
  # "unknown argument" at activation.
  fileFlags = {
    model = "model";
    diffusionModel = "diffusion-model";
    clipL = "clip_l";
    clipG = "clip_g";
    t5xxl = "t5xxl";
    vae = "vae";
  };
  # lib.optional (not lib.optionalAttrs): it wraps its element in a list
  # itself, so the flag is passed bare and absent keys contribute [].
  # `? ${key}` (interpolated): a bare `? key` would test for an attribute
  # literally named "key", not the value of key.
  modelFileFlags = lib.concatLists (
    map (
      key:
      lib.optional (
        defaultModel.files ? ${key}
      ) "--${fileFlags.${key}} ${cacheDir}/${defaultModel.files.${key}.file}"

    ) (lib.attrNames fileFlags)
  );

  webui = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "sdcpp-webui";
    inherit (pkgs.stable-diffusion-cpp) version;

    src = pkgs.stable-diffusion-cpp.src + "/examples/server/frontend";

    strictDeps = true;

    nativeBuildInputs = [
      pkgs.nodejs_26
      pkgs.pnpm_10
      pkgs.pnpmConfigHook
    ];

    pnpmDeps = pkgs.fetchPnpmDeps {
      inherit (finalAttrs) pname version src;
      pnpm = pkgs.pnpm_10;
      fetcherVersion = 4;
      hash = "sha256-JCoPMXjA0mA16EEyXTi4y18jcTeylAzEEuZScTOh/RA=";
    };

    buildPhase = ''
      runHook preBuild
      pnpm build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      install -Dm444 dist/index.html "$out/index.html"
      runHook postInstall
    '';

    meta = {
      description = "Web interface for stable-diffusion.cpp";
      homepage = "https://github.com/leejet/stable-diffusion.cpp/tree/master/examples/server/frontend";
      license = lib.licenses.mit;
      platforms = lib.platforms.all;
    };
  });

  tailscaleDeps = lib.optional (
    config.services.tailscale.enable && cfg.listenAddress != "127.0.0.1" && cfg.listenAddress != "::1"
  ) "tailscaled.service";

  # A wildcard bind answers on loopback too, so it is the one case where a
  # loopback probe is correct; any other bind address has no loopback listener.
  wildcardBind = lib.elem cfg.listenAddress [
    "0.0.0.0"
    "::"
  ];

  # `postStart` proves the server answers before the unit goes active, so it
  # has to dial the address the server actually bound. A tailnet-only bind has
  # no loopback listener, so probing 127.0.0.1 there would hang until the
  # TimeoutStartSec budget ran out and then fail the start.
  probeHost =
    if wildcardBind then
      "127.0.0.1"
    else if lib.hasInfix ":" cfg.listenAddress then
      "[${cfg.listenAddress}]"
    else
      cfg.listenAddress;
in
{
  options.services.sd-cpp-node = {
    enable = lib.mkEnableOption "stable-diffusion.cpp server from the models.nix registry";

    backend = lib.mkOption {
      type = lib.types.enum [
        "vulkan"
        "rocm"
      ];
      default = "vulkan";
      description = "GPU backend stable-diffusion.cpp is built with.";
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "IP address sd-server listens on.";
    };

    allowedClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Extra addresses admitted by the unit's `IPAddressDeny = "any"` filter,
        on top of loopback. Empty leaves the unit open to every address that
        can reach `listenAddress`, which is only correct when that address is
        already private to the host.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = localModels != { };
        message = "services.sd-cpp-node: no imageModels in modules/services/ai/models.nix target ${config.networking.hostName}.";
      }
    ];

    hardware.graphics.enable = true;

    systemd.services = {
      sd-cpp-fetch = {
        description = "Fetch stable-diffusion.cpp model weights (${lib.concatStringsSep ", " (lib.attrNames localModels)})";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        wantedBy = [ "multi-user.target" ];
        unitConfig.OnSuccess = [ "sd-cpp.service" ];
        enableStrictShellChecks = true;

        path = [
          pkgs.coreutils
          pkgs.curl
        ];

        script = lib.concatLines (
          lib.attrValues (
            lib.mapAttrs (
              _: f:
              let
                target = "${cacheDir}/${f.file}";
                partial = "${target}.part";
              in
              ''
                # Files may carry subpaths (e.g. text_encoders/clip_g.safetensors).
                mkdir -p ${lib.escapeShellArg (dirOf target)}
                if ! printf '%s  %s\n' ${lib.escapeShellArg f.sha256} ${lib.escapeShellArg target} | sha256sum --check --status 2>/dev/null; then
                  if [ -f ${lib.escapeShellArg target} ]; then
                    rm -f ${lib.escapeShellArg partial}
                  fi
                  curl --fail --silent --show-error --location --continue-at - \
                    --output ${lib.escapeShellArg partial} \
                    ${lib.escapeShellArg "https://huggingface.co/${f.hfRepo}/resolve/main/${f.file}"}
                  if ! printf '%s  %s\n' ${lib.escapeShellArg f.sha256} ${lib.escapeShellArg partial} | sha256sum -c -; then
                    rm -f ${lib.escapeShellArg partial}
                    exit 1
                  fi
                  mv ${lib.escapeShellArg partial} ${lib.escapeShellArg target}
                fi
              ''
            ) defaultModel.files
          )
        );

        serviceConfig = systemdHardening // {
          CacheDirectory = "sd-cpp";
          DynamicUser = true;
          User = "sd-cpp";
          Type = "simple";
          RuntimeMaxSec = "6h";
          Restart = "on-failure";
          RestartSec = 30;
        };
      };

      sd-cpp = {
        description = "stable-diffusion.cpp server (${lib.concatStringsSep ", " (lib.attrNames localModels)})";
        after = [ "network-online.target" ] ++ tailscaleDeps;
        wants = [ "network-online.target" ] ++ tailscaleDeps;
        enableStrictShellChecks = true;

        # sd-cpp-fetch is Type=simple, so ordering cannot wait for its
        # download. Skip the start while weights are missing; the fetch's
        # OnSuccess= starts this unit once they are verified.
        unitConfig.ConditionPathExists = lib.mapAttrsToList (
          _: f: "${cacheDir}/${f.file}"
        ) defaultModel.files;

        path = [
          pkgs.coreutils
          pkgs.curl
        ];

        # Writable HOME for Mesa/RADV Vulkan shader cache under DynamicUser.
        environment.HOME = cacheDir;

        # A dead server must fail the start instead of polling until the timeout.
        postStart = ''
          until curl -fso /dev/null http://${lib.escapeShellArg probeHost}:${toString addresses.services.sd-cpp.port}/v1/models; do
            kill -0 "$MAINPID"
            sleep 0.2
          done
        '';

        serviceConfig = removeAttrs systemdHardening [ "PrivateDevices" ] // {
          ExecStart = lib.concatStringsSep " " (
            [
              (lib.getExe' (
                if cfg.backend == "vulkan" then
                  pkgs.stable-diffusion-cpp.override {
                    vulkanSupport = true;
                    rocmSupport = false;
                  }
                else
                  pkgs.stable-diffusion-cpp.override {
                    rocmSupport = true;
                    vulkanSupport = false;
                  }
              ) "sd-server")
              "--listen-ip ${cfg.listenAddress}"
              "--listen-port ${toString addresses.services.sd-cpp.port}"
              "--serve-html-path ${webui}/index.html"
              "--backend ${if cfg.backend == "vulkan" then "vulkan0" else "rocm0"}"
              "--offload-to-cpu"
              "--flash-attn on"
              "--vae-tiling"
            ]
            ++ modelFileFlags
            ++ lib.optional (defaultModel ? prediction) "--prediction ${defaultModel.prediction}"
            ++ [
              "-W ${toString defaultModel.width}"
              "-H ${toString defaultModel.height}"
              "--steps ${toString defaultModel.steps}"
              "--cfg-scale ${defaultModel.cfgScale}"
              "--sampling-method ${defaultModel.samplingMethod}"
            ]
          );
          CacheDirectory = "sd-cpp";
          DeviceAllow = [ "char-drm rwm" ];
          DynamicUser = true;
          User = "sd-cpp";
          SupplementaryGroups = [
            "video"
            "render"
          ];
          TimeoutStartSec = "15min";
          IPAddressDeny = "any";
          # The filter matches sources on ingress and destinations on egress,
          # so a specific bind address has to be listed for the unit's own
          # readiness probe to reach it. Only this host holds that address, and
          # WireGuard authenticates peers, so it cannot be spoofed.
          IPAddressAllow = [
            "localhost"
          ]
          ++ cfg.allowedClients
          ++ lib.optional (!wildcardBind) cfg.listenAddress;
          Restart = "on-failure";
          RestartSec = 5;
        };
      };
    };
  };
}
