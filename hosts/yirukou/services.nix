{
  addresses,
  lib,
  ...
}:

{
  imports = [
    ../../modules/services/identity/ssh
    ../../modules/services/overlay/tailscale.nix
    ../../modules/services/observe/cockpit.nix
    ../../modules/services/dns/adguardhome.nix
    ../../modules/services/dns/unbound.nix
    ../../modules/services/valkey.nix
    ../../modules/services/ingress/nginx
    ../../modules/services/observe/monitoring/exporters.nix
    ../../modules/services/observe/monitoring/promtail.nix
    ../../modules/services/observe/monitoring/security-monitor
    ../../modules/services/observe/monitoring/disk-usage.nix
    ./goaccess.nix
  ];

  yi = {
    ingress.role = "edge";
    cockpit = {
      enable = true;
      role = "bridge";
    };
    services.prometheusExporters.enable = true;
    services.valkey.enable = true;

    tailscale = {
      routingMode = "both";
      advertiseRoutes = [ "10.42.0.0/24" ];
      # Router owns the local AdGuard/Unbound DNS stack; MagicDNS would inject a
      # competing resolver on tailscale0.
      acceptDns = false;
      ssh = true;
      udpGroInterfaces = [
        addresses.network.wan.primary.interface
        addresses.network.wan.fallback.interface
        addresses.network.lan.interface
      ]
      ++ addresses.network.lan.ports;
    };
  };

  # Store TOTP secrets inside a persisted directory (tmpfs root; pam_google_authenticator
  # atomically renames on each login, so a single-file bind mount hits EBUSY).
  # unixAuth must be forced true because global PasswordAuthentication=false
  # makes nixpkgs sshd.nix set unixAuth=false, which silently omits
  # pam_google_authenticator.so from /etc/pam.d/sshd even for the LAN Match block.
  security.pam.services.sshd = {
    unixAuth = lib.mkForce true;
    googleAuthenticator.enable = true;
    rules.auth.google_authenticator.settings.secret = "\${HOME}/.config/google-authenticator/secret";
  };

  services = {
    chrony.enable = true;
    openssh.enable = true;
    tailscale.enable = true;
    adguardhome.enable = true;
    unbound.enable = true;
    nginx.enable = true;
    vector.enable = true;

    # tmpfs root: sweep the persistent disk, not RAM (impermanence plan, Decision 7).
    security-monitor = {
      enable = true;
      unownedSweepRoot = "/persist";
    };

    disk-usage = {
      enable = true;
      paths = {
        "/var/log" = "data";
        "/var/lib/systemd/coredump" = "data";
        "/nix" = "system";
        "/var/lib/private" = "system";
        "/var/cache/vulnix" = "system";
      };
    };
  };
}
