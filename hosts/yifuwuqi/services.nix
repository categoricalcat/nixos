# Services configuration module

{
  addresses,
  allAddresses,
  config,
  pkgs,
  systemdHardening,
  ...
}:
let
  sources = pkgs.callPackage ../../nix/sources/generated.nix { };
  inherit (config.yi.services.arr) mediaDir;
in
{
  imports = [
    ../../modules/services/nfs/server.nix
    ../../modules/services/avahi.nix
    ../../modules/services/ssh
    ../../modules/services/cloudflared.nix
    ../../modules/services/tailscale.nix
    ../../modules/services/ai/llama-cpp.nix
    # ../../modules/services/playit-agent.nix
    # ../../modules/services/localtonet.nix
    # ../../modules/services/omada-controller.nix
    ../../modules/services/github-runner.nix
    ../../modules/services/nginx
    ../../modules/services/forgejo.nix
    ../../modules/services/forgejo-runner.nix
    ../../modules/services/cockpit.nix
    # ../../modules/services/terraria.nix
    #../../modules/services/nextcloud
    # ../../modules/services/monitoring/netdata.nix
    ../../modules/services/monitoring/exporters.nix
    ../../modules/services/monitoring/storage.nix
    ../../modules/services/monitoring/prometheus.nix
    ../../modules/services/monitoring/workload-metrics.nix
    ../../modules/services/monitoring/loki.nix
    ../../modules/services/monitoring/promtail.nix
    ../../modules/services/monitoring/security-monitor
    ../../modules/services/monitoring/disk-usage.nix
    ../../modules/services/monitoring/grafana.nix
    ../../modules/services/webdav.nix
    ../../modules/services/searxng
    ../../modules/services/valkey.nix
    ../../modules/services/firecrawl.nix
    ../../modules/services/opencode.nix
    ../../modules/services/dsh
    ../../modules/services/attic/server.nix
    ../../modules/services/attic/closure-keeper.nix
    ../../modules/services/hydra/coordinator.nix
    ../../modules/services/jellyfin.nix
    ../../modules/services/pinepods.nix
    ../../modules/services/homepage
    ../../modules/services/ai/sillytavern
    ../../modules/services/authelia.nix
  ];

  docs.enable = true;

  yi = {
    ingress.role = "local";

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
      hydra = {
        enable = true;
        ciTrigger.enable = true;
      };
      nixCache.enable = true;

      arr = {
        enable = true;
        inherit systemdHardening;
        services = {
          radarr.port = addresses.services.radarr.port;
          sonarr.port = addresses.services.sonarr.port;
          lidarr.port = addresses.services.lidarr.port;
          readarr.port = addresses.services.readarr.port;
          bazarr.port = addresses.services.bazarr.port;
          prowlarr = {
            inherit (addresses.services.prowlarr) port domain;
          };
          torrentIndexer.port = addresses.services.torrent-indexer.port;
          seerr.port = addresses.services.jellyseerr.port;
          jellyfin.port = addresses.services.jellyfin.port;
          qbittorrent.port = addresses.services.qbittorrent.port;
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
        };
      };

      # Marinara supplies the prompt set; the Nix per-model presets keep
      # their sampler/context tuning on top. Pinned via nix/sources/generated.nix.
      sillytavern = {
        enable = true;
        presetBase = {
          file = "${sources.sillytavern-settings.src}/Marinara's Essentials/Preset/Marinara's Spaghetti Recipe.json";
          bias.file = "${sources.sillytavern-settings.src}/Marinara's Essentials/Logit Bias/Marinara's Logit Bias.json";
        };
      };
    };
  };

  security.pam = {
    services.sshd.googleAuthenticator.enable = true;
  };

  services = {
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
            # Gateway is key-only for sshd (modules/services/ssh), and a ban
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
      paths = {
        "${mediaDir}/movies" = "data";
        "${mediaDir}/tv" = "data";
        "${mediaDir}/music" = "data";
        "${mediaDir}/books" = "data";
        "/persist/media/podcasts" = "data";
        "/srv/shares/share" = "data";
        "/home" = "data";
        "/var/log" = "data";
        "/nix" = "system";
        ${addresses.services.postgresql.dataRoot} = "system";
        ${allAddresses.monitoring.dataRoot} = "system";
        ${config.virtualisation.containers.storage.rootful.settings.storage.graphroot} = "system";
        "/var/lib/private/atticd" = "system";
        ${config.services.forgejo.stateDir} = "system";
      };
    };
  };

  environment.systemPackages = with pkgs; [
    google-authenticator
  ];
}
