# DeepSeek Harness web UI, published like Opencode: loopback on yifuwuqi,
# yirukou terminates TLS, Authelia is the gate, the local ingress preserves Host.
#
# 0.2.3-alpha.4 hardcodes a per-process browser token even behind a proxy, so the
# package patch below verifies a shared 256-bit `X-DSH-Ingress-Token` header
# injected only by the mTLS-verified local ingress (`dsh-ingress-credential`),
# keeping co-hosted loopback processes out while preserving Host/Origin checks.
{
  config,
  lib,
  pkgs,
  allAddresses,
  systemdHardening,
  ...
}:
let
  host = allAddresses.hosts.${config.networking.hostName};
  home = config.users.users.yi.home;
  domain = host.services.dsh.domain;
  ingressCredential = "dsh-ingress-credential";
  dsh = pkgs.deepseek-harness.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./disable-browser-auth.patch ];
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
      restartUnits = [ "dsh.service" ];
    };
    # The generator's location block and this include concatenate; mkBefore
    # pins the include ahead of it regardless of module import order.
    services.nginx.virtualHosts.${domain}.locations."/".extraConfig = lib.mkBefore ''
      include /run/${ingressCredential}/*.conf;
    '';

    systemd.services = {
      ${ingressCredential} = {
        description = "Ingress token the local ingress presents to dsh";
        wantedBy = [
          "nginx.service"
          "dsh.service"
        ];
        before = [
          "nginx.service"
          "dsh.service"
        ];
        script = ''
          if [ ! -s "$RUNTIME_DIRECTORY/token" ] || [ ! -s "$RUNTIME_DIRECTORY/ingress-token.conf" ]; then
            token=$(${lib.getExe' pkgs.coreutils "head"} -c 32 /dev/urandom | ${lib.getExe' pkgs.coreutils "base64"} --wrap=0)
            printf '%s\n' "$token" >"$RUNTIME_DIRECTORY/token"
            printf 'proxy_set_header X-DSH-Ingress-Token "%s";\n' "$token" >"$RUNTIME_DIRECTORY/ingress-token.conf"
            ${lib.getExe' pkgs.coreutils "chmod"} 0400 "$RUNTIME_DIRECTORY/token"
            ${lib.getExe' pkgs.coreutils "chmod"} 0440 "$RUNTIME_DIRECTORY/ingress-token.conf"
          fi
        '';
        serviceConfig = systemdHardening // {
          Type = "oneshot";
          RemainAfterExit = true;
          Group = config.services.nginx.group;
          RuntimeDirectory = ingressCredential;
          RuntimeDirectoryMode = "0750";
          RuntimeDirectoryPreserve = true;
          UMask = "0077";
        };
      };

      dsh = {
        description = "DeepSeek Harness web UI";
        wantedBy = [ "multi-user.target" ];
        requires = [ "${ingressCredential}.service" ];
        wants = [
          "network-online.target"
          "sops-install-secrets.service"
        ];
        after = [
          "${ingressCredential}.service"
          "network-online.target"
          "sops-install-secrets.service"
        ]
        ++ lib.optional config.services.searx.enable "searx.service";

        # dsh-bash-sandbox execs `bash -c` inside bwrap, and the agent runs
        # developer commands as yi; systemd's defaultPath only has coreutils,
        # findutils, grep, sed and systemd (no bash, node, nix, ...). Expose
        # yi's profile and the system profile (no /run/wrappers; NNP blocks
        # setuid anyway) while pinning bash in the unit closure.
        path = [
          config.home-manager.users.yi.home.profileDirectory
          "/run/current-system/sw"
          pkgs.bash
        ];

        # HM relinks the home patch without changing this unit, and firecrawl-mcp
        # exposes SearXNG's `/config` categories in `tools/list` at startup;
        # restart whenever either changes (After=searx.service stops old searx
        # first, and firecrawl-mcp retries transient connect errors during init).
        restartTriggers = [
          config.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source
        ]
        ++ lib.optionals config.services.searx.enable [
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
        # @chown as the Node units do would still leave bwrap dying. RemoveIPC
        # stays off because User=yi. ProcSubset=pid hides non-pid /proc.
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
            "MemoryDenyWriteExecute"
            "ProtectHome"
            "PrivateDevices"
            "ProcSubset"
            "RemoveIPC"
            "RestrictNamespaces"
            "SystemCallFilter"
            "ProtectKernelTunables"
            "ProtectKernelLogs"
          ]
          // {
            ProtectSystem = "full";
            ProtectHostname = "private";
            # Post-AI key boundary: bwrap children inherit this mount
            # namespace, so /home/yi/.ssh stays unreachable inside the sandbox.
            InaccessiblePaths = [ "${home}/.ssh" ];
            UnsetEnvironment = [ "SSH_AUTH_SOCK" ];
            WorkingDirectory = home;
            LoadCredential = "ingress-token:/run/${ingressCredential}/token";
            EnvironmentFile = config.sops.templates."dsh.env".path;
            # PrivateTmp gives the unit an empty /tmp; dsh-sandbox rejects
            # additionalWritableRoots entries that do not physically exist.
            ExecStartPre = "${lib.getExe' pkgs.coreutils "mkdir"} -p /tmp/ai";
            ExecStart = lib.concatStringsSep " " [
              (lib.getExe dsh)
              "web"
              "--no-open"
              "--host"
              "127.0.0.1"
              "--port"
              (toString host.services.dsh.port)
              "--public-url"
              "https://${domain}/"
              "--trusted-host"
              domain
            ];
            Restart = "on-failure";
            RestartSec = 5;
            User = "yi";
            Group = "yi";
          };

        environment = {
          HOME = home;
          LLAMA_CPP_API_KEY = "local";
          DSH_TELEMETRY_DISABLED = "1";
          DSH_INGRESS_TOKEN_CREDENTIAL = "ingress-token";
        };
      };
    };
  };
}
