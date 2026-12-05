{
  lib,
  config,
  ...
}:

let
  inherit (lib)
    filterAttrs
    mapAttrs'
    nameValuePair
    optionalAttrs
    optionalString
    ;

  cfg = config.yi.mtls;
  hostName = config.networking.hostName;
  monitoringLib = import ../monitoring/lib.nix;

  # Canonical list of yifuwuqi services yirukou proxies; it generates both
  # proxy hops. domain/port resolve from allAddresses.hosts.yifuwuqi.services.
  # websockets defaults to true; upstreamLan fronts a backend that cannot bind
  # loopback (container-facing, or the app has no bind option), everything
  # else is loopback. Browser auth exemptions live in auth-exemptions.nix.
  proxiedServices = {
    attic = {
      websockets = false;
    };
    authelia = { };
    bazarr = { };
    cockpit = {
      longTimeouts = true;
      noBuffering = true;
    };
    docs = {
      websockets = false;
    };
    dsh = {
      longTimeouts = true;
    };
    forgejo = {
      websockets = false;
      bodySize = "512M";
    };
    grafana = { };
    homepage = {
      upstreamLan = true;
    };
    jellyfin = {
      upstreamLan = true;
    };
    jellyseerr = {
      upstreamLan = true;
    };
    lidarr = { };
    opencode = {
      bodySize = "1G";
      longTimeouts = true;
    };
    pinepods = { };
    prowlarr = { };
    qbittorrent = { };
    radarr = { };
    readarr = { };
    searxng = {
      websockets = false;
    };
    sillytavern = {
      bodySize = "10M";
      longTimeouts = true;
    };
    slskd = { };
    sonarr = { };
    torrent-indexer = { };
  };

  extraFor = spec: ''
    ${optionalString (spec ? bodySize) "client_max_body_size ${spec.bodySize};"}
    ${optionalString (spec.longTimeouts or false) ''
      proxy_read_timeout 1d;
      proxy_send_timeout 1d;
    ''}
    ${optionalString (spec.noBuffering or false) ''
      proxy_buffering off;
      proxy_request_buffering off;
    ''}
  '';

  websockets = spec: spec.websockets or true;

  ingressUrl =
    host: "${if cfg.enable then "https" else "http"}://${monitoringLib.ingressAddress host}";

  # Forward auth for yirukou's vhosts. A gated location answers only after
  # Authelia's AuthRequest endpoint accepts the session cookie; its 401
  # carries the portal URL (with the encoded `rd`) in Location, which becomes
  # the client's 302. The subrequest crosses the same mTLS hop as proxied
  # traffic, and its Host selects the Authelia vhost on the ingress: under any
  # other Host the ingress would ask the backend itself, and a single-page
  # app's catch-all 200 would admit every request (the auth-gate contract in
  # nix/checks.nix pins both). Client Authorization headers belong to the
  # backend's protocol, so the gate judges the cookie alone.
  mkAuthGate =
    { allAddresses }:
    let
      host = allAddresses.hosts.yifuwuqi;
      endpoint = "/authelia-check";
    in
    {
      directives = ''
        satisfy all;
        auth_request ${endpoint};
        auth_request_set $authelia_redirect $upstream_http_location;
        auth_request_set $authelia_user $upstream_http_remote_user;
        error_page 401 =302 $authelia_redirect;
        proxy_set_header Remote-User $authelia_user;
      '';
      locations."= ${endpoint}" = {
        proxyPass = "${ingressUrl host}/api/authz/auth-request";
        # The recommended header set would send a second Host.
        recommendedProxySettings = false;
        extraConfig = ''
          internal;
          proxy_pass_request_body off;
          proxy_set_header Content-Length "";
          proxy_set_header Authorization "";
          proxy_set_header Host ${host.services.authelia.domain};
          proxy_set_header X-Original-Method $request_method;
          proxy_set_header X-Original-URL $scheme://$host$request_uri;
          proxy_set_header X-Forwarded-For $remote_addr;
          ${optionalString cfg.enable cfg.upstreamTls}
        '';
      };
    };

  resolve =
    services: name:
    let
      service = services.${name};
    in
    {
      inherit (service) domain;
      socket = service.socket or null;
      port = service.port or service.httpPort or null;
    };

  # nginx inherits neither the certificate nor client verification from the
  # default server sharing a listen socket, so every vhost repeats them.
  serverTls = optionalAttrs cfg.enable {
    addSSL = true;
    sslCertificate = cfg.serverCert;
    sslCertificateKey = cfg.serverKey;
  };

  # One path-prefixed location per registry exporter enabled on this host, so
  # the single ingress port serves them all. The same registry drives the
  # scrape jobs, so exporter ports live in one place. `/<name>/` maps onto the
  # exporter root, which makes the scrape path `/<name>/metrics`.
  #
  # A host that does not import the exporters module has no options at all,
  # and the ingress must still evaluate there: the DR drill imports this module
  # precisely that way.
  exporterEnabled =
    name:
    config.services.prometheus.exporters ? ${name}
    && config.services.prometheus.exporters.${name}.enable;

  mkExporterLocations =
    { allAddresses, accessConfig }:
    mapAttrs' (
      name: _:
      nameValuePair "/${name}/" {
        proxyPass = "http://127.0.0.1:${toString config.services.prometheus.exporters.${name}.port}/";
        extraConfig = accessConfig;
      }
    ) (filterAttrs (name: _: exporterEnabled name) allAddresses.monitoring.exporters);

  # The default vhost of an ingress listener. Prometheus and Vector cannot set
  # Host, so their requests land here; it carries the TLS material and the
  # machine paths, and 404s everything else.
  mkMachineVhost =
    {
      allAddresses,
      accessConfig,
      extraLocations ? { },
    }:
    let
      host = allAddresses.hosts.${hostName};
    in
    {
      default = true;
      extraConfig = optionalString cfg.enable cfg.machineVerify;
      listen = [
        {
          addr = host.network.lan.ipv4.host;
          port = host.services.ingress.port;
          ssl = cfg.enable;
        }
      ];
      locations =
        mkExporterLocations { inherit allAddresses accessConfig; }
        // extraLocations
        // {
          "/".return = 404;
        };
    }
    // serverTls;
