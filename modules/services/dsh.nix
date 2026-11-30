# DeepSeek Harness web UI, published like Opencode: loopback on yifuwuqi,
# yirukou terminates TLS, Authelia is the gate, the local ingress preserves Host.
#
# 0.2.2-rc.3 hardcodes a per-process browser token even behind a proxy, so the
# package patch below bypasses that check; the Host/Origin fence remains.
# --public-url still names the advertised origin and --trusted-host admits
# dsh.aset.love through the fence.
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
  dsh = pkgs.deepseek-harness.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./dsh-disable-browser-auth.patch ];
  });
in
{
  options.services.dsh.enable = lib.mkEnableOption "DeepSeek Harness web UI";

  config = lib.mkIf config.services.dsh.enable {
    systemd.services.dsh = {
      description = "DeepSeek Harness web UI";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];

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

      # HM relinks the home patch without changing this unit.
      restartTriggers = [
        config.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source
      ];

      # Same relaxation as opencode: the agent edits its home tree, JITs, and
      # runs arbitrary user commands. SystemCallFilter cannot stay either:
      # seccomp here kills with SIGSYS (no SystemCallErrorNumber), never
      # EPERM. dsh-sandbox-local wraps every bash tool call in bwrap, which
      # needs @mount, pivot_root and capset (outside @system-service), and
      # the workspace-changes plugin copies .git/index with fs.copyFile after
      # every turn, where libuv's copyfile calls fchown (@chown ⊂ @privileged).
      # Appending @chown as the Node units do would still leave bwrap dying.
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
          "RestrictNamespaces"
          "SystemCallFilter"
          "ProtectKernelTunables"
          "ProtectKernelLogs"
        ]
        // {
          ProtectSystem = "full";
          ProtectHostname = "private";
          WorkingDirectory = home;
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
      };
    };
  };
}
