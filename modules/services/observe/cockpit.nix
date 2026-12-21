{
  config,
  pkgs,
  lib,
  addresses,
  ...
}:

{
  options.yi.cockpit = {
    enable = lib.mkEnableOption "Cockpit server or SSH bridge";
    role = lib.mkOption {
      type = lib.types.enum [
        "server"
        "bridge"
      ];
      default = "server";
      description = ''
        server: run cockpit-ws and plugins behind local ingress (with LoginTo for remote bridge hosts).
        bridge: headless cockpit-bridge over SSH only (no cockpit.socket or listening port).
      '';
    };
  };

  config = lib.mkIf config.yi.cockpit.enable (
    lib.mkMerge [
      {
        # NixOS ships kexec for fast reboot (boot.kexec), which makes Cockpit
        # show its Fedora kdump page and the "install kexec-tools" alert.
        # That page wants kdump.service, which NixOS does not provide.
        # Placed under /etc/xdg/cockpit because /etc/pam/environment sets
        # XDG_CONFIG_DIRS=/etc/xdg:... (without /etc) for cockpit-bridge sessions.
        environment.etc."xdg/cockpit/kdump.override.json".text = builtins.toJSON {
          conditions = [
            { "path-exists" = "/var/empty/cockpit-kdump-enabled"; }
          ];
        };
      }

      (lib.mkIf (config.yi.cockpit.role == "server") (
        let
          cockpit = addresses.services.cockpit;
          port = toString cockpit.port;
        in
        {
          services.cockpit = {
            enable = true;
            inherit (cockpit) port;
            plugins = [
              pkgs.cockpit-podman
              pkgs.cockpit-files
              pkgs.cockpit-dockermanager
              pkgs.cockpit-machines
              pkgs.cockpit-zfs
            ];
            allowed-origins = [
              "http://localhost:${port}"
              "http://${addresses.hostName}.local:${port}"
              "https://${addresses.hostName}.local:${port}"
              "https://${cockpit.domain}"
            ];
            settings = {
              WebService = {
                AllowUnencrypted = true;
                # Lets the login page reach bridge-only peers (/=yirukou) via
                # cockpit.beiboot over system OpenSSH. Needs Cockpit >= 360
                # (CVE-2026-4631; nixpkgs warns below that) and must stay behind
                # Authelia: the page can open SSH to any host this one reaches.
                LoginTo = true;
                ProtocolHeader = "X-Forwarded-Proto";
                ForwardedForHeader = "X-Forwarded-For";
              };
            };
          };

          environment.systemPackages = [ pkgs.sysstat ];

          # cockpit-ws only; PAM session processes move into logind scopes and escape
          # these settings. Not the full systemdHardening set: logins need the setuid
          # cockpit-session helper (NoNewPrivileges/RestrictSUIDSGID stay off), and
          # the bridge manages the system by design.
          systemd.services.cockpit = {
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            serviceConfig = {
              ProtectSystem = "full";
              PrivateTmp = true;
              ProtectClock = true;
              ProtectKernelTunables = true;
              ProtectKernelModules = true;
              ProtectKernelLogs = true;
              ProtectControlGroups = true;
              RestrictRealtime = true;
              LockPersonality = true;
              SystemCallArchitectures = "native";
            };
          };

          # Loopback-only behind the local ingress. The leading empty entry matches
          # the nixpkgs module's socket workaround.
          systemd.sockets.cockpit.listenStreams = lib.mkForce [
            ""
            "127.0.0.1:${port}"
          ];
        }
      ))

      (lib.mkIf (config.yi.cockpit.role == "bridge") {
        # cockpit.beiboot launches `python3 -ic '# cockpit-bridge'` over SSH and
        # execs `cockpit-bridge`, whose wrapper prepends `/etc/cockpit/share` to
        # XDG_DATA_DIRS. No web service, socket, or firewall port is opened.
        environment = {
          systemPackages = [
            pkgs.python3
            pkgs.cockpit
          ];
          etc."cockpit/share".source = "${pkgs.cockpit}/share";
        };
      })
    ]
  );
}
