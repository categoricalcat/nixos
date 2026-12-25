args@{ lib, ... }:
if !(args ? self) then
  { }
else
  let
    inherit (args)
      self
      addresses
      contract
      contractIssues
      lines
      ;
    edgeConfig = self.nixosConfigurations.yirukou.config;
    edgeVhosts = edgeConfig.services.nginx.virtualHosts;
    served =
      loc:
      loc.proxyPass != null
      || loc.root != null
      || loc.alias != null
      || loc.tryFiles != null
      || lib.hasInfix "proxy_pass" loc.extraConfig;
    # Only subrequests reach an internal location; a client gets 404.
    internal = loc: lib.elem "internal;" (lines loc.extraConfig);
    onMtlsListener =
      vhost: builtins.any (l: l.port == addresses.hosts.yirukou.services.ingress.port) vhost.listen;
    allowDeny = text: lib.filter (l: lib.hasPrefix "allow " l || lib.hasPrefix "deny " l) (lines text);
  in
  {
    # --- proxy-allowlist -------------------------------------------------------
    # Every proxying/file-serving vhost/location enforces restrictedProxyConfig;
    # static `return` test and redirect locations and internal subrequest
    # targets are exempt. The mTLS machine listener is exempt as a whole: its
    # gate is the client certificate, and its location allowlist names the
    # scraper instead of the LAN. DDR has its own DNS-only client scope.
    proxyAllowlist =
      let
        violating = lib.concatMap (
          vname:
          let
            vhost = edgeVhosts.${vname};
            expected =
              map (cidr: "allow ${cidr};") (
                if vname == "_doh-ddr" then addresses.ddrDohTrustedCidrs else addresses.proxyTrustedCidrs
              )
              ++ [ "deny all;" ];
          in
          if onMtlsListener vhost then
            [ ]
          else
            lib.optional (vhost.root != null && allowDeny vhost.extraConfig != expected) "${vname} (vhost root)"
            ++ lib.concatMap (
              lname:
              let
                loc = vhost.locations.${lname};
              in
              lib.optional (
                served loc && !internal loc && allowDeny loc.extraConfig != expected
              ) "${vname}/${lname}"
            ) (lib.attrNames vhost.locations)
        ) (lib.attrNames edgeVhosts);
      in
      contract "proxy-allowlist" "yirukou" (
        violating == [ ]
      ) "locations whose allow/deny sequence does not match the registry policy: ${toString violating}";

    ddrDoh =
      let
        host = addresses.hosts.yirukou;
        inherit (host.services) adguardhome;
        vhost = edgeVhosts._doh-ddr or { };
        settings = edgeConfig.services.adguardhome.settings;
        loopback = "127.0.0.1:${toString adguardhome.port}";
        routes = settings.http.doh.routes or [ ];
      in
      contractIssues "ddr-doh" "yirukou" (
        lib.optional (
          (settings.http.address or null) != loopback || !(settings.http.doh.insecure_enabled or false)
        ) "AdGuard must serve proxied DoH on its loopback web listener"
        ++ lib.optional (
          !(settings.tls.enabled or false)
          || !(settings.dns.handle_ddr or false)
          || (settings.tls.port_https or null) != adguardhome.dohPort
          || (settings.tls.server_name or null) != (vhost.serverName or null)
          || (vhost.serverName or null) != "dns.${addresses.baseDomain}"
        ) "AdGuard must advertise the DNS name and port of the DDR listener"
        ++ lib.optional (
          !lib.all (route: lib.elem route routes) [
            "GET /dns-query"
            "POST /dns-query"
          ]
        ) "AdGuard must serve both GET and POST on /dns-query"
        ++ lib.optional (
          !(vhost.onlySSL or false)
          || !(vhost.http2 or false)
          || (vhost.useACMEHost or null) != addresses.baseDomain
          ||
            map (listener: { inherit (listener) addr port ssl; }) (vhost.listen or [ ]) != [
              {
                addr = host.network.lan.ipv4.host;
                port = adguardhome.dohPort;
                ssl = true;
              }
            ]
        ) "nginx must serve HTTP/2 with TLS only on the DDR LAN socket"
        ++ lib.optional (
          (vhost.root or null) != null
          ||
            lib.attrNames (vhost.locations or { }) != [
              "/"
              "= /dns-query"
            ]
          || (vhost.locations."/".return or null) != 404
          || (vhost.locations."= /dns-query".proxyPass or null) != "http://${loopback}/dns-query"
        ) "nginx must proxy only /dns-query on the DDR listener"
      );

    ingressAllowlist =
      let
        inherit (addresses.hosts.yifuwuqi.services.ingress) port;
        expected = [
          "allow ${addresses.hosts.yirukou.network.lan.ipv4.host};"
          "deny all;"
        ];
      in
      contractIssues "ingress-allowlist" "yifuwuqi" (
        lib.concatLists (
          lib.mapAttrsToList (
            vname: vhost:
            if vname == "_" || !lib.any (listener: listener.port == port) vhost.listen then
              [ ]
            else
              lib.optional (
                allowDeny vhost.extraConfig != expected
              ) "${vname} lacks the gateway-only server allowlist"
              ++ lib.concatLists (
                lib.mapAttrsToList (
                  lname: loc:
                  lib.optional (allowDeny loc.extraConfig != [ ]) "${vname}/${lname} overrides the server allowlist"
                ) vhost.locations
              )
          ) self.nixosConfigurations.yifuwuqi.config.services.nginx.virtualHosts
        )
      );

    # --- auth-gate -------------------------------------------------------------
    # Every served yirukou location answers only after Authelia, except the
    # named exemptions (machine clients, native apps, the portal).
    # A gate's auth_request target must be an internal location asking the
    # AuthRequest endpoint under the Authelia Host: any other target lets a
    # backend's catch-all 200 admit every request.
    authGate =
      let
        ingress = addresses.hosts.yifuwuqi;
        # Exemption reasons live on the registry records (`proxy.authExempt`);
        # the two DoH listeners are hand-written edge vhosts outside app
        # registration, so their cases are pinned here.
        dohReason = "DNS-over-HTTPS clients do not use browser sessions";
        exempt =
          lib.mapAttrs' (_: s: lib.nameValuePair s.domain { "/" = s.proxy.authExempt; }) (
            lib.filterAttrs (_: s: s ? proxy && s.proxy ? authExempt) ingress.services
          )
          // {
            "dns.${addresses.baseDomain}"."/dns-query" = dohReason;
            "_doh-ddr"."= /dns-query" = dohReason;
          };
        expectedUpstream = "${
          if edgeConfig.yi.mtls.enable then "https" else "http"
        }://${ingress.network.lan.ipv4.host}:${toString ingress.services.ingress.port}/api/authz/auth-request";
        # Only the single-line directives the generator emits, not arbitrary nginx snippets.
        directives =
          text:
          lib.concatMap (
            line:
            let
              match = builtins.match "([^#;]+);[[:blank:]]*(#.*)?" line;
            in
            lib.optional (match != null) (
              lib.concatStringsSep " " (
                lib.filter (part: builtins.isString part && part != "") (
                  builtins.split "[[:blank:]]+" (builtins.head match)
                )
              )
            )
          ) (lib.splitString "\n" text);
        endpointValid =
          vhost: target:
          let
            loc = vhost.locations."= ${target}" or null;
          in
          loc != null
          && lib.elem "internal" (directives loc.extraConfig)
          && loc.proxyPass == expectedUpstream
          && !loc.recommendedProxySettings
          && lib.elem "proxy_set_header Host ${ingress.services.authelia.domain}" (
            directives loc.extraConfig
          );
        locationIssues =
          vname: vhost: lname:
          let
            loc = vhost.locations.${lname};
            label = "${vname}/${lname}";
            configLines = directives loc.extraConfig;
            gates = lib.filter (lib.hasPrefix "auth_request ") configLines;
          in
          if !served loc || internal loc then
            [ ]
          else if (exempt.${vname} or { }) ? ${lname} then
            lib.optional (
              gates != [ ] || lib.any (lib.hasPrefix "auth_request ") (directives vhost.extraConfig)
            ) "${label} is exempt but gated"
          else if gates == [ ] || gates == [ "auth_request off" ] then
            [ "${label} is ungated" ]
          else
            lib.optional (
              lib.length gates != 1
              || !endpointValid vhost (lib.removePrefix "auth_request " (builtins.head gates))
            ) "${label} has an invalid Authelia gate"
            ++ lib.optional (
              lib.filter (lib.hasPrefix "satisfy ") configLines != [ "satisfy all" ]
            ) "${label} must require both gates with satisfy all"
            ++ lib.concatLists (
              lib.mapAttrsToList
                (directive: issue: lib.optional (!lib.elem directive configLines) "${label} ${issue}")
                {
                  "auth_request_set $authelia_user $upstream_http_remote_user" =
                    "does not capture the Authelia identity";
                  "proxy_set_header Remote-User $authelia_user" = "drops the identity header";
                  "auth_request_set $authelia_redirect $upstream_http_location" = "does not capture the login URL";
                  "error_page 401 =302 $authelia_redirect" = "does not redirect unauthenticated requests";
                }
            );
        violating = lib.concatMap (
          vname:
          let
            vhost = edgeVhosts.${vname};
          in
          if onMtlsListener vhost then
            [ ]
          else
            lib.optional (vhost.root != null) "${vname} serves a vhost root outside any gated location"
            ++ lib.concatMap (locationIssues vname vhost) (lib.attrNames vhost.locations)
        ) (lib.attrNames edgeVhosts);
        stale = lib.concatLists (
          lib.mapAttrsToList (
            vname: locations:
            lib.concatMap (
              lname:
              let
                vhost = edgeVhosts.${vname} or null;
                loc = if vhost == null then null else vhost.locations.${lname} or null;
              in
              lib.optional (
                loc == null || onMtlsListener vhost || !served loc || internal loc
              ) "exemption ${vname}/${lname} matches no served edge location"
            ) (lib.attrNames locations)
          ) exempt
        );
      in
      contractIssues "auth-gate" "yirukou" (violating ++ stale);

    # --- edge-proxy-headers ----------------------------------------------------
    # edge.nix disables recommendedProxySettings at http{} scope so internal
    # /authelia-check and static gated locations do not redefine parent headers;
    # every other proxied edge location must opt back in individually.
    edgeProxyHeaders =
      let
        missing = lib.concatMap (
          vname:
          let
            vhost = edgeVhosts.${vname};
          in
          if onMtlsListener vhost then
            [ ]
          else
            lib.concatMap (
              lname:
              let
                loc = vhost.locations.${lname};
              in
              lib.optional (
                loc.proxyPass != null && !internal loc && !loc.recommendedProxySettings
              ) "${vname}/${lname}"
            ) (lib.attrNames vhost.locations)
        ) (lib.attrNames edgeVhosts);
      in
      contractIssues "edge-proxy-headers" "yirukou" missing;

    # --- vhost-naming ----------------------------------------------------------
    # A service's hostname is its registry key, `<key>.<baseDomain>`: the gate,
    # its exemptions and every client URI key off that one name.
    vhostNaming = contractIssues "vhost-naming" "registry" (
      lib.concatLists (
        lib.mapAttrsToList (
          host: h:
          lib.mapAttrsToList (key: s: "${host}.${key} is ${s.domain}") (
            lib.filterAttrs (key: s: s ? domain && s.domain != "${key}.${addresses.baseDomain}") (
              h.services or { }
            )
          )
        ) addresses.hosts
      )
    );
  }