in
{
  inherit mkMachineVhost mkAuthGate;

  # yirukou side: one vhost per domain, all upstreams to the yifuwuqi ingress
  # over mTLS. The ingress routes on the preserved Host header.
  # recommendedProxySettings (enabled in the edge module) already
  # includes the standard Host/X-Real-IP/X-Forwarded-* headers.
  mkRemoteVhosts =
    {
      allAddresses,
      authGate,
      restrictedProxyConfig,
    }:
    let
      host = allAddresses.hosts.yifuwuqi;
      exemptions = import ./auth-exemptions.nix allAddresses;
    in
    mapAttrs' (
      name: spec:
      let
        service = resolve host.services name;
        gated = !((exemptions.${service.domain} or { }) ? "/");
      in
      nameValuePair service.domain {
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;
        locations = optionalAttrs gated authGate.locations // {
          "/" = {
            proxyPass = ingressUrl host;
            proxyWebsockets = websockets spec;
            extraConfig = ''
              ${optionalString gated authGate.directives}
              ${extraFor spec}
              ${restrictedProxyConfig}
              ${optionalString cfg.enable cfg.upstreamTls}
            '';
          };
        };
      }
    ) proxiedServices;

  # yifuwuqi side: the local ingress. One listener on the LAN address, one
  # vhost per domain proxying to the loopback backend (or the LAN address for
  # the exceptions above). X-Forwarded-* and X-Real-IP set by yirukou pass
  # through via the maps in the local-ingress module. The peer's client
  # certificate is the identity; the address allowlist is defence in depth.
  mkLocalVhosts =
    { allAddresses }:
    let
      host = allAddresses.hosts.yifuwuqi;
      lan = host.network.lan.ipv4.host;
      inherit (host.services) ingress;
      gateway = allAddresses.hosts.yirukou.network.lan.ipv4.host;
      listen = [
        {
          addr = lan;
          inherit (ingress) port;
          ssl = cfg.enable;
        }
      ];
      # Machine paths answer this host (self-scraping its own LAN address) and
      # the gateway, which pushes logs and reads metrics over the same vhost.
      machineAccess = ''
        allow ${lan};
        allow ${gateway};
        deny all;
      '';
    in
    mapAttrs' (
      name: spec:
      let
        service = resolve host.services name;
        upstream = if spec.upstreamLan or false then lan else "127.0.0.1";
        upstreamAuthority =
          if service.socket != null then "unix:${service.socket}" else "${upstream}:${toString service.port}";
      in
      nameValuePair service.domain (
        {
          inherit listen;
          extraConfig = ''
            ${optionalString cfg.enable cfg.serverVerify}
            allow ${gateway};
            deny all;
          '';
          locations."/" = {
            proxyPass = "http://${upstreamAuthority}";
            proxyWebsockets = websockets spec;
            extraConfig = ''
              # proxy_set_header replaces inherited headers wholesale at
              # location level, so every location spells out the standard set.
              proxy_set_header Host $host;
              proxy_set_header X-Real-IP $forwarded_addr;
              proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
              proxy_set_header X-Forwarded-Host $forwarded_host;
              proxy_set_header X-Forwarded-Proto $forwarded_proto;
              ${extraFor spec}
            '';
          };
        }
        // serverTls
      )
    ) proxiedServices
    // {
      # Unknown Host headers land on the default vhost; the machine-scrape
      # paths and the Loki push path live there.
      "_" = mkMachineVhost {
        inherit allAddresses;
        accessConfig = machineAccess;
        extraLocations = {
          "/loki/" = {
            proxyPass = "http://127.0.0.1:${toString host.services.loki.port}/";
            extraConfig = machineAccess;
          };
          "/grafana/metrics" = {
            proxyPass = "http://unix:${host.services.grafana.socket}:/metrics";
            extraConfig = ''
              ${machineAccess}
              proxy_set_header Remote-User "";
            '';
          };
        };
      };
    };
}
