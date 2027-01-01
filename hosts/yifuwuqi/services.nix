# Services configuration module

{
  addresses,
  allAddresses,
  config,
  inputs,
  lib,
  pkgs,
  systemdHardening,
  ...
}:
let
  inherit (config.yi.services.arr) mediaDir;
  inherit (addresses) agentInstances agentUsers;
  agents = lib.unique (lib.mapAttrsToList (_: instance: instance.app) agentInstances);
  agentFiles = {
    opencode = [
      ".config/opencode"
      ".opencode/skills"
    ];
    dsh = [
      ".dsh/AGENTS.md"
      ".dsh/cordis.patch.yml"
    ];
  };
in
{
  imports = [
    ../../modules/services/files/nfs/server.nix
    ../../modules/services/identity/ssh
    ../../modules/services/overlay/cloudflared.nix
    ../../modules/services/overlay/tailscale.nix
    ../../modules/services/ai/llama-cpp.nix
    ../../modules/services/ingress/nginx
    ../../modules/services/ci/forgejo.nix
    ../../modules/services/ci/forgejo-runner.nix
    ../../modules/services/observe/cockpit.nix
    ../../modules/services/observe/monitoring/exporters.nix
    ../../modules/services/observe/monitoring/storage.nix
    ../../modules/services/observe/monitoring/prometheus.nix
    ../../modules/services/observe/monitoring/workload-metrics.nix
    ../../modules/services/observe/monitoring/loki.nix
    ../../modules/services/observe/monitoring/promtail.nix
    ../../modules/services/observe/monitoring/security-monitor
    ../../modules/services/observe/monitoring/disk-usage.nix
    ../../modules/services/observe/monitoring/grafana.nix
    ../../modules/services/files/webdav.nix
    ../../modules/services/ai/searxng
    ../../modules/services/valkey.nix
    ../../modules/services/ai/firecrawl.nix
    ../../modules/services/ai/opencode.nix
    ../../modules/services/ai/dsh
    ../../modules/services/ci/nix-cache.nix
    ../../modules/services/media/jellyfin.nix
    ../../modules/services/media/pinepods.nix
    ../../modules/arr/digarr.nix
    ../../modules/services/observe/homepage
    ../../modules/services/ai/sillytavern
    ../../modules/services/identity/authelia.nix
  ];

  docs.enable = true;

  # Reserve the old owners for offline state and rollback.
  users.groups = lib.genAttrs agents (_: { });
  users.users = lib.genAttrs agents (name: {
    isSystemUser = true;
    group = name;
    home = "/var/lib/${name}";
  });
  assertions = map (
    user:
    let
      account = config.users.users.${user};
    in
    {
      assertion =
        account.isNormalUser
        && !account.isSystemUser
        && account.uid != null
        && account.uid > 0
        && account.home == "/home/${user}";
      message = "Agent workspace ${user} requires a dedicated normal login and home.";
    }
  ) agentUsers;

  systemd.services = lib.mapAttrs (
    _:
    { user, app, ... }:
    let
      inherit (config.users.users.${user}) home group;
      managed = config.home-manager.users.${user};
    in
    {
      after = [ "home-manager-${user}.service" ];
      requires = [ "home-manager-${user}.service" ];
      path = [
        managed.home.path
        "/run/current-system/sw"
      ];
      restartTriggers = [ managed.home-files ];
      environment = {
        HOME = home;
        FIRECRAWL_QUEUE_USER = addresses.services.firecrawl-mcp.interactiveLogins.${user};
      };
      serviceConfig = {
        User = user;
        Group = group;
        WorkingDirectory = home;
        Slice = "system-${app}.slice";
        UMask = "0077";
        # Show only this login's home. Never clean up an interactive user's IPC.
        ProtectHome = "tmpfs";
        BindPaths = [ home ];
        RemoveIPC = false;
        InaccessiblePaths = [
          "-${home}/.ssh"
          "-/persist/keys"
        ];
        BindReadOnlyPaths = map (file: "${managed.home-files}/${file}:${home}/${file}") (
          [ ".agents" ] ++ agentFiles.${app}
        );
      };
    }
  ) agentInstances;

  yi = {
    ingress.role = "local";
    cockpit.enable = true;

    tailscale = {
      # Subnet router for the fallback uplink's router only: enp4s0 is the sole
      # tailnet foothold in 192.168.0.0/24, so advertising that one address
      # exposes its admin UI to tailnet devices. A /32 rather than the /24 keeps
      # a roaming client that sits on its own 192.168.0.0/24 from routing that
      # whole subnet here. tailscaled SNATs subnet-route traffic to the enp4s0
      # address by default, so the router needs no route back. The route needs
      # approval in the Tailscale admin console, and only peers with
      # acceptRoutes use it - plain LAN clients have no path here.
      routingMode = "server";
      advertiseRoutes = [ addresses.network.secondary.ipv4.gatewayRoute ];
      # MagicDNS off: eno1 is the one resolver path this host is allowed, and a
      # second `~.` link from tailscale0 would race it and survive a DoT cutover.
      acceptDns = false;
      ssh = true;
      udpGroInterfaces = [
        addresses.network.lan.interface
        addresses.network.secondary.interface
      ];
    };

    services = {
      cloudflared.enable = true;
      firecrawl = {
        enable = true;
        mcp.enable = true;
      };
      pinepods.enable = true;
      digarr = {
        enable = true;
        inherit systemdHardening;
      };
      prometheusExporters.enable = true;
      valkey.enable = true;
      authelia.enable = true;
      forgejoRunner.enable = true;
      nixCache.enable = true;

      arr = {
        enable = true;
        metricsDir = allAddresses.monitoring.nodeTextfileDir;
        inherit systemdHardening;
        services = {
          radarr.port = addresses.services.radarr.port;
          sonarr.port = addresses.services.sonarr.port;
          lidarr.port = addresses.services.lidarr.port;
          readarr = {
            enable = addresses.services ? readarr;
          }
          // lib.optionalAttrs (addresses.services ? readarr) { inherit (addresses.services.readarr) port; };
          bazarr = {
            inherit (addresses.services.bazarr) port domain;
          };
          prowlarr = {
            inherit (addresses.services.prowlarr) port domain;
          };
          torrentIndexer.port = addresses.services.torrent-indexer.port;
          seerr.port = addresses.services.jellyseerr.port;
          jellyfin = {
            inherit (addresses.services.jellyfin) port;
            metricsCredential = config.sops.secrets.${config.yi.services.jellyfin.apiKeySecret}.path;
          };
          qbittorrent = {
            inherit (addresses.services.qbittorrent) port domain;
            reserveBytes = 50 * 1024 * 1024 * 1024;
            restrictDownloads = true;
          };
          flaresolverr = {
            inherit (addresses.services.flaresolverr) port internalPort;
          };
          gluetun = {
            inherit (addresses.services.gluetun) port internalPort;
            inherit (addresses.containers.gluetun) network;
            rotateCalendar = config.yi.maintenance.slots.gluetunRotate.calendar;
            rotateTimerConfig = config.yi.maintenance.slots.gluetunRotate.timerConfig;
          };
          slskd = {
            inherit (addresses.services.slskd) port listenPort;
          };
          bitmagnet = {
            inherit (addresses.services.bitmagnet) port internalPort;
            pruneCalendar = config.yi.maintenance.slots.bitmagnetPrune.calendar;
            pruneTimerConfig = config.yi.maintenance.slots.bitmagnetPrune.timerConfig;
          };
        };
      };

      jellyfin =
        let
          videoLibraryOptions = {
            EnableRealtimeMonitor = true;
            EnableTrickplayImageExtraction = true;
            RequirePerfectSubtitleMatch = false;
            SaveSubtitlesWithMedia = true;
            SkipSubtitlesIfAudioTrackMatches = false;
            SkipSubtitlesIfEmbeddedSubtitlesPresent = false;
          };
        in
        {
          inherit systemdHardening;
          hardwareAcceleration = {
            enable = true;
            device = "/dev/dri/renderD128";
          };
          system = {
            ServerName = "yifuwuqi";
            EnableMetrics = true;
            QuickConnectAvailable = true;
            RemoteClientBitrateLimit = 0;
            TrickplayOptions = {
              EnableHwAcceleration = true;
              # Radeon 680M VAProfileJPEGBaseline exposes VLD decode only, no EncPicture.
              EnableHwEncoding = false;
              JpegQuality = 95;
              Qscale = 2;
              WidthResolutions = [ 320 ];
            };
          };
          encoding = {
            HardwareAccelerationType = "vaapi";
            VaapiDevice = "/dev/dri/renderD128";
            EnableHardwareEncoding = true;
            AllowHevcEncoding = true;
            AllowAv1Encoding = false;
            HardwareDecodingCodecs = [
              "h264"
              "hevc"
              "vp9"
              "av1"
            ];
            EnableDecodingColorDepth10Hevc = true;
            EnableDecodingColorDepth10Vp9 = true;
            EnableDecodingColorDepth10HevcRext = false;
            EnableDecodingColorDepth12HevcRext = false;
            PreferSystemNativeHwDecoder = true;
            EnableTonemapping = true;
            EnableVppTonemapping = false;
            TonemappingAlgorithm = "bt2390";
            TonemappingMode = "auto";
            TonemappingRange = "auto";
            DeinterlaceMethod = "bwdif";
            DeinterlaceDoubleRate = true;
            EnableAudioVbr = true;
            EnableSubtitleExtraction = true;
            EnableThrottling = true;
            EnableSegmentDeletion = true;
            EncodingThreadCount = -1;
            H264Crf = 18;
            H265Crf = 22;
            EncoderPreset = "medium";
          };
          branding = {
            SplashscreenEnabled = false;
          };
          libraries = [
            {
              name = "Movies";
              collectionType = "movies";
              paths = [ "${mediaDir}/movies" ];
              options = videoLibraryOptions;
            }
            {
              name = "Shows";
              collectionType = "tvshows";
              paths = [ "${mediaDir}/tv" ];
              options = videoLibraryOptions;
            }
            {
              name = "Music";
              collectionType = "music";
              paths = [ "${mediaDir}/music" ];
              options.EnableRealtimeMonitor = true;
            }
            {
              name = "Books";
              collectionType = "books";
              paths = [ "${mediaDir}/books" ];
              options.EnableRealtimeMonitor = true;
            }
          ];
          users = [
            {
              name = "yi";
              passwordSecret = "samba/credentials/yi";
              passwordKey = "password";
              policy = {
                IsAdministrator = true;
                EnableAllFolders = true;
                EnableRemoteAccess = true;
                EnableSubtitleManagement = true;
                EnableMediaPlayback = true;
                EnableVideoPlaybackTranscoding = true;
                EnableAudioPlaybackTranscoding = true;
                EnablePlaybackRemuxing = true;
                RemoteClientBitrateLimit = 0;
              };
              configuration = {
                PlayDefaultAudioTrack = true;
                RememberAudioSelections = true;
                RememberSubtitleSelections = true;
                EnableNextEpisodeAutoPlay = true;
              };
            }
          ];
        };

      # Marinara supplies the prompt set; the Nix per-model presets keep
      # their sampler/context tuning on top. Pinned via flake.lock.
      sillytavern = {
        enable = true;
        presetBase = {
          file = "${inputs.sillytavern-settings}/Marinara's Essentials/Preset/Marinara's Spaghetti Recipe.json";
          bias.file = "${inputs.sillytavern-settings}/Marinara's Essentials/Logit Bias/Marinara's Logit Bias.json";
        };
      };
    };
  };

  # Global PasswordAuthentication=false makes nixpkgs sshd.nix set
  # unixAuth=false, which silently drops pam_google_authenticator.so from
  # /etc/pam.d/sshd even for the LAN Match Address block.
  security.pam.services.sshd = {
    unixAuth = lib.mkForce true;
    googleAuthenticator.enable = true;
  };

  services = {
    chrony.enable = true;
    openssh.enable = true;
    tailscale.enable = true;
    nfs.server.enable = true;
    postgresql.enable = true;
    nginx.enable = true;
    forgejo.enable = true;
    prometheus.enable = true;
    cadvisor.enable = true;
    loki.enable = true;
    vector.enable = true;
    grafana.enable = true;
    dufs.enable = true;
    searx.enable = true;
    jellyfin.enable = true;
    homepage-dashboard.enable = true;

    logrotate = {
      enable = true;
      checkConfig = true;
    };

    fail2ban = {
      enable = true;
      jails = {
        "sshd" = {
          settings = {
            mode = "aggressive";
            # Gateway is key-only for sshd, and a ban
            # would cut every tailnet client at once. A jail-level ignoreip
            # replaces the default, so loopback is repeated.
            ignoreip = "127.0.0.1/8 ::1 ${allAddresses.hosts.yirukou.network.lan.ipv4.host}";
          };
          enabled = true;
        };
        "nginx-http-auth".enabled = true;
        "nginx-botsearch".enabled = true;
        "nginx-badbots".enabled = true;
      };
    };

    llama-cpp-node = {
      enable = true;
      backend = "vulkan";
    };

    tor = {
      enable = true;
      client.enable = true;
      settings = {
        # Cap circuit build timeout so adaptive CBT cannot drift back to 60s
        # after transient WAN/guard hiccups, rotate circuits every 3m instead of
        # 10m, and fail stalled SOCKS streams faster than Tor's 120s default.
        LearnCircuitBuildTimeout = false;
        CircuitBuildTimeout = 10;
        MaxCircuitDirtiness = 180;
        SocksTimeout = 30;
      };
    };

    fwupd.enable = true;
    opencode.enable = true;
    dsh.enable = true;
    security-monitor.enable = true;
    disk-usage = {
      enable = true;
      paths =
        lib.genAttrs (map (sub: "${mediaDir}/${sub}") (
          (import ../../modules/arr/app-specs.nix).libraryNames
          ++ [
            "downloads"
            "podcasts"
          ]
        )) (_: "data")
        // {
          ${mediaDir} = "data";
          "/srv/shares/share" = "data";
          "/home" = "data";
          "/var/log" = "data";
          "/nix" = "system";
          ${addresses.services.postgresql.dataRoot} = "system";
          ${allAddresses.monitoring.dataRoot} = "system";
          ${config.virtualisation.containers.storage.rootful.settings.storage.graphroot} = "system";
          "/var/lib/nix-cache" = "system";
          ${config.services.forgejo.stateDir} = "system";
        };
    };
  };

  environment.systemPackages = [
    config.yi.services.arr.cliPackage
    pkgs.google-authenticator
  ];
}
