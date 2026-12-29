{
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.security-monitor;
  monitoringLib = import ../lib.nix;
  nodeTextfileDir = allAddresses.monitoring.nodeTextfileDir;
  cacheDirs = {
    vulnix = "/var/cache/vulnix";
    trivy = "/var/cache/trivy";
  };

  oneshotServiceConfig = {
    Type = "oneshot";
    PrivateTmp = true;
    ProtectSystem = "strict";
    ProtectHome = true;
  };

  parseIdentity = (import ../../../../virtualisation/container-identity.nix { inherit lib; }).parse;

  # Declared container identities for the fast audit: the numeric uid/gid each
  # container is declared to run as (user split on ":", else PUID/PGID from
  # environment when user is unset), plus the recorded reason for any host-root
  # processes. Numeric IDs only, no secrets.
  containerIdentities = pkgs.writeText "container-identities.json" (
    builtins.toJSON (
      lib.mapAttrs (
        _: c:
        let
          id = parseIdentity c;
        in
        {
          duid = id.uid;
          dgid = id.gid;
          inherit (id) rootReason;
        }
      ) (config.virtualisation.oci-containers.containers or { })
    )
  );

  fastAuditScript = pkgs.writeShellApplication {
    name = "security-audit-fast";
    runtimeInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.findutils
      pkgs.gawk
      pkgs.jq
      config.systemd.package
    ];
    text = ''
      exec ${pkgs.bash}/bin/bash ${./scripts/system-audit.sh} "${nodeTextfileDir}" "${containerIdentities}"
    '';
  };

  # Commit per NVD archive: one stalled feed otherwise aborts the whole import and leaves the DB empty
  vulnixPatched = pkgs.vulnix.overridePythonAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/vulnix/nvd.py \
        --replace-fail "timeout=10" "timeout=120" \
        --replace-fail "self.add(arch)" "self.add(arch); transaction.commit()"
    '';
  });

  cveScanScript = pkgs.writeShellApplication {
    name = "security-audit-cve";
    runtimeInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.findutils
      pkgs.jq
      vulnixPatched
      config.nix.package
    ]
    ++ lib.optionals cfg.cveScan.scanContainers [
      pkgs.trivy
      pkgs.podman
    ];
    text = ''
      exec ${pkgs.bash}/bin/bash ${./scripts/cve-scan.sh} \
        --textfile-dir "${nodeTextfileDir}" \
        --sweep-root ${lib.escapeShellArg cfg.unownedSweepRoot} \
        ${
          lib.optionalString (
            cfg.cveScan.allowlistFile != null
          ) "--allowlist-file \"${cfg.cveScan.allowlistFile}\""
        } \
        ${lib.optionalString cfg.cveScan.scanContainers "--scan-containers"} \
        ${lib.optionalString (
          cfg.cveScan.scanContainers && cfg.cveScan.containerImages != [ ]
        ) "-- ${lib.concatStringsSep " " (map lib.escapeShellArg cfg.cveScan.containerImages)}"}
    '';
  };

  # Runtime wire-level PQ audit (plan Stage 7): probes what sshd and the TLS
  # listeners actually negotiate, complementing the pure-eval crypto-*
  # contracts. The edge probe runs on the gateway; both mtls hosts probe the
  # :24120 ingress with their own client leaf (central self-scrapes, the
  # gateway presents the same leaf it proxies with).
  inherit (allAddresses) monitoring;
  hostName = config.networking.hostName;
  onProxy = lib.optionalString (hostName == monitoring.proxyHost);
  proxyLan = allAddresses.hosts.${monitoring.proxyHost}.network.lan.ipv4.host;
  mtlsIngress =
    allAddresses.hosts.${monitoring.centralHost}.network.lan.ipv4.host
    + ":${toString allAddresses.hosts.${monitoring.centralHost}.services.ingress.port}";
  mtlsProbeArgs =
    if config.yi.mtls.enable or false then
      [
        mtlsIngress
        config.yi.mtls.caFile
        config.yi.mtls.clientCert
        config.yi.mtls.clientKey
      ]
    else
      [
        ""
        ""
        ""
        ""
      ];
  cryptoAuditScript = pkgs.writeShellApplication {
    name = "security-audit-crypto";
    runtimeInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.openssl
    ];
    # The arguments are positional, so empty ones must survive as ''.
    text = ''
      exec ${pkgs.bash}/bin/bash ${./scripts/crypto-audit.sh} ${
        lib.escapeShellArgs (
          [
            nodeTextfileDir
            "${config.services.openssh.package}/bin/sshd"
            (onProxy "${proxyLan}:443")
          ]
          ++ mtlsProbeArgs
          ++ [
            (onProxy "${proxyLan}:853")
            (onProxy "dns.${allAddresses.baseDomain}")
          ]
        )
      }
    '';
  };

