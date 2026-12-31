# Per-host registry: network placement, SSH, build roles, and service
# entries. Consumed by the address registry.
{
  baseDomain,
  dnsProviders,
}:
let
  mkAddr = host: prefixLength: {
    inherit host prefixLength;
    address = "${host}/${toString prefixLength}";
  };

  mkDhcpPool = start: end: {
    inherit start end;
    range = "${start} - ${end}";
  };

  mkTailscaleIpv4 = host: {
    domain = "ts";
    interface = "tailscale0";
    ipv4 = mkAddr host 32;
  };

  mkSsh = listenAddresses: {
    listenPort = 24212;
    inherit listenAddresses;
  };

  mkNixBuild =
    {
      useRemoteBuilders ? true,
      remoteBuilder,
      maxJobs,
      speedFactor,
    }:
    {
      enable = true;
      inherit
        useRemoteBuilders
        remoteBuilder
        maxJobs
        speedFactor
        ;
      systems = [
        "x86_64-linux"
        # Steam/gamescope-wsi on yitaishi pulls uncached i686-linux derivations
        # (e.g. glm); x86_64-linux builders execute them via extra-platforms.
        "i686-linux"
      ];
      supportedFeatures = [
        "nixos-test"
        "benchmark"
        "big-parallel"
        "kvm"
      ];
    };

  sharedServices = {
    llama-cpp.port = 11436;
    valkey.port = 24379;
    # Internal mTLS ingress: one port on both hosts, serving the application
    # vhosts on yifuwuqi and the machine-scrape paths on both.
    ingress.port = 24120;
  };

  # Off-net addresses each failover host pings to judge its primary uplink
  # (the gateway-failover module).
  failoverPingTargets = [
    "216.239.35.0"
    "200.160.0.8"
  ];

  # RFC 7534 AS112 sinkhole addresses returned by AdGuard custom-IP blocking.
  sinkhole = {
    ipv4.host = "192.175.48.1";
    ipv6.host = "2620:4f:8000::1";
  };

  lanIpv4Cidr = "10.42.0.0/24";
  lanIpv6Cidr = "fd75:c55f:6d19:1::/64";
  yirukouLanIpv4 = "10.42.0.1";
  yirukouLanIpv6 = "fd75:c55f:6d19:1::1";
  yifuwuqiLanIpv4 = "10.42.0.2";
  yifuwuqiLanIpv6 = "fd75:c55f:6d19:1::2";
