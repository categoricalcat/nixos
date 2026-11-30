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

      path = [
        pkgs.fd
        pkgs.ripgrep
        pkgs.git
      ];

      # HM relinks the home patch without changing this unit.
      restartTriggers = [
        config.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source
      ];

      # Same relaxation as opencode: the agent edits its home tree, JITs, and
      # sandboxes commands with bubblewrap.
      serviceConfig =
        removeAttrs systemdHardening [
          "MemoryDenyWriteExecute"
          "ProtectHome"
          "PrivateDevices"
          "RestrictNamespaces"
        ]
        // {
          ProtectSystem = "full";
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