in
{
  options.services.security-monitor = {
    enable = lib.mkEnableOption "Security and vulnerability monitoring textfile exporter";

    unownedSweepRoot = lib.mkOption {
      type = lib.types.externalPath;
      default = "/";
      description = "Filesystem root the unowned-file sweep starts at (the tmpfs-root hosts set it to their persistent disk).";
    };

    fastAudit = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable fast security audit (kernel drift, systemd exposure)";
      };
      interval = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "Interval for fast security audit timer";
      };
    };

    cveScan = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable deep CVE scanning via Vulnix and Trivy";
      };
      calendar = lib.mkOption {
        type = lib.types.str;
        default = config.yi.maintenance.slots.cveScan.calendar;
        description = "Systemd OnCalendar expression for deep CVE scan";
      };
      randomizedDelay = lib.mkOption {
        type = lib.types.str;
        default = config.yi.maintenance.slots.cveScan.jitter;
        description = "Randomized delay for deep CVE scan timer";
      };
      scanContainers = lib.mkOption {
        type = lib.types.bool;
        default = config.networking.hostName == allAddresses.monitoring.centralHost;
        description = "Whether to scan Podman container images with Trivy";
      };
      containerImages = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = lib.pipe (config.virtualisation.oci-containers.containers or { }) [
          (lib.filterAttrs (
            _: c:
            c.imageFile == null
            && c.imageStream == null
            && !(lib.hasPrefix "localhost/" c.image && lib.hasInfix "-nix:" c.image)
          ))
          (lib.mapAttrsToList (_: c: c.image))
          lib.unique
        ];
        description = "Container images to scan if container scanning is enabled (Nix-built *-nix images are covered by vulnix)";
      };
      allowlistFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = ./vulnix-allowlist.toml;
        description = "TOML allowlist file passed to vulnix -w (null disables it)";
      };
    };

    cryptoAudit = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the runtime wire-level PQ crypto audit (sshd -T, TLS PQ handshake probes)";
      };
      interval = lib.mkOption {
        type = lib.types.str;
        default = "30m";
        description = "Interval for the crypto audit timer";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    systemd = {
      tmpfiles.rules = [
        "d ${nodeTextfileDir} 0755 root root - -"
        "d ${cacheDirs.vulnix} 0755 root root - -"
      ]
      ++ lib.optional cfg.cveScan.scanContainers "d ${cacheDirs.trivy} 0755 root root - -";

      services = {
        security-audit-fast = lib.mkIf cfg.fastAudit.enable {
          description = "Fast Security Audit (Systemd Hardening, Kernel Drift)";
          serviceConfig = oneshotServiceConfig // {
            ExecStart = "${fastAuditScript}/bin/security-audit-fast";
            PrivateNetwork = true;
            NoNewPrivileges = true;
            ReadWritePaths = [ nodeTextfileDir ];
            TimeoutStartSec = "120s";
          };
        };

        security-audit-cve = lib.mkIf cfg.cveScan.enable (
          monitoringLib.mkWantsAfter [ "network-online.target" ]
          // {
            description = "Deep CVE Vulnerability Scan (Vulnix & Trivy)";
            environment = {
              NIX_REMOTE = "daemon";
            }
            // lib.optionalAttrs cfg.cveScan.scanContainers {
              TMPDIR = cacheDirs.trivy;
              DOCKER_HOST = "unix:///run/podman/podman.sock";
            };
            serviceConfig = oneshotServiceConfig // {
              ExecStart = "${cveScanScript}/bin/security-audit-cve";
              PrivateNetwork = false;
              # The unowned-file sweep must traverse /home and /root
              ProtectHome = "read-only";
              ReadWritePaths = [
                cacheDirs.vulnix
                nodeTextfileDir
                "/tmp"
              ]
              ++ lib.optional cfg.cveScan.scanContainers cacheDirs.trivy;
              # Refresh-heavy runs (trivy DB + NVD import) exceed 30 min wall
              # clock; a mid-extract kill also wedges the trivy cache for the
              # next run (2026-11-21 17:41 slot died at 1800s).
              TimeoutStartSec = "2h";
            };
          }
        );
        security-audit-crypto = lib.mkIf cfg.cryptoAudit.enable {
          description = "Runtime PQ Crypto Audit (sshd -T, TLS handshake probes)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          serviceConfig = oneshotServiceConfig // {
            ExecStart = "${cryptoAuditScript}/bin/security-audit-crypto";
            PrivateNetwork = false;
            NoNewPrivileges = true;
            ReadWritePaths = [ nodeTextfileDir ];
            TimeoutStartSec = "60s";
          };
        };
      };

      timers = {
        security-audit-crypto = lib.mkIf cfg.cryptoAudit.enable {
          description = "Trigger runtime PQ crypto audit";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "2m";
            OnUnitActiveSec = cfg.cryptoAudit.interval;
          };
        };

        security-audit-fast = lib.mkIf cfg.fastAudit.enable {
          description = "Trigger fast security audit";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "1m";
            OnUnitActiveSec = cfg.fastAudit.interval;
          };
        };

        security-audit-cve = lib.mkIf cfg.cveScan.enable {
          description = "Trigger deep CVE vulnerability scan";
          wantedBy = [ "timers.target" ];
          timerConfig = config.yi.maintenance.slots.cveScan.timerConfig // {
            OnCalendar = cfg.cveScan.calendar;
            RandomizedDelaySec = cfg.cveScan.randomizedDelay;
            Persistent = true;
          };
        };
      };
    };
  };
}