in
{
  yifuwuqi =
    let
      # 24012 is already assigned to Firecrawl MCP.
      workspaceOffsets = {
        yi = 0;
        workd = 3;
      };
      agentUsers = builtins.attrNames workspaceOffsets;
      agentApps = {
        opencode = {
          port = 24010;
          proxy.bodySize = "1G";
        };
        dsh.port = 24011;
      };
      agentInstances = builtins.listToAttrs (
        builtins.concatMap (
          app:
          map (user: {
            name = "${app}-${user}";
            value = {
              inherit app user;
              domain = "${app}-${user}.${baseDomain}";
              port = agentApps.${app}.port + workspaceOffsets.${user};
              proxy = (agentApps.${app}.proxy or { }) // {
                longTimeouts = true;
                workspace = true;
              };
            };
          }) agentUsers
        ) (builtins.attrNames agentApps)
      );
      tsIpv4 = "100.69.0.6";
      lanInterface = "eno1";
      secondaryInterface = "enp4s0";
      secondaryGateway = "192.168.0.1";
      tailscale = {
        domain = "ts";
        interface = "tailscale0";
        ipv6 = mkAddr "fd7a:115c:a1e0::8501:3aa9" 128;
        ipv4 = mkAddr tsIpv4 32 // {
          cidr = "100.64.0.0/10";
        };
      };
      pgSocketDir = "/run/postgresql";
      pgDatabases = {
        forgejo = "forgejo";
        grafana = "grafana";
        authelia = "authelia";
        digarr = "digarr";
        firecrawl-mcp = "firecrawl-mcp";
      };
      defaultContainerSubnet = "10.88.0.0/16";
      containerSubnetPools = [
        {
          base = "172.17.0.0/16";
          size = 24;
        }
        {
          base = "172.18.0.0/16";
          size = 24;
        }
      ];
      cloudflaredCidr = "10.89.0.0/24";
      # Fixed so the VPN bridge stays deterministic: gluetun owns the network
      # namespace that qBittorrent, slskd, flaresolverr, torrent-indexer, and bitmagnet share.
      gluetunCidr = "172.19.0.0/24";
      applicationSourceSubnets = [
        defaultContainerSubnet
      ]
      ++ map (pool: pool.base) containerSubnetPools;
    in
    {
      inherit agentUsers agentInstances;
      hostName = "yifuwuqi";
      # deploy-rs target; deploy derives its node list from this flag.
      # yichuang is absent from the registry entirely, so WSL stays out of deploy-rs.
      deploy = true;

      dns = {
        port = 53;
        lanUpstreams = [
          yirukouLanIpv6
          yirukouLanIpv4
        ];
        # Extra stub listeners for LAN/Tailscale secondary DNS and Podman
        # containers; avoids wildcard bind so aardvark-dns keeps container
        # bridge gateways (172.17.x.1, 10.89.0.1).
        stubListenAddresses = [
          "::1"
          yifuwuqiLanIpv6
          "127.0.0.1"
          yifuwuqiLanIpv4
          tsIpv4
        ];
      };

      network = {
        vpn = tailscale;
        inherit tailscale sinkhole;

        lan = {
          interface = lanInterface;
          ipv6 = mkAddr yifuwuqiLanIpv6 64 // {
            cidr = lanIpv6Cidr;
          };
          ipv4 = mkAddr yifuwuqiLanIpv4 24 // {
            gateway = yirukouLanIpv4;
          };
        };

        # Fallback uplink. The host address is DHCP-assigned; only the subnet
        # and its router are fixed. That router's admin UI is advertised to
        # the tailnet from this host entry.
        secondary = {
          interface = secondaryInterface;
          # Above gatewayFailover.primary.metric, so this default route only
          # wins once the primary's is withdrawn.
          routeMetric = 200;
          ipv4 = {
            cidr = "192.168.0.0/24";
            prefixLength = 24;
            gateway = secondaryGateway;
            gatewayRoute = "${secondaryGateway}/32";
          };
        };
      };

      gatewayFailover = {
        primary = {
          interface = lanInterface;
          gateway = yirukouLanIpv4;
          metric = 100;
        };
        fallback.interface = secondaryInterface;
        pingTargets = failoverPingTargets;
      };

      # Plain SSH over the LAN and the tailnet subnet route, not the
      # Cloudflare tunnel (cloudflare.aset.love).
      ssh =
        mkSsh [
          tsIpv4
          yifuwuqiLanIpv6
          yifuwuqiLanIpv4
        ]
        // {
          domain = "ssh.${baseDomain}";
        };

      services = {
        grafana = {
          name = "Grafana";
          group = "Monitoring";
          desktopIcon = "utilities-system-monitor.svg";
          domain = "grafana.${baseDomain}";
          socket = "/run/grafana/grafana.sock";
          proxy = { };
        };
        prometheus.port = 24090;
        cockpit = {
          name = "Cockpit";
          group = "Infrastructure";
          desktopIcon = "applications-system.svg";
          domain = "cockpit.${baseDomain}";
          port = 24091;
          proxy = {
            longTimeouts = true;
            noBuffering = true;
          };
        };
        loki.port = 24100;
        postgresql = {
          packageAttr = "postgresql_18";
          socketDir = pgSocketDir;
          dataRoot = "/persist/postgresql";
          databases = pgDatabases;
        };
        forgejo = {
          name = "Forgejo";
          group = "Infrastructure";
          icon = "gitea.png";
          desktopIcon = "git.svg";
          domain = "forgejo.${baseDomain}";
          httpPort = 24200;
          proxy = {
            websockets = false;
            bodySize = "512M";
          };
        };
        nix-cache = {
          name = "Nix Cache";
          group = "Infrastructure";
          icon = "nixos.png";
          desktopIcon = "distributor-logo-nixos.svg";
          domain = "nix-cache.${baseDomain}";
          port = 24209;
          proxy = {
            websockets = false;
            authExempt = "Nix substituters fetch signed narinfos and NARs over the private mesh without browser login";
          };
        };
        radarr = {
          name = "Radarr";
          group = "Arr Stack";
          desktopIcon = "deepin-movie.svg";
          domain = "radarr.${baseDomain}";
          port = 24878;
          proxy = { };
        };
        sonarr = {
          name = "Sonarr";
          group = "Arr Stack";
          desktopIcon = "me-tv.svg";
          domain = "sonarr.${baseDomain}";
          port = 24989;
          proxy = { };
        };
        lidarr = {
          name = "Lidarr";
          group = "Arr Stack";
          desktopIcon = "multimedia-audio-player.svg";
          domain = "lidarr.${baseDomain}";
          port = 24686;
          proxy = { };
        };
        readarr = {
          name = "Readarr";
          group = "Arr Stack";
          desktopIcon = "accessories-ebook-reader.svg";
          domain = "readarr.${baseDomain}";
          port = 24787;
          proxy = { };
        };
        prowlarr = {
          name = "Prowlarr";
          group = "Arr Stack";
          desktopIcon = "preferences-system-search.svg";
          domain = "prowlarr.${baseDomain}";
          port = 24696;
          proxy = { };
        };
        torrent-indexer = {
          name = "Torrent Indexer";
          group = "Arr Stack";
          icon = "prowlarr.png";
          desktopIcon = "preferences-system-search.svg";
          domain = "torrent-indexer.${baseDomain}";
          port = 24181;
          proxy = { };
        };
        bazarr = {
          name = "Bazarr";
          group = "Arr Stack";
          desktopIcon = "gnome-subtitles.svg";
          domain = "bazarr.${baseDomain}";
          port = 24767;
          proxy = { };
        };
        jellyfin = {
          name = "Jellyfin";
          group = "Media";
          domain = "jellyfin.${baseDomain}";
          port = 24096;
          proxy = {
            authExempt = "TV and mobile clients authenticate directly and cannot complete a browser login";
          };
        };
        jellyseerr = {
          name = "Jellyseerr";
          group = "Media";
          desktopIcon = "multimedia-video-player.svg";
          domain = "jellyseerr.${baseDomain}";
          port = 24055;
          proxy.upstreamLan = true;
        };
        pinepods = {
          name = "Pinepods";
          group = "Media";
          desktopIcon = "podcast.svg";
          domain = "pinepods.${baseDomain}";
          port = 24085;
          proxy.authExempt = "podcast and mobile clients use Pinepods API keys and cannot complete a browser login";
        };
        flaresolverr = {
          domain = "flaresolverr.${baseDomain}";
          port = 24191;
          # Gluetun netns listen port; host publish is `port:internalPort`.
          internalPort = 8191;
        };
        # Gluetun's HTTP proxy. No domain and no group on purpose: it is not a
        # web UI, so the homepage dashboard, the desktop web-app list, and the
        # proxy-vhost list all skip it.
        gluetun = {
          port = 8889;
          internalPort = 8888;
        };
        # BitMagnet local DHT Torznab indexer. No domain and no group on purpose:
        # exposes only Torznab on loopback for Prowlarr (never a web UI).
        bitmagnet = {
          port = 24333;
          internalPort = 3333;
        };
        qbittorrent = {
          name = "qBittorrent";
          group = "Arr Stack";
          domain = "qbittorrent.${baseDomain}";
          port = 24080;
          proxy = { };
        };
        slskd = {
          name = "Soulseek";
          group = "Arr Stack";
          desktopIcon = "soulseek.svg";
          domain = "slskd.${baseDomain}";
          port = 24530;
          listenPort = 2234;
          proxy = { };
        };
        digarr = {
          name = "Digarr";
          group = "Arr Stack";
          desktopIcon = "multimedia-audio-player.svg";
          domain = "digarr.${baseDomain}";
          port = 24086;
          # Mood search holds the request open for the whole local AI batch.
          proxy.longTimeouts = true;
        };
        homepage = {
          name = "Homepage";
          desktopIcon = "kfm_home.svg";
          domain = "homepage.${baseDomain}";
          port = 24082;
          proxy.upstreamLan = true;
        };
        searxng = {
          name = "SearXNG";
          group = "Network";
          desktopIcon = "preferences-system-search.svg";
          domain = "searxng.${baseDomain}";
          port = 24888;
          proxy.websockets = false;
        };
        opencode = {
          name = "Opencode";
          group = "Infrastructure";
          icon = "terminal.png";
          desktopIcon = "utilities-terminal.svg";
          domain = "opencode.${baseDomain}";
          proxy.selector = "opencode";
        };
        dsh = {
          name = "DeepSeek Harness";
          group = "Infrastructure";
          icon = "terminal.png";
          desktopIcon = "utilities-terminal.svg";
          domain = "dsh.${baseDomain}";
          proxy.selector = "dsh";
        };
        # One nginx listener on the LAN address fronts every proxied backend
        # (local ingress); yirukou proxies each domain to it over mTLS.
        inherit (sharedServices) ingress;
        firecrawl.port = 24002;
        firecrawl-mcp = {
          port = 24012;
          # Only interactive clients get a Home Manager registration.
          interactiveLogins = {
            yi = "yi";
            workd = pgDatabases.firecrawl-mcp;
          };
        };
        inherit (sharedServices) llama-cpp;
        valkey = {
          inherit (sharedServices.valkey) port;
          # No unbound cachedb here. Cap for local consumers.
          maxMemory = "512mb";
        };
        sillytavern = {
          name = "SillyTavern";
          group = "Infrastructure";
          desktopIcon = "internet-chat.svg";
          domain = "sillytavern.${baseDomain}";
          port = 24000;
          proxy = {
            bodySize = "10M";
            longTimeouts = true;
          };
        };
        docs = {
          name = "Docs";
          group = "Infrastructure";
          icon = "gitbook.png";
          desktopIcon = "devdocs.svg";
          domain = "docs.${baseDomain}";
          port = 24083;
          proxy.websockets = false;
        };
        webdav = {
          name = "WebDAV";
          group = "Infrastructure";
          desktopIcon = "system-file-manager.svg";
          domain = "webdav.${baseDomain}";
          port = 24084;
          proxy = {
            websockets = false;
            bodySize = "0";
            noBuffering = true;
            longTimeouts = true;
            authExempt = "native WebDAV clients (davfs2, Dolphin, rclone, mobile) authenticate via HTTP Basic Auth and cannot follow a browser login redirect";
          };
        };
        authelia = {
          name = "Authelia";
          group = "Infrastructure";
          desktopIcon = "security-high.svg";
          domain = "authelia.${baseDomain}";
          port = 24140;
          proxy.authExempt = "gating the login portal would loop the redirect";
        };
      }
      // agentInstances;

      nixBuild = mkNixBuild {
        remoteBuilder = true;
        # Cap local concurrency to 2 * cores=4 inside nix-daemon's 8G cgroup
        # so parallel Chromium/Electron builds do not thrash zram; yitaishi
        # keeps maxJobs = 16 as the preferred builder.
        maxJobs = 2;
        speedFactor = 240;
      };

      containers = {
        defaultSubnet = defaultContainerSubnet;
        subnetPools = containerSubnetPools;
        cloudflared.network = {
          name = "cloudflared";
          interface = "cloudflared0";
          ipv4 = {
            cidr = cloudflaredCidr;
            gateway = "10.89.0.1";
            host = "10.89.0.2";
          };
        };
        gluetun.network = {
          name = "gluetun";
          interface = "gluetun0";
          ipv4 = {
            cidr = gluetunCidr;
            gateway = "172.19.0.1";
            host = "172.19.0.2";
          };
        };

        isolation = {
          inherit applicationSourceSubnets;
          # gluetun is deliberately absent from applicationSourceSubnets: its
          # shared namespace is admitted to host DNS only (soularr runs natively
          # on the host).
          sourceSubnets = applicationSourceSubnets ++ [
            cloudflaredCidr
            gluetunCidr
          ];
        };
      };
    };

  yixiaoqing =
    let
      tailscale = mkTailscaleIpv4 "100.69.0.3";
    in
    {
      hostName = "yixiaoqing";
      deploy = true;

      network = {
        vpn = tailscale;
        inherit tailscale;
      };

      ssh = mkSsh [ tailscale.ipv4.host ];

      nixBuild = mkNixBuild {
        remoteBuilder = false;
        maxJobs = 8;
        speedFactor = 180;
      };
    };

  yitaishi =
    let
      tailscale = mkTailscaleIpv4 "100.69.0.4";
    in
    {
      hostName = "yitaishi";
      deploy = true;

      network = {
        vpn = tailscale;
        inherit tailscale;
      };

      ssh = mkSsh [ tailscale.ipv4.host ];

      nixBuild = mkNixBuild {
        remoteBuilder = true;
        maxJobs = 16;
        speedFactor = 360;
      };

      services = {
        inherit (sharedServices) llama-cpp;
        sd-cpp = {
          domain = "sd-cpp.${baseDomain}";
          port = 11437;
        };
      };
    };

  yirukou =
    let
      tailscale = mkTailscaleIpv4 "100.69.0.1";
      wanPrimary = {
        interface = "enp7s0";
        routeMetric = 100;
      };
      wanFallback = {
        interface = "enp6s0";
        routeMetric = 200;
      };
      untrustedParent = "enp2s0";
      untrustedVlanId = 42;
      untrustedIpv6 = "fd75:c55f:6d19:2::1";
      untrustedIpv4 = "10.42.42.1";
    in
    {
      hostName = "yirukou";
      deploy = true;

      dns = {
        threads = 6; # unbound num-threads on this host
        systemNameservers = [
          "::1"
          "127.0.0.1"
        ];
        lanServers = [
          yirukouLanIpv4
          yifuwuqiLanIpv4
        ];
        lanServersV6 = [
          yirukouLanIpv6
          yifuwuqiLanIpv6
        ];
        # dns-recovery's lockout fallback. IPv4-only DoT: yirukou-edge drops WAN
        # IPv6 output.
        fallbackServers = map (ip: "${ip}#${dnsProviders.quad9.dotHost}") dnsProviders.quad9.ipv4;
      };

      network = {
        vpn = tailscale;
        inherit tailscale sinkhole;

        wan = {
          primary = wanPrimary;
          fallback = wanFallback;
        };

        lan = {
          interface = "br0";
          ports = [
            "enp5s0"
            "enp4s0"
            "enp3s0"
            "enp2s0"
          ];
          ipv6 = mkAddr yirukouLanIpv6 64 // {
            cidr = lanIpv6Cidr;
          };
          ipv4 = mkAddr yirukouLanIpv4 24 // {
            cidr = lanIpv4Cidr;
          };
          dhcp.pool = mkDhcpPool "10.42.0.100" "10.42.0.250";
        };

        untrusted = {
          parentInterface = untrustedParent;
          vlanId = untrustedVlanId;
          interface = "${untrustedParent}.${toString untrustedVlanId}";
          ipv6 = mkAddr untrustedIpv6 64 // {
            cidr = "fd75:c55f:6d19:2::/64";
          };
          ipv4 = mkAddr untrustedIpv4 24 // {
            cidr = "10.42.42.0/24";
          };
          dhcp.pool = mkDhcpPool "10.42.42.100" "10.42.42.250";
        };
      };

      gatewayFailover = {
        primary = {
          inherit (wanPrimary) interface;
          # Read from the DHCP lease.
          gateway = null;
          metric = wanPrimary.routeMetric;
        };
        fallback = {
          inherit (wanFallback) interface;
        };
        pingTargets = failoverPingTargets;
      };

      ssh = mkSsh [
        tailscale.ipv4.host
        yirukouLanIpv6
        yirukouLanIpv4
      ];

      nixBuild = mkNixBuild {
        useRemoteBuilders = false;
        remoteBuilder = false;
        maxJobs = 1;
        speedFactor = 60;
      };

      services = {
        # Machine-scrape ingress: the central host scrapes every exporter here
        # over mTLS, so no exporter port is exposed to the LAN.
        inherit (sharedServices) ingress;
        adguardhome = {
          name = "AdGuard Home";
          group = "Network";
          icon = "adguard-home.png";
          domain = "adguardhome.${baseDomain}";
          port = 3333;
          dnsPort = 53;
          dohPort = 3443;
          dnsBindHosts = [
            "::1"
            yirukouLanIpv6
            untrustedIpv6
            "127.0.0.1"
            yirukouLanIpv4
            untrustedIpv4
            tailscale.ipv4.host
          ];
        };
        # yirukou is the primary LAN resolver, so it gets a host-local L2 cap.
        # Ceiling, not a reservation: the db self-cleans via unbound's EX TTLs
        # and sits far below this (~1-15 MiB) unless a key flood outpaces
        # expiry. This box has 7.5 GiB total and also carries unbound's 128m
        # msg + 256m rrset in-memory caches and a 2 GiB tmpfs root.
        valkey = {
          inherit (sharedServices.valkey) port;
          maxMemory = "512mb";
        };
      };
    };
}
