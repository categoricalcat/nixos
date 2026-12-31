{
  config,
  lib,
  pkgs,
  addresses,
  systemdHardening,
  ...
}:
let
  instances = lib.filterAttrs (_: instance: instance.app == "dsh") addresses.agentInstances;
  dsh = pkgs.deepseek-harness.overrideAttrs (old: {
    # Local models run 64k-96k windows; upstream's 65536 default headroom leaves
    # `contextWindow - headroomTokens <= 0` on 64k Qwen3.5 9B and silently disables
    # auto-compaction across all nested web presets. Lowering the default to
    # 16384 also sets compaction's own summary maxTokens (default: headroomTokens).
    postPatch = (old.postPatch or "") + ''
      substituteInPlace packages/compaction/compaction-basic/src/config.ts \
        --replace-fail 'const headroomTokens = config.headroomTokens ?? 65_536' 'const headroomTokens = config.headroomTokens ?? 16_384'
    '';
  });
in
{
  options.services.dsh.enable = lib.mkEnableOption "DeepSeek Harness web UI";

  config = lib.mkIf config.services.dsh.enable {
    # The mounted llm-deepseek row reads DEEPSEEK_API_KEY. A stored
    # ~/.dsh/.credentials.yaml value outranks this environment entry.
    sops.secrets."tokens/deepseek" = {
      owner = config.users.users.yi.name;
      inherit (config.users.users.yi) group;
      mode = "0400";
    };
    sops.templates."dsh.env" = {
      content = ''
        DEEPSEEK_API_KEY=${config.sops.placeholder."tokens/deepseek"}
      '';
      restartUnits = [ "dsh-yi.service" ];
    };

    systemd.services = lib.mapAttrs (
      _:
      {
        user,
        domain,
        port,
        ...
      }:
      {
        description = "DeepSeek Harness web UI for ${user}";
        wantedBy = [ "multi-user.target" ];
        wants = [
          "network-online.target"
          "sops-install-secrets.service"
        ];
        after = [
          "network-online.target"
          "sops-install-secrets.service"
        ]
        ++ lib.optional config.services.searx.enable "searx.service";

        path = [ pkgs.bash ];
        restartTriggers = lib.optionals config.services.searx.enable [
          config.services.searx.package
          (builtins.toJSON config.services.searx.settings)
        ];

        # Same relaxation as opencode: the agent edits its home tree, JITs, and
        # runs arbitrary user commands. SystemCallFilter cannot stay either:
        # the baseline sets SystemCallErrorNumber=EPERM, and that still rejects
        # the calls below instead of letting them succeed. dsh-sandbox-local
        # wraps every bash tool call in bwrap, which needs @mount, pivot_root
        # and capset (outside @system-service), and the workspace-changes
        # plugin copies .git/index with fs.copyFile after every turn, where
        # libuv's copyfile calls fchown (@chown ⊂ @privileged). Appending
        # @chown as the Node units do would still leave bwrap dying. ProcSubset=pid hides non-pid /proc.
        #
        # ProtectKernelTunables and ProtectKernelLogs overmount paths inside
        # /proc (/proc/sys, /proc/acpi, ..., /proc/kmsg, /proc/kcore). Those
        # mounts are locked in bwrap's user namespace, and the kernel then
        # refuses the fresh procfs its PID namespace needs ("Can't mount proc:
        # Operation not permitted"), so the sandbox probe fails and every
        # confined bash call is rejected as SANDBOX_UNAVAILABLE. ProtectHostname=
        # true adds two more (/proc/sys/kernel/{hostname,domainname}); "private"
        # keeps the UTS namespace without them. Overmounts under /sys and
        # ProtectProc's hidepid do not trigger this. Landlock is no fallback:
        # the nixpkgs build ships no landlock-run binary.
        serviceConfig =
          removeAttrs systemdHardening [
            "ProtectHome"
            "RemoveIPC"
            "MemoryDenyWriteExecute"
            "PrivateDevices"
            "ProcSubset"
            "RestrictNamespaces"
            "SystemCallFilter"
            "ProtectKernelTunables"
            "ProtectKernelLogs"
          ]
          // {
            ProtectSystem = "full";
            ProtectHostname = "private";
            UnsetEnvironment = [ "SSH_AUTH_SOCK" ];
            EnvironmentFile = lib.optional (user == "yi") config.sops.templates."dsh.env".path;
            # PrivateTmp gives the unit an empty /tmp; dsh-sandbox rejects
            # additionalWritableRoots entries that do not physically exist.
            ExecStartPre = [ "${lib.getExe' pkgs.coreutils "mkdir"} -p /tmp/ai" ];
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe dsh)
              "web"
              "--no-open"
              "--host"
              "127.0.0.1"
              "--port"
              (toString port)
              "--public-url"
              "https://${domain}/"
              "--trusted-host"
              domain
            ];
            Restart = "on-failure";
            RestartSec = 5;
          };

        environment = {
          LLAMA_CPP_API_KEY = "local";
          DSH_TELEMETRY_DISABLED = "1";
        };
      }
    ) instances;
  };
}
