{
  addresses,
  lib,
  ...
}:

{
  imports = [
    ../../modules/services/ssh
    ../../modules/services/tailscale.nix
    ../../modules/services/cockpit.nix
    ../../modules/services/adguardhome.nix
    ../../modules/services/unbound.nix
    ../../modules/services/valkey.nix
    ../../modules/services/nginx
    ../../modules/services/monitoring/exporters.nix
    ../../modules/services/monitoring/promtail.nix
    ../../modules/services/monitoring/security-monitor
    ../../modules/services/monitoring/disk-usage.nix
    ./goaccess.nix
  ];

  yi = {
    ingress.role = "edge";
    cockpit.role = "bridge";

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
