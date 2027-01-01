{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.yi.services.arr;
  inherit (cfg)
    mediaDir
    mediaGid
    containerVolumesDir
    ;
  inherit (import ../virtualisation/container-identity.nix { inherit lib; }) pin;
  inherit (cfg.services)
    gluetun
    qbittorrent
    flaresolverr
    torrentIndexer
    slskd
    bitmagnet
    ;
  gluetunNetwork = gluetun.network;

  # Patch FlareSolverr 3.5.2 for Cloudflare's Dec 2026 delayed Turnstile checkbox
  # (FlareSolverr/FlareSolverr#1835 / #1841); drop once nixpkgs ships > 3.5.2.
  flaresolverrPkg = pkgs.flaresolverr.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./flaresolverr-turnstile.patch ];
  });

  # Chromium aborts when fontconfig reports zero font families
  flaresolverrFonts = pkgs.makeFontsConf {
    fontDirectories = [ pkgs.dejavu_fonts ];
    includes = [ "${pkgs.fontconfig.out}/etc/fonts/conf.d" ];
  };

  flaresolverrImage = pkgs.dockerTools.streamLayeredImage {
    name = "localhost/flaresolverr-nix";
    contents = [
      pkgs.dockerTools.caCertificates
      pkgs.dockerTools.fakeNss
      pkgs.dockerTools.usrBinEnv
      pkgs.dockerTools.binSh
      pkgs.bashInteractive
      pkgs.coreutils
      pkgs.dumb-init
      flaresolverrPkg
    ];
    extraCommands = ''
      mkdir -p tmp var/tmp
      chmod 1777 tmp var/tmp
    '';
    config = {
      User = "65534:65534";
      Entrypoint = [
        (lib.getExe' pkgs.dumb-init "dumb-init")
        "--"
      ];
      Cmd = [ (lib.getExe' flaresolverrPkg "flaresolverr") ];
      Env = [
        "HOME=/tmp"
        "LANG=C.UTF-8"
        "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
        "FONTCONFIG_FILE=${flaresolverrFonts}"
      ];
      WorkingDir = "/tmp";
    };
  };
  flaresolverrRef = "${flaresolverrImage.imageName}:${flaresolverrImage.imageTag}";
  webPort = toString qbittorrent.port;
  qbtUser = "${toString config.users.users.qbittorrent.uid}:${toString mediaGid}";
  qbtStart = pkgs.writeShellApplication {
    name = "start-qbittorrent";
    text = ''
      umask 0002
      exec ${lib.getExe' pkgs.qbittorrent-nox "qbittorrent-nox"} --webui-port=${webPort} --confirm-legal-notice
    '';
  };
  qbtImage = pkgs.dockerTools.streamLayeredImage {
    name = "localhost/qbittorrent-nix";
    contents = [
      pkgs.dockerTools.caCertificates
      pkgs.dockerTools.fakeNss
      pkgs.dockerTools.binSh
      pkgs.coreutils
    ];
    extraCommands = ''
      mkdir -p tmp config
      chmod 1777 tmp
    '';
    config = {
      User = qbtUser;
      Entrypoint = [
        (lib.getExe' pkgs.dumb-init "dumb-init")
        "--"
        (lib.getExe qbtStart)
      ];
      # Match LinuxServer's profile layout, including qBittorrent/BT_backup.
      Env = [
        "HOME=/config"
        "XDG_CONFIG_HOME=/config"
        "XDG_DATA_HOME=/config"
        "LANG=C.UTF-8"
        "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
      ];
      WorkingDir = "/config";
    };
  };
  qbtRef = "${qbtImage.imageName}:${qbtImage.imageTag}";
  webHosts = lib.concatStringsSep ";" (
    lib.unique [
      "localhost"
      "127.0.0.1"
      qbittorrent.domain
    ]
  );
  # Qt's INI parser treats unquoted semicolons as comments.
  webHostsIni = ''"${webHosts}"'';
  gluetunUnit = "podman-gluetun.service";
  # Podman cannot replace Gluetun while a shared-network-namespace container remains.
  gluetunConsumers = [
    "bitmagnet"
    "slskd"
    "torrent-indexer-valkey"
    "torrent-indexer"
    "flaresolverr"
    "qbittorrent"
  ];
  gluetunConsumerUnits = map (name: "podman-${name}.service") gluetunConsumers;
  podmanBin = lib.getExe' config.virtualisation.podman.package "podman";
  systemctlBin = lib.getExe' pkgs.systemd "systemctl";
  crudiniBin = lib.getExe' pkgs.crudini "crudini";
  findBin = lib.getExe' pkgs.findutils "find";

  qbittorrentTrackersScript = pkgs.writeShellApplication {
    name = "qbittorrent-trackers";
    runtimeInputs = [
      pkgs.curl
      pkgs.gawk
      pkgs.jq
    ];
    text = ''
      trackers=$(curl -fsS --connect-timeout 5 --max-time 15 --retry 3 --retry-delay 5 \
        https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_all.txt \
        | awk 'NF { sub(/\r$/, ""); print }')
      [ -n "$trackers" ] || exit 0
      payload=$(jq -cn --arg t "$trackers" '{add_trackers_enabled: true, add_trackers: $t}')
      curl -fsS --connect-timeout 5 --max-time 10 --retry 10 --retry-connrefused --retry-delay 2 \
        --data-urlencode "json=$payload" \
        http://127.0.0.1:${toString qbittorrent.port}/api/v2/app/setPreferences >/dev/null
    '';
  };

  # Minimal read-only Gluetun control-server role for slskd VPN readiness
  # polling (slskd Gluetun.cs reads the public IP, then the forwarded port).
  gluetunAuthConfig = (pkgs.formats.toml { }).generate "gluetun-auth.toml" {
    roles = [
      {
        name = "slskd-readiness";
        routes = [
          "GET /v1/publicip/ip"
          "GET /v1/portforward"
        ];
        auth = "none";
      }
    ];
  };

  # Gluetun substitutes {{PORTS}}/{{VPN_INTERFACE}} (internal/portforward/
  # service/command.go) and execs argv without a shell (internal/command/
  # split.go does no expansion), so the JSON needs its own `sh -c`. Two parsers
  # must both survive: gluetun's splitter ends the outer single quotes
  # verbatim, then sh reads a double-quoted word where \" is a literal quote.
  # {{PORTS}} is sorted and comma-separated. slskd can only read the first one
  # (the control server's `port`), so qBittorrent takes the last. wget is quiet
  # because Gluetun logs any stderr output as an error.
  qbittorrentPreferences =
    {
      retry ? true,
    }:
    prefs:
    let
      # The port must land as a JSON number and the interface as a JSON string,
      # so the caller passes "$port" and its quotes are dropped here. The
      # substitution must precede the escape pass; replaceStrings is a single
      # pass, so the escaping cannot re-hit it.
      shellJson = lib.replaceStrings [ "\"$port\"" "\"" ] [ "$port" "\\\"" ] (builtins.toJSON prefs);
      wgetFlags = if retry then "--retry-connrefused" else "-T 2 -t 1";
      tail = lib.optionalString (!retry) " || true";
    in
    "/bin/sh -c 'port={{PORTS}}; port=\${port##*,}; wget -q -O- ${wgetFlags} --post-data \"json=${shellJson}\" http://127.0.0.1:${webPort}/api/v2/app/setPreferences${tail}'";
in
lib.mkIf cfg.enable {
  yi.services.arr.services.qbittorrent.imageStream = qbtImage;

  sops.secrets = {
    "services/proton/wireguard_private_key" = { };
  };

  sops.templates = {
    "gluetun.env".content = ''
      WIREGUARD_PRIVATE_KEY=${config.sops.placeholder."services/proton/wireguard_private_key"}
    '';
    "qbittorrent.conf".content = ''
      [BitTorrent]
      Session\Interface=tun0
      Session\InterfaceName=tun0

      [WebUI]
      LocalHostAuth=false
      HostHeaderValidation=true
      ServerDomains=${webHostsIni}
      AuthSubnetWhitelistEnabled=true
      AuthSubnetWhitelist=127.0.0.1/32, ${gluetunNetwork.ipv4.gateway}/32
    '';
  };

  users = {
    # Rootful podman maps PUID straight to a host UID (owner of /config and
    # downloads); the pinned number renders into the unit at evaluation time.
    users.qbittorrent = {
      isSystemUser = true;
      uid = pin qbittorrent.uid;
      group = "media";
    };
    groups.flaresolverr.gid = pin flaresolverr.gid;
    users.flaresolverr = {
      isSystemUser = true;
      uid = pin flaresolverr.uid;
      group = "flaresolverr";
    };
  };

  virtualisation.oci-containers.containers = {
    gluetun = {
      inherit (gluetun) image;
      # VPN namespace owner: NET_ADMIN and /dev/net/tun require root.
      rootReason = "needs NET_ADMIN and /dev/net/tun to create and manage the VPN namespace";
      extraOptions = [
        "--cap-add=NET_ADMIN"
        "--device=/dev/net/tun:/dev/net/tun"
        "--sysctl=net.ipv6.conf.all.disable_ipv6=1"
        "--sysctl=net.ipv4.conf.all.src_valid_mark=1"
        "--ip=${gluetunNetwork.ipv4.host}"
      ];
      networks = [ gluetunNetwork.name ];
      environment = {
        VPN_SERVICE_PROVIDER = "protonvpn";
        VPN_TYPE = "wireguard";
        PORT_FORWARD_ONLY = "on";
        VPN_PORT_FORWARDING = "on";
        VPN_PORT_FORWARDING_PROVIDER = "protonvpn";
        # One for slskd, one for qBittorrent.
        VPN_PORT_FORWARDING_PORTS_COUNT = "2";
        VPN_PORT_FORWARDING_UP_COMMAND = qbittorrentPreferences { } {
          listen_port = "$port";
          current_network_interface = "{{VPN_INTERFACE}}";
          random_port = false;
          upnp = false;
        };
        # qBittorrent keeps a stale port across reconnects unless it is re-set;
        # best-effort without --retry-connrefused so shutdown does not stall when
        # qBittorrent has already stopped.
        VPN_PORT_FORWARDING_DOWN_COMMAND = qbittorrentPreferences { retry = false; } {
          listen_port = 0;
          current_network_interface = "lo";
        };
        HTTPPROXY = "on";
        # Loopback-only inside gluetun's netns (never published to the host).
        HTTP_CONTROL_SERVER_ADDRESS = "127.0.0.1:8000";
        HTTP_CONTROL_SERVER_LOG = "off";
        HTTP_CONTROL_SERVER_AUTH_CONFIG_FILEPATH = "/gluetun/auth/config.toml";
      };
      environmentFiles = [
        config.sops.templates."gluetun.env".path
      ];
      volumes = [
        "${gluetunAuthConfig}:/gluetun/auth/config.toml:ro"
      ];
      ports = [
        "127.0.0.1:${webPort}:${webPort}"
        "127.0.0.1:${toString gluetun.port}:${toString gluetun.internalPort}"
        "127.0.0.1:${toString flaresolverr.port}:${toString flaresolverr.internalPort}"
        # Containers sharing gluetun's namespace publish through it
        "127.0.0.1:${toString torrentIndexer.port}:${toString torrentIndexer.port}"
        "127.0.0.1:${toString slskd.port}:${toString slskd.port}"
        "127.0.0.1:${toString bitmagnet.port}:${toString bitmagnet.internalPort}"
      ];
    };

    qbittorrent = {
      image = qbtRef;
      pull = "never";
      user = qbtUser;
      dependsOn = [ "gluetun" ];
      extraOptions = [
        "--network=container:gluetun"
        # SIGTERM saves resume data, then waits up to Session\ShutdownTimeout
        # (preStart) for libtorrent teardown; podman's 10s default SIGKILLs it.
        "--stop-timeout=30"
      ];
      volumes =
        let
          # One mount: rename(2) fails across mount points, turning completion moves into copies.
          data = if qbittorrent.restrictDownloads then "${mediaDir}/downloads" else mediaDir;
        in
        [
          "${containerVolumesDir}/qbittorrent:/config"
          "${data}:${data}"
        ];
    };

    flaresolverr = {
      image = flaresolverrRef;
      dependsOn = [ "gluetun" ];
      extraOptions = [
        "--network=container:${gluetunNetwork.name}"
      ];
      # Overrides the image-baked nobody:nogroup with the declared account
      user = "${toString config.users.users.flaresolverr.uid}:${toString config.users.groups.flaresolverr.gid}";
      environment = {
        PORT = toString flaresolverr.internalPort;
      };
    };
  };

  systemd = {
    tmpfiles.rules = [
      "d ${containerVolumesDir}/qbittorrent 0755 qbittorrent media - -"
    ];

    services = {
      arr-pressure = lib.mkIf (qbittorrent.reserveBytes > 0) {
        description = "Pause active downloads below the media reserve";
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          StateDirectory = "arr-pressure";
          StateDirectoryMode = "0700";
          IPAddressDeny = "any";
          # qBittorrent shares gluetun's netns, so DNAT rewrites 127.0.0.1 -> gluetun IP before cgroup egress.
          IPAddressAllow = [
            "localhost"
            "${gluetunNetwork.ipv4.host}/32"
          ];
          ExecStart = "${lib.getExe' cfg.package "arr-pressure"} ${lib.escapeShellArg mediaDir} http://127.0.0.1:${toString qbittorrent.port} ${toString qbittorrent.reserveBytes}";
        };
      };
      "podman-gluetun".serviceConfig = {
        # A port-forwarding give-up exits gluetun with status 0, which
        # Restart=on-failure (oci-containers.nix) ignores; Restart=always +
        # ExecStartPost re-queues consumers under the podman module's
        # 30s backoff (no start limit, monitored by PodmanServiceRestartLoop) so
        # VPN recovery survives prolonged WAN outages.
        Restart = lib.mkForce "always";
        ExecStartPre = lib.mkBefore [
          # --disable-dns keeps containers.conf's LAN resolver instead of aardvark
          # on the bridge gateway, which would be routed into the VPN tunnel.
          "${podmanBin} network create --ignore --disable-dns --driver bridge --interface-name ${gluetunNetwork.interface} --subnet ${gluetunNetwork.ipv4.cidr} --gateway ${gluetunNetwork.ipv4.gateway} ${gluetunNetwork.name}"
          "${systemctlBin} stop ${lib.concatStringsSep " " gluetunConsumerUnits}"
          "${podmanBin} rm -f --ignore ${lib.concatStringsSep " " gluetunConsumers}"
        ];
        ExecStartPost = [
          "${systemctlBin} start --no-block ${lib.concatStringsSep " " gluetunConsumerUnits}"
        ];
      };

      "podman-qbittorrent" = {
        after = [ gluetunUnit ];
        bindsTo = [ gluetunUnit ];
        partOf = [ gluetunUnit ];
        preStart =
          let
            qbtDir = "${containerVolumesDir}/qbittorrent";
            conf = "${qbtDir}/qBittorrent/qBittorrent.conf";
          in
          ''
              set -o pipefail
              ${podmanBin} image exists ${qbtRef} || ${qbtImage} | ${podmanBin} load
              mkdir -p ${lib.escapeShellArg "${qbtDir}/qBittorrent"}

              if [ ! -f ${lib.escapeShellArg conf} ]; then
                cp ${config.sops.templates."qbittorrent.conf".path} ${lib.escapeShellArg conf}
              fi

              # Always enforce auth / interface settings (qBittorrent 5.x reads [BitTorrent]/[WebUI])
              ${crudiniBin} --set ${lib.escapeShellArg conf} BitTorrent 'Session\Interface'        tun0
              ${crudiniBin} --set ${lib.escapeShellArg conf} BitTorrent 'Session\InterfaceName'    tun0
              ${crudiniBin} --set ${lib.escapeShellArg conf} WebUI      LocalHostAuth              false
              ${crudiniBin} --set ${lib.escapeShellArg conf} WebUI      HostHeaderValidation       true
            ${crudiniBin} --set ${lib.escapeShellArg conf} WebUI ServerDomains ${lib.escapeShellArg webHostsIni}
              ${crudiniBin} --set ${lib.escapeShellArg conf} WebUI      AuthSubnetWhitelistEnabled true
              ${crudiniBin} --set ${lib.escapeShellArg conf} WebUI      AuthSubnetWhitelist        "127.0.0.1/32, ${gluetunNetwork.ipv4.gateway}/32"

              # Bound libtorrent teardown (default -1: unlimited).
              ${crudiniBin} --set ${lib.escapeShellArg conf} BitTorrent 'Session\ShutdownTimeout' 5

              # Default save paths, so a fresh volume never downloads into the container.
              ${crudiniBin} --set ${lib.escapeShellArg conf} BitTorrent 'Session\DefaultSavePath' ${lib.escapeShellArg "${mediaDir}/downloads/complete"}
              ${crudiniBin} --set ${lib.escapeShellArg conf} BitTorrent 'Session\TempPathEnabled' true
              ${crudiniBin} --set ${lib.escapeShellArg conf} BitTorrent 'Session\TempPath'        ${lib.escapeShellArg "${mediaDir}/downloads/incomplete"}

              ${findBin} ${lib.escapeShellArg qbtDir} \( ! -user qbittorrent -o ! -group media \) -exec chown -h qbittorrent:media {} +
          '';
      };

      "qbittorrent-trackers" = {
        description = "Refresh qBittorrent additional trackers list";
        after = [
          "network-online.target"
          "podman-qbittorrent.service"
        ];
        wants = [
          "network-online.target"
          "podman-qbittorrent.service"
        ];
        serviceConfig = cfg.systemdHardening // {
          Type = "oneshot";
          DynamicUser = true;
          ExecStart = lib.getExe qbittorrentTrackersScript;
        };
      };

      "podman-flaresolverr" = {
        after = [ gluetunUnit ];
        bindsTo = [ gluetunUnit ];
        partOf = [ gluetunUnit ];
        # imageStream would re-stream the whole image on every (re)start
        preStart = "${podmanBin} image exists ${flaresolverrRef} || ${flaresolverrImage} | ${podmanBin} load";
      };

      "restart-gluetun" = {
        description = "Restart Gluetun VPN to rotate IP";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${systemctlBin} restart podman-gluetun.service";
        };
      };
    };

    timers = {
      arr-pressure = lib.mkIf (qbittorrent.reserveBytes > 0) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # See the metric timers in reconcile.nix: never run during activation.
          OnActiveSec = "3min";
          OnUnitInactiveSec = "1min";
        };
      };
      "restart-gluetun" = {
        description = "Timer to restart Gluetun VPN";
        wantedBy = [ "timers.target" ];
        timerConfig = gluetun.rotateTimerConfig // {
          OnCalendar = gluetun.rotateCalendar;
        };
      };

      "qbittorrent-trackers" = {
        description = "Periodic qBittorrent additional trackers refresh";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          RandomizedDelaySec = "15m";
          FixedRandomDelay = true;
          Persistent = true;
        };
      };
    };
  };
}
