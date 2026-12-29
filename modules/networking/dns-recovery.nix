# Lockout / outage guard for host lookups. systemd-resolved owns
# /etc/resolv.conf, so fallbacks go in as a runtime drop-in instead of
# resolv.conf edits. Probes target the primary resolver directly (never through
# resolved itself) so recovery is monotone and cannot flap against the fallback.
{
  config,
  lib,
  pkgs,
  systemdHardening,
  ...
}:

let
  cfg = config.yi.networking.dnsRecovery;
  dropinDir = "/run/systemd/resolved.conf.d";
  # The empty DNS= drops resolved.conf's primary list before the fallbacks.
  fallbackDropin = pkgs.writeText "dns-recovery-fallback.conf" ''
    [Resolve]
    DNS=
    DNS=${lib.concatStringsSep " " cfg.fallbackServers}
    DNSOverTLS=yes
  '';
in
{
  options.yi.networking.dnsRecovery = {
    enable = lib.mkEnableOption "periodic primary DNS health check and systemd-resolved fallback drop-in";

    after = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Units dns-recovery.service orders after alongside systemd-resolved.service.";
    };

    fallbackServers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Fallback DNS server specifications written to 99-dns-recovery.conf during outages.";
    };

    probeScript = lib.mkOption {
      type = lib.types.lines;
      description = "Bash condition using the `rcode STATUS DIG_ARGS...` helper; exit 0 indicates primary DNS is healthy.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd = {
      # ReadWritePaths= fails the unit at NAMESPACE when the path is missing.
      tmpfiles.rules = [ "d ${dropinDir} 0755 root root -" ];

      services.dns-recovery = {
        description = "Toggle systemd-resolved public DNS fallbacks when primary resolvers fail";
        wants = lib.optional (lib.elem "network-online.target" cfg.after) "network-online.target";
        after = cfg.after ++ [ "systemd-resolved.service" ];
        enableStrictShellChecks = true;
        path = [
          pkgs.diffutils
          pkgs.dnsutils
        ];
        serviceConfig = systemdHardening // {
          Type = "oneshot";
          ReadWritePaths = [ dropinDir ];
        };
        script = ''
          rcode() {
            local want=$1
            shift
            [[ $(dig +time=2 +tries=1 "$@") == *"status: $want,"* ]]
          }
          dropin=${dropinDir}/99-dns-recovery.conf
          if (
            ${cfg.probeScript}
          ); then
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
        description = "Periodic primary DNS health check and systemd-resolved fallback toggle";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2min";
          OnUnitActiveSec = "1min";
        };
      };
    };
  };
}
