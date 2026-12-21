{
  addresses,
  config,
  lib,
  pkgs,
  systemdHardening,
  ...
}:

let
  # yirukou-edge drops WAN IPv6 output, and glibc caps resolv.conf at MAXNS=3.
  fallbackNameservers = lib.take 3 (
    lib.filter (ns: !lib.hasInfix ":" ns) (
      map (
        server: lib.removeSuffix "]" (lib.removePrefix "[" (lib.removeSuffix ":53" server))
      ) addresses.dns.fallbackServers
    )
  );
in
{
  # Interface roles, VLANs, and DHCP ranges live in modules/addresses/hosts.nix.

  imports = [
    ./networking/dhcp.nix
    ./networking/wans.nix
    ./networking/bridge.nix
    ./networking/sysctl.nix
    ./networking/firewall.nix
    ./networking/untrusted.nix
    ../../modules/networking/sinkhole.nix
    ../../modules/gateway-failover
  ];

  networking = {
    nameservers = addresses.dns.systemNameservers;

    networkmanager.enable = false;
    useNetworkd = true;
    useDHCP = false;
  };

  systemd.network = {
    enable = true;
    wait-online = {
      anyInterface = false;
      timeout = 15;
    };
  };

  # Recovery path: periodically verify the local AdGuard/Unbound chain and toggle
  # an exclusive openresolv fallback record so a dead local resolver is not a
  # lockout and recovery strips plaintext fallbacks cleanly.
  systemd = {
    services.dns-recovery = {
      description = "Toggle openresolv public DNS fallbacks when local resolvers fail";
      after = [
        "adguardhome.service"
        "resolvconf.service"
      ];
      enableStrictShellChecks = true;
      path = [
        config.networking.resolvconf.package
        pkgs.dnsutils
        pkgs.gnugrep
      ];
      serviceConfig = systemdHardening // {
        Type = "oneshot";
        ReadWritePaths = [
          "/etc"
          "/run/resolvconf"
        ];
      };
      script = ''
        out=$(dig +time=2 +tries=1 @127.0.0.1 aset.love SOA 2>/dev/null || true)
        if grep -q 'status: NOERROR' <<<"$out"; then
          resolvconf -d dns-recovery -f
          exit 0
        fi
        resolvconf -x -a dns-recovery <<'EOF'
        ${lib.concatMapStringsSep "\n" (ns: "nameserver ${ns}") fallbackNameservers}
        EOF
      '';
    };

    timers.dns-recovery = {
      description = "Periodic local DNS health check and openresolv fallback toggle";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "1min";
      };
    };
  };
}
