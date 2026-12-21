# Lockout guard for the router's own lookups. systemd-resolved owns
# /etc/resolv.conf here (DNSStubListener=no), so fallbacks go in as a runtime
# drop-in instead of resolv.conf edits.
{
  addresses,
  allAddresses,
  config,
  lib,
  pkgs,
  systemdHardening,
  ...
}:

let
  dropinDir = "/run/systemd/resolved.conf.d";
  # The empty DNS= drops resolved.conf's local stub list before the fallbacks.
  fallbackDropin = pkgs.writeText "dns-recovery-fallback.conf" ''
    [Resolve]
    DNS=
    DNS=${lib.concatStringsSep " " addresses.dns.fallbackServers}
  '';
in
{
  systemd = {
    # ReadWritePaths= fails the unit at NAMESPACE when the path is missing.
    tmpfiles.rules = [ "d ${dropinDir} 0755 root root -" ];

    services.dns-recovery = {
      description = "Toggle systemd-resolved public DNS fallbacks when local resolvers fail";
      after = [
        "adguardhome.service"
        "unbound.service"
        "systemd-resolved.service"
      ];
      enableStrictShellChecks = true;
      path = [
        pkgs.diffutils
        pkgs.dnsutils
      ];
      serviceConfig = systemdHardening // {
        Type = "oneshot";
        ReadWritePaths = [ dropinDir ];
      };
      # AdGuard answers the base domain from its rewrite table, which proves only
      # that AdGuard is up, so Unbound is asked directly as well. Neither probe
      # needs the WAN: serve-expired answers the root SOA from cache for at least
      # a day.
      script = ''
        noerror() { [[ $(dig +time=2 +tries=1 "$@") == *"status: NOERROR"* ]]; }
        dropin=${dropinDir}/99-dns-recovery.conf
        if noerror @127.0.0.1 ${allAddresses.baseDomain} SOA &&
          noerror -p ${toString config.services.unbound.settings.server.port} @127.0.0.1 . SOA; then
          [[ -e $dropin ]] || exit 0
          rm "$dropin"
        else
          cmp -s ${fallbackDropin} "$dropin" && exit 0
          install -m 0644 ${fallbackDropin} "$dropin.tmp"
          mv "$dropin.tmp" "$dropin"
        fi
        systemctl reload systemd-resolved.service
      '';
    };

    timers.dns-recovery = {
      description = "Periodic local DNS health check and systemd-resolved fallback toggle";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "1min";
      };
    };
  };
}
