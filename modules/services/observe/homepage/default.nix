{
  config,
  allAddresses,
  lib,
  ...
}:

let
  addrs = allAddresses.hosts.${config.networking.hostName};

  layoutGroups = [
    {
      name = "Media";
      style = "row";
      columns = 3;
      icon = "mdi-play-circle";
    }
    {
      name = "Infrastructure";
      style = "row";
      columns = 4;
      icon = "mdi-server-network";
    }
    {
      name = "Arr Stack";
      style = "row";
      columns = 3;
      icon = "mdi-download-network";
    }
    {
      name = "Monitoring";
      style = "column";
      icon = "mdi-chart-timeline-variant";
    }
    {
      name = "Network";
      style = "column";
      icon = "mdi-lan";
    }
  ];

  serviceMeta = {
    adguardhome.description = "DNS & adblock";
    authelia = {
      description = "SSO & 2FA";
      healthPath = "/api/health";
    };
    bazarr.description = "Subtitles";
    cockpit = {
      description = "System console";
      icon = "cockpit-light.png";
    };
    digarr = {
      description = "Music discovery";
      healthPath = "/health";
      icon = "mdi-music-box-multiple";
    };
    docs.description = "Gang docs";
    dsh.description = "Agent workspace";
    forgejo.description = "Git forge";
    goaccess.description = "Web analytics";
    grafana.description = "Metrics & logs";
    jellyfin = {
      description = "Media streaming";
      healthPath = "/health";
    };
    jellyseerr.description = "Media requests";
    lidarr.description = "Music";
    nix-cache = {
      description = "Signed Nix cache";
      healthPath = "/nix-cache-info";
    };
    opencode.description = "AI coding agent";
    pinepods.description = "Podcasts";
    prowlarr.description = "Indexers";
    qbittorrent.description = "Torrents";
    radarr.description = "Movies";
    readarr.description = "Books";
    searxng.description = "Meta search";
    sillytavern.description = "LLM chat UI";
    slskd.description = "P2P music";
    sonarr.description = "TV shows";
    torrent-indexer.description = "Search bridge";
    webdav = {
      description = "WebDAV & files";
      healthPath = "/__dufs__/health";
      icon = "mdi-folder-network";
    };
  };

  # Probe each loopback backend independently of the public workspace pickers.
  workspaceMonitors = lib.mapAttrs (
    _: instance:
    let
      app = addrs.services.${instance.app};
    in
    instance
    // {
      inherit (app) group icon;
      name = "${app.name} (${instance.user})";
    }
  ) addrs.agentInstances;

  dashboardServices =
    addrs.services
    // workspaceMonitors
    // {
      inherit (allAddresses.hosts.yirukou.services) adguardhome;
      goaccess = {
        name = "GoAccess";
        group = "Monitoring";
        domain = "goaccess.${allAddresses.baseDomain}";
      };
    };

  # Probe local TCP backends directly so status dots reflect actual daemon
  # health instead of yifuwuqi ICMP-pinging yirukou. Services without a local
  # TCP port (Grafana's Unix socket, yirukou's AdGuard/GoAccess) probe their
  # public HTTPS route.
  monitorUrl =
    id: s:
    let
      port = s.port or s.httpPort or null;
      host = if s.proxy.upstreamLan or false then addrs.network.lan.ipv4.host else "127.0.0.1";
      path = serviceMeta.${id}.healthPath or "/";
    in
    if addrs.services ? ${id} && port != null then
      "http://${host}:${toString port}${path}"
    else
      "https://${s.domain}";
in
{
  imports = [ ./theme.nix ];

  config = lib.mkIf config.services.homepage-dashboard.enable {
    services.homepage-dashboard = {
      listenPort = addrs.services.homepage.port;
      allowedHosts = addrs.services.homepage.domain;

      settings = {
        title = "The Dashboard";
        # List form preserves exact section order instead of Nix attrset sorting.
        layout = map (g: {
          ${g.name} = removeAttrs g [ "name" ];
        }) layoutGroups;
      };

      widgets = [
        {
          resources = {
            cpu = true;
            memory = true;
            disk = "/";
            uptime = true;
          };
        }
        {
          search = {
            provider = "custom";
            url = "https://${addrs.services.searxng.domain}/search?q=";
            target = "_blank";
          };
        }
        {
          datetime = {
            text_size = "sm";
            format = {
              dateStyle = "medium";
              timeStyle = "short";
            };
          };
        }
      ];

      services = map (g: {
        ${g.name} = lib.mapAttrsToList (
          id: s:
          let
            meta = serviceMeta.${id} or { };
          in
          {
            ${s.name} = {
              icon = meta.icon or s.icon or "${id}.png";
              href = "https://${s.domain}";
              siteMonitor = monitorUrl id s;
            }
            // lib.optionalAttrs (meta ? description) { inherit (meta) description; };
          }
        ) (lib.filterAttrs (_: s: (s.group or null) == g.name) dashboardServices);
      }) layoutGroups;
    };
  };
}
