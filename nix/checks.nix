# Config contracts and repo checks.
#
# Contracts are pure-evaluation security invariants over the declared
# configuration (`self.nixosConfigurations`): they assert current policy,
# never aspiration. Failures throw `contract <name> failed for <host>: <why>`
# at evaluation time, so `nix flake check --no-build` and CI fail early
# without building.
{
  self,
  inputs,
  lib,
  ...
}:
let
  addresses = import ../modules/addresses.nix;

  contract =
    name: host: cond: why:
    if cond then
      "contract ${name} passed for ${host}"
    else
      throw "contract ${name} failed for ${host}: ${why}";
  contractIssues =
    name: host: issues:
    contract name host (issues == [ ]) (lib.concatStringsSep "; " issues);

  # Generated configs indent with spaces only.
  lines = text: map (l: lib.concatStrings (lib.match " *(.*)" l)) (lib.splitString "\n" text);

  # Lines of the `Match User <user>` sshd_config block until the next Match (or EOF).
  matchBlock =
    user: text:
    (lib.foldl'
      (
        acc: l:
        if acc.state == "done" then
          acc
        else if acc.state == "in" then
          if lib.hasPrefix "Match " l then
            acc // { state = "done"; }
          else
            acc // { result = acc.result ++ [ l ]; }
        else if l == "Match User ${user}" then
          {
            state = "in";
            result = [ l ];
          }
        else
          acc
      )
      {
        state = "before";
        result = [ ];
      }
      (lines text)
    ).result;

  # --- fleet-baseline --------------------------------------------------------
  fleetBaseline = lib.mapAttrsToList (
    name: cfg:
    contract "fleet-baseline" name (
      !cfg.config.security.sudo.enable
    ) "security.sudo.enable must be false"
  ) self.nixosConfigurations;

  # --- sshd-hardening --------------------------------------------------------
  # LAN `Match Address` password block is policy, not drift.
  gateHosts = lib.filter (
    n: lib.hasInfix "Match User ai" self.nixosConfigurations.${n}.config.services.openssh.extraConfig
  ) (lib.attrNames self.nixosConfigurations);

  authOff = [
    "AuthenticationMethods publickey"
    "PasswordAuthentication no"
    "KbdInteractiveAuthentication no"
    "X11Forwarding no"
    "AllowTcpForwarding no"
    "AllowAgentForwarding no"
    "AllowStreamLocalForwarding no"
    "PermitTTY no"
  ];

  sshdHardening = lib.map (
    name:
    let
      cfg = self.nixosConfigurations.${name}.config.services.openssh;
      ai = matchBlock "ai" cfg.extraConfig;
      nb = matchBlock "nix-builder" cfg.extraConfig;
      issues =
        lib.optional (
          cfg.settings.PasswordAuthentication || cfg.settings.KbdInteractiveAuthentication
        ) "default settings must keep both password paths off"
        ++ lib.optional (ai == [ ]) "Match User ai block missing"
        ++ lib.optional (
          ai != [ ] && !lib.all (l: lib.elem l ai) authOff
        ) "ai block missing hardening lines"
        ++ lib.optional (
          ai != [ ] && !lib.any (l: lib.match "ForceCommand /nix/store/[a-z0-9]+-ai-gate" l != null) ai
        ) "ai block must ForceCommand the ai-gate wrapper"
        ++ lib.optional (nb == [ ]) "Match User nix-builder block missing"
        ++ lib.optional (
          nb != [ ] && !lib.all (l: lib.elem l nb) (authOff ++ [ "PermitOpen none" ])
        ) "nix-builder block missing hardening lines"
        ++ lib.optional (
          nb != [ ] && !lib.elem "ForceCommand nix-daemon --stdio" nb
        ) "nix-builder must ForceCommand nix-daemon --stdio";
    in
    contractIssues "sshd-hardening" name issues
  ) gateHosts;

  # Every registry host runs the gate; yichuang is unregistered and carries none.
  gateCoverage =
    let
      expected = lib.attrNames addresses.hosts;
    in
    contract "sshd-gate-coverage" "fleet" (
      gateHosts == expected
    ) "hosts running the ai gate ${toString gateHosts} != registry hosts ${toString expected}";

  # --- PQ crypto contracts (plan Stage 7) -----------------------------------
  # Independent policy predicates: every expectation below is a literal,
  # never a value imported from modules/services/ssh/crypto.nix or the mtls
  # SSOT — the contract must catch those drifting, not inherit them.
  pqKex = k: lib.match "^(mlkem768|sntrup761)[a-z0-9@.-]*$" k != null;
  pqCipher = c: c == "chacha20-poly1305@openssh.com" || c == "aes256-gcm@openssh.com";
  csvAfter =
    key: text:
    lib.concatMap (
      l:
      if lib.hasPrefix "${key} " l then
        lib.splitString "," (lib.concatStrings (lib.match " *[^ ]+ (.*)" l))
      else
        [ ]
    ) (lines text);

  # Every "PasswordAuthentication yes"/"KbdInteractiveAuthentication yes" in a
  # rendered sshd extraConfig must sit inside a `Match Address` block, and at
  # least one such block must exist (the documented LAN exception).
  yesOutsideMatchAddress =
    text:
    let
      pairs =
        lib.foldl'
          (
            acc: l:
            if lib.hasPrefix "Match " l then
              acc // { cur = l; }
            else if l == "PasswordAuthentication yes" || l == "KbdInteractiveAuthentication yes" then
              acc
              // {
                pairs = acc.pairs ++ [
                  {
                    line = l;
                    match = acc.cur;
                  }
                ];
              }
            else
              acc
          )
          {
            cur = "";
            pairs = [ ];
          }
          (lines text);
    in
    pairs.pairs;
  sshHosts = lib.filter (n: self.nixosConfigurations.${n}.config.services.openssh.enable) (
    lib.attrNames self.nixosConfigurations
  );

  cryptoSsh = lib.map (
    name:
    let
      o = self.nixosConfigurations.${name}.config.services.openssh;
      client = self.nixosConfigurations.${name}.config.programs.ssh.extraConfig;
      clientKex = csvAfter "KexAlgorithms" client;
      clientCiphers = csvAfter "Ciphers" client;
      yeses = yesOutsideMatchAddress o.extraConfig;
      issues =
        lib.optional (o.settings.KexAlgorithms == [ ]) "sshd KexAlgorithms unset"
        ++ lib.optional (!lib.all pqKex o.settings.KexAlgorithms) "sshd KexAlgorithms not all PQ hybrids"
        ++ lib.optional (clientKex == [ ]) "client KexAlgorithms unset"
        ++ lib.optional (!lib.all pqKex clientKex) "client KexAlgorithms not all PQ hybrids"
        ++ lib.optional (!lib.all pqCipher o.settings.Ciphers) "sshd Ciphers outside the 256-bit allowlist"
        ++ lib.optional (!lib.all pqCipher clientCiphers) "client Ciphers outside the 256-bit allowlist"
        ++ lib.optional (o.settings.Compression != "no") "sshd Compression must be off"
        ++ lib.optional (
          o.settings.PasswordAuthentication || o.settings.KbdInteractiveAuthentication
        ) "global password paths must be off"
        ++ lib.optional (lib.any (
          p: !lib.hasPrefix "Match Address" p.match
        ) yeses) "password yes outside a Match Address block"
        ++ lib.optional (
          !lib.any (p: lib.hasPrefix "Match Address" p.match && p.line == "PasswordAuthentication yes") yeses
        ) "LAN Match Address password exception missing";
    in
    contractIssues "crypto-ssh" name issues
  ) sshHosts;

  # :24120 ingress TLSv1.3-only + PQ groups; edge ACME P-384; upstream hop
  # pinned; cloudflared PQ tunnel.
  cryptoTls =
    let
      yirukou = self.nixosConfigurations.yirukou.config;
      yifuwuqi = self.nixosConfigurations.yifuwuqi.config;
      up = yirukou.yi.mtls.upstreamTls;
      groupsLine = ''ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768";'';
      suitesLine = ''ssl_conf_command Ciphersuites "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";'';
      upGroupsLine = ''proxy_ssl_conf_command Groups "SecP384r1MLKEM1024:X25519MLKEM768";'';
      upSuitesLine = ''proxy_ssl_conf_command Ciphersuites "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256";'';
      cfHosts = lib.filter (
        n: self.nixosConfigurations.${n}.config.services.cloudflared.enable or false
      ) (lib.attrNames self.nixosConfigurations);
      cfIssues = lib.concatMap (
        n:
        let
          env = self.nixosConfigurations.${n}.config.systemd.services.cloudflared.environment or { };
        in
        lib.optional (
          env.TUNNEL_POST_QUANTUM or "" != "true"
        ) "cloudflared must set TUNNEL_POST_QUANTUM=true"
      ) cfHosts;
      ingressIssues =
        lib.optional (yifuwuqi.services.nginx.sslProtocols != "TLSv1.3") "ingress must be TLSv1.3-only"
        ++ lib.optional (
          !lib.hasInfix groupsLine yifuwuqi.services.nginx.appendHttpConfig
        ) "ingress missing PQ Groups"
        ++ lib.optional (
          !lib.hasInfix suitesLine yifuwuqi.services.nginx.appendHttpConfig
        ) "ingress missing 256-bit Ciphersuites";
      edgeIssues =
        lib.optional (!lib.hasInfix "proxy_ssl_protocols TLSv1.3;" up) "upstream hop not TLSv1.3-only"
        ++ lib.optional (!lib.hasInfix upGroupsLine up) "upstream hop missing PQ Groups"
        ++ lib.optional (!lib.hasInfix upSuitesLine up) "upstream hop missing 256-bit Ciphersuites"
        ++ lib.optional (
          yirukou.security.acme.certs."aset.love".keyType != "ec384"
        ) "edge ACME leaf must be ec384";
    in
    [
      (contractIssues "crypto-tls" "yifuwuqi" ingressIssues)
      (contractIssues "crypto-tls" "yirukou" edgeIssues)
      (contractIssues "crypto-tls" "cloudflared" cfIssues)
    ];

  # SMB3_11 with mandatory 256-bit encryption server-side, sealed cifs mounts.
  cryptoLan =
    let
      sambaSettings = self.nixosConfigurations.yifuwuqi.config.services.samba.settings.global or { };
      algs =
        let
          raw = sambaSettings."server smb3 encryption algorithms" or "";
        in
        if raw == "" then [ ] else lib.splitString "," raw;
      serverIssues =
        lib.optional (
          sambaSettings."server min protocol" or "" != "SMB3_11"
        ) "server min protocol must be SMB3_11"
        ++ lib.optional (
          sambaSettings."server smb encrypt" or "" != "required"
        ) "smb encrypt must be required"
        ++ lib.optional (
          algs == [ ] || !lib.all (a: lib.match "AES-256-[A-Z]+" (lib.trim a) != null) algs
        ) "smb3 encryption algorithms must all be AES-256";
      mountIssues = lib.concatMap (
        name:
        let
          fs = self.nixosConfigurations.${name}.config.fileSystems;
        in
        lib.concatMap (
          mnt:
          let
            e = fs.${mnt};
          in
          lib.optional (e.fsType == "cifs" && !lib.elem "seal" e.options) "${mnt} cifs mount missing seal"
        ) (lib.attrNames fs)
      ) (lib.attrNames self.nixosConfigurations);
    in
    [
      (contractIssues "crypto-lan" "yifuwuqi" serverIssues)
      (contractIssues "crypto-lan" "cifs-clients" mountIssues)
    ];

  # SOPS decrypts with the PQ age key alone on every host, yichuang included.
  cryptoSops = lib.map (
    name:
    let
      sops = self.nixosConfigurations.${name}.config.sops;
      issues =
        lib.optional (sops.age.keyFile == null) "age keyFile must be set"
        ++ lib.optional (sops.age.sshKeyPaths != [ ]) "age sshKeyPaths must be empty";
    in
    contractIssues "crypto-sops" name issues
  ) (lib.attrNames self.nixosConfigurations);

  # --- yirukou vhost predicates (proxy-allowlist, auth-gate) ------------------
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

  # --- edge-no-tcp -----------------------------------------------------------
  # yirukou keeps filterForward on, opens no global TCP or port ranges (only
  # Tailscale's UDP port globally), and opens no ports on the WAN interfaces.
  edgeNoTcp =
    let
      cfg = self.nixosConfigurations.yirukou.config;
      fw = cfg.networking.firewall;
      wan = addresses.hosts.yirukou.network.wan;
      issues =
        lib.optional (!fw.filterForward) "filterForward!=true"
        ++ lib.optional (fw.allowedTCPPorts != [ ]) "global TCP ports (${toString fw.allowedTCPPorts})"
        ++ lib.optional (fw.allowedTCPPortRanges != [ ]) "global TCP port ranges"
        ++ lib.optional (fw.allowedUDPPortRanges != [ ]) "global UDP port ranges"
        ++ lib.optional (lib.any (
          p: p != cfg.services.tailscale.port
        ) fw.allowedUDPPorts) "global UDP ports beyond tailscale (${toString fw.allowedUDPPorts})"
        ++
          lib.concatMap
            (
              i:
              if !(fw.interfaces ? ${i}) then
                [ "${i} undeclared" ]
              else
                let
                  f = fw.interfaces.${i};
                in
                lib.optional (
                  f.allowedTCPPorts != [ ]
                  || f.allowedTCPPortRanges != [ ]
                  || f.allowedUDPPortRanges != [ ]
                  || f.allowedUDPPorts != [ ]
                ) i
            )
            [
              wan.primary.interface
              wan.fallback.interface
            ];
    in
    contractIssues "edge-no-tcp" "yirukou" issues;

  # --- container-identity -----------------------------------------------------
  # Container identity policy: one principal per ID. Every declared container
  # either runs as a numeric identity (user uid:gid or PUID/PGID) pinned in
  # 330-399 on a declared account and group, unique per container, or records
  # why its host-root processes are allowed (rootReason; dual-process images
  # like s6-overlay may carry both). playit pins 347; new container accounts continue from 348;
  # the block sits below the dynamic allocator (400-999) and cannot collide.
  containerIdentity =
    let
      parseIdentity = import ../modules/virtualisation/container-identity.nix { inherit lib; };
    in
    lib.map (
      host:
      let
        cfg = self.nixosConfigurations.${host}.config;
        containers = cfg.virtualisation.oci-containers.containers;
        pinnedUids = lib.pipe cfg.users.users [
          (lib.filterAttrs (_: u: u.uid != null && u.uid >= 330 && u.uid <= 399))
          (lib.mapAttrsToList (_: u: u.uid))
        ];
        pinnedGids = lib.pipe cfg.users.groups [
          (lib.filterAttrs (_: g: g.gid != null && g.gid >= 330 && g.gid <= 399))
          (lib.mapAttrsToList (_: g: g.gid))
        ];
        identities = lib.mapAttrs (_: parseIdentity) containers;
        perContainerIssues =
          name: id:
          let
            hasId = id.uid != null && id.gid != null;
            partialId = (id.uid != null) != (id.gid != null);
          in
          lib.optional partialId "${name}: partial numeric identity (uid=${toString id.uid}, gid=${toString id.gid})"
          ++ lib.optional (
            !partialId && !hasId && id.rootReason == null
          ) "${name}: no numeric user/PUID/PGID and no rootReason"
          ++ lib.optionals hasId (
            lib.optional (
              !lib.elem id.uid pinnedUids
            ) "${name}: uid ${toString id.uid} is not a pinned account uid in 330-399"
            ++ lib.optional (
              !lib.elem id.gid pinnedGids
            ) "${name}: gid ${toString id.gid} is not a pinned group gid in 330-399"
          );
        duplicateUids = lib.filterAttrs (_: names: lib.length names > 1) (
          lib.groupBy (name: toString identities.${name}.uid) (
            lib.filter (name: identities.${name}.uid != null) (lib.attrNames identities)
          )
        );
        dupIssues = lib.mapAttrsToList (
          uid: names: "uid ${uid} shared by containers: ${lib.concatStringsSep ", " names}"
        ) duplicateUids;
      in
      contractIssues "container-identity" host (
        lib.concatLists (lib.mapAttrsToList perContainerIssues identities) ++ dupIssues
      )
    ) (lib.attrNames self.nixosConfigurations);

  # --- hardening-baseline -----------------------------------------------------
  # Custom long-running units (inventory in modules/hardening.nix) either
  # satisfy every baseline key (scalars equal it, so a stricter scalar is still
  # flagged; RestrictAddressFamilies may be a subset; SystemCallFilter may only
  # append `~` deny groups), carry `minus` with the exact keys they drop/weaken,
  # or are exempt with a reason.
  # Upstream-hardened units are deliberately outside the inventory: this
  # contract guards our attrset spreads, not upstream hardening.
  hardeningBaseline =
    let
      hardening = import ../modules/hardening.nix;
      inherit (hardening) baseline;
      baselineKeys = lib.attrNames baseline;
      satisfies =
        sc: k:
        let
          b = baseline.${k};
          v = sc.${k};
        in
        builtins.hasAttr k sc
        && (
          v == b
          || (k == "RestrictAddressFamilies" && builtins.isList v && lib.all (af: lib.elem af b) v)
          || (
            k == "SystemCallFilter"
            && builtins.isList v
            && lib.take (lib.length b) v == b
            && lib.all (lib.hasPrefix "~") (lib.drop (lib.length b) v)
          )
        );
      unitIssues =
        cfg: unit: spec:
        if !builtins.hasAttr unit cfg.systemd.services then
          [ "${unit}: inventoried but not defined on this host" ]
        else if spec ? exempt then
          [ ]
        else
          let
            sc = cfg.systemd.services.${unit}.serviceConfig;
            minus = spec.minus or [ ];
            unknown = lib.filter (k: !builtins.hasAttr k baseline) minus;
            stale = lib.filter (k: builtins.hasAttr k baseline && satisfies sc k) minus;
            violated = lib.filter (k: !satisfies sc k) (lib.subtractLists minus baselineKeys);
          in
          lib.optional (unknown != [ ]) "${unit}: unknown minus keys ${toString unknown}"
          ++ lib.optional (stale != [ ]) "${unit}: minus keys already satisfy baseline ${toString stale}"
          ++ lib.optional (violated != [ ]) "${unit}: missing or weakened baseline keys ${toString violated}";
      hostIssues =
        host:
        let
          cfg = self.nixosConfigurations.${host}.config;
        in
        lib.concatLists (lib.mapAttrsToList (unitIssues cfg) hardening.units.${host});
    in
    lib.map (host: contractIssues "hardening-baseline" host (hostIssues host)) (
      lib.attrNames hardening.units
    );

  # --- resolver-path ---------------------------------------------------------
  # yifuwuqi keeps exactly one resolver path (eno1 -> yirukou's DoT listener),
  # and that path is encrypted. Nothing generates these settings: they are
  # hand-written per host, and dropping any one of them silently adds a
  # plaintext path rather than breaking anything, which is the case a runtime
  # check cannot see. A DHCP-backed link is the future-facing half: a new
  # interface with DHCP on inherits the lease's DNS unless it refuses it.
  resolverPath =
    let
      cfg = self.nixosConfigurations.yifuwuqi.config;
      networks = cfg.systemd.network.networks;
      # A DHCP-backed link that accepts the lease's DNS is a plaintext resolver
      # path that no `DNS=` inspection would reveal.
      leaseDnsLinks = lib.attrNames (
        lib.filterAttrs (
          _: n: ((n.networkConfig or { }).DHCP or "no") != "no" && ((n.dhcpV4Config or { }).UseDNS or false)
        ) networks
      );
      carriesServers = lib.filterAttrs (_: n: ((n.networkConfig or { }).DNS or [ ]) != [ ]) networks;
      # `DNSOverTLS = "yes"` is the strict profile: no plaintext fallback. The
      # name after `#` is what makes the certificate checkable at all.
      plainLinks = lib.attrNames (
        lib.filterAttrs (_: n: ((n.networkConfig or { }).DNSOverTLS or "no") != "yes") carriesServers
      );
      unnamedUpstreams = lib.concatMap (
        n: lib.filter (s: !lib.hasInfix "#" s) ((networks.${n}.networkConfig or { }).DNS or [ ])
      ) (lib.attrNames carriesServers);
    in
    contractIssues "resolver-path" "yifuwuqi" (
      lib.optional (leaseDnsLinks != [ ]) "DHCP links accept the lease DNS: ${toString leaseDnsLinks}"
      ++ lib.optional cfg.yi.tailscale.acceptDns "yi.tailscale.acceptDns is true, so tailscaled adds a MagicDNS link"
      ++ lib.optional (
        (((cfg.services.resolved.settings or { }).Resolve or { }).FallbackDNS or null) != [ ]
      ) "FallbackDNS is not empty, so a lost eno1 falls back to the compiled-in public list"
      ++ lib.optional (
        plainLinks != [ ]
      ) "links carry DNS servers without DNSOverTLS = yes: ${toString plainLinks}"
      ++
        lib.optional (unnamedUpstreams != [ ])
          "upstreams have no #server-name, so their certificate is unverifiable: ${toString unnamedUpstreams}"
    );

  # --- listener-exposure -----------------------------------------------------
  # The closed disposition list of the "Interface-Level Listener Exceptions"
  # policy (docs/src/networking/sysctl-firewall.md): every port a host opens
  # must be here with the reason it is not an nginx vhost, and every row here
  # must still match a declared port. The table is deliberately hand-written,
  # not derived: deriving it would restate the config and notice nothing, while
  # a closed list makes a new port fail until someone records its disposition.
  #
  # A port list on an interface in `trustedInterfaces` is always a finding:
  # nixpkgs' input chain accepts the whole interface before `input-allow` is
  # consulted, so the list reads as a scope and enforces nothing.
  listenerExceptions = {
    yifuwuqi = {
      tcp = {
        "53" = "systemd-resolved stub: LAN, tailnet and container DNS";
        "139" = "Samba NetBIOS session, no HTTP shape";
        "445" = "Samba SMB, no HTTP shape";
        "3000" = "workd dev server: recorded exception, declines to bind loopback";
        "6006" = "workd dev server: recorded exception, declines to bind loopback";
        "24212" = "OpenSSH, the recovery lane independent of nginx";
      };
      udp = {
        "53" = "systemd-resolved stub";
        "137" = "NetBIOS name service, no HTTP shape";
        "138" = "NetBIOS datagram service, no HTTP shape";
      };
    };
    yirukou = {
      tcp = {
        "53" = "AdGuard Home: the LAN, VLAN 42 and tailnet resolver";
        "80" = "nginx: the port-80 redirect and hairpin clients";
        "443" = "nginx: the gate itself and the public vhosts";
        "853" = "AdGuard DoT/DoQ: DDR advertises it, and it is the resolver hop";
        "3443" = "nginx DNS-only endpoint: AdGuard advertises this exact port via DDR";
        "24212" = "OpenSSH, the recovery lane independent of nginx";
      };
      udp = {
        "53" = "AdGuard Home";
        "67" = "Kea DHCPv4 server";
        "853" = "AdGuard DoQ: DDR advertises it";
      };
    };
    yitaishi = { };
    yixiaoqing = { };
  };

  listenerExposure = lib.map (
    host:
    let
      fw = self.nixosConfigurations.${host}.config.networking.firewall;
      exceptions = listenerExceptions.${host} or { };
      declared =
        proto:
        map toString (
          lib.unique (
            lib.concatMap (
              iface:
              (fw.interfaces.${iface}."allowed${proto}" or [ ])
              ++ (fw.interfaces.${iface}."allowed${proto}Ranges" or [ ])
            ) (lib.attrNames fw.interfaces)
          )
        );
      # `TCPPorts` is the firewall option suffix; `tcp` is the table key.
      protoIssues =
        key: suffix:
        let
          listed = declared suffix;
          allowed = exceptions.${key} or { };
          unlisted = lib.filter (p: !(allowed ? ${p})) listed;
          # An exception that no port list carries any more is a stale row: the
          # disposition changed and the table was not updated with it.
          staleRows = lib.filter (p: !lib.elem p listed) (lib.attrNames allowed);
        in
        lib.optional (unlisted != [ ]) "${suffix} with no exception: ${toString unlisted}"
        ++ lib.optional (staleRows != [ ]) "${suffix} exceptions matching no port: ${toString staleRows}";
      trustedWithPorts = lib.filter (iface: fw.interfaces.${iface} or { } != { }) fw.trustedInterfaces;
    in
    contractIssues "listener-exposure" host (
      protoIssues "tcp" "TCPPorts"
      ++ protoIssues "udp" "UDPPorts"
      ++ lib.optional (
        trustedWithPorts != [ ]
      ) "trusted interfaces carry port lists, which enforce nothing: ${toString trustedWithPorts}"
    )
  ) (lib.attrNames self.nixosConfigurations);

  # --- deploy registry derivation (A4) ---------------------------------------
  deployNodes = lib.attrNames self.deploy.nodes;
  registryDeployable = lib.attrNames (lib.filterAttrs (_: host: host.deploy) addresses.hosts);
  nixosKeys = lib.attrNames self.nixosConfigurations;
  deployRegistry = [
    (contract "deploy-registry" "flake" (deployNodes == registryDeployable)
      "deploy.nodes ${toString deployNodes} != registry deployable hosts ${toString registryDeployable}"
    )
    (contract "deploy-registry" "flake" (lib.all (h: lib.elem h nixosKeys) deployNodes)
      "deploy nodes missing from nixosConfigurations: ${
        toString (lib.filter (h: !lib.elem h nixosKeys) deployNodes)
      }"
    )
  ];
  # ci/deploy.sh reads one shared SSH port, so assert uniformity here.
  deployPorts = lib.map (h: addresses.hosts.${h}.ssh.listenPort) registryDeployable;
  deploySshPort = contract "deploy-ssh-port" "flake" (
    deployPorts != [ ] && lib.all (p: p == builtins.head deployPorts) deployPorts
  ) "deployable hosts must share one ssh.listenPort: ${toString deployPorts}";

  # Exporter matrix for the generated monitoring fragment: which registry
  # exporter is enabled on which scrape host, with the evaluated port
  # (exporter ports come from module defaults, not the registry).
  exporterMatrix =
    let
      names = lib.attrNames addresses.monitoring.exporters;
      hosts = addresses.monitoring.scrapeHosts;
    in
    lib.genAttrs names (
      name:
      let
        exporterOn = h: self.nixosConfigurations.${h}.config.services.prometheus.exporters.${name};
        hs = lib.filter (h: (exporterOn h).enable) hosts;
        ports = lib.unique (map (h: (exporterOn h).port) hs);
      in
      {
        hosts = hs;
        # The fragment renders one port per exporter, so diverging per-host
        # ports fail here instead of rendering the first host's value.
        port =
          if ports == [ ] then
            null
          else if lib.length ports == 1 then
            builtins.head ports
          else
            throw "exporter ${name}: ports differ across hosts (${toString ports}); docs/generate.nix renders one port per exporter";
      }
    );

  # Registry-derived mdbook fragments (docs/src/generated/), rendered by
  # docs/generate.nix. Committed fragments must match this derivation; the
  # docs-registry-sync check fails on drift.
  docsFragments = import ../docs/generate.nix {
    inherit lib addresses exporterMatrix;
  };

  # --- ai-orchestrator-placement ---------------------------------------------
  # Only yifuwuqi orchestrates AI agents (opencode and dsh). Client hosts, edge
  # hosts, and standalone homeConfigurations.yijia carry no opencode/dsh
  # daemons, CLI packages, Home Manager files, or agent secrets; yifuwuqi keeps
  # both daemons, both secrets, and exposes yi's profile plus
  # /run/current-system/sw on opencode.service and dsh.service PATHs (for ai-ssh
  # and nix).
  aiOrchestratorPlacement =
    let
      leakedAgentPkgs =
        pkgsList:
        lib.filter (
          n:
          lib.elem n [
            "opencode"
            "deepseek-harness"
          ]
        ) (map lib.getName pkgsList);
      hmAgentFiles =
        hm:
        lib.concatMap (
          f:
          lib.optional (
            f.enable && builtins.match "^(\\.config/opencode|\\.opencode|\\.dsh)(/.*)?$" f.target != null
          ) f.target
        ) (lib.attrValues hm.home.file);
      hmNonOrchestratorIssues =
        hm:
        let
          leakedPkgs = leakedAgentPkgs hm.home.packages;
          files = hmAgentFiles hm;
        in
        lib.optional (hm.programs.opencode.enable or false) "yi programs.opencode.enable must be false"
        ++ lib.optional (
          leakedPkgs != [ ]
        ) "yi home.packages carries agent packages: ${toString leakedPkgs}"
        ++ lib.optional (files != [ ]) "yi home.file carries opencode/dsh files: ${toString files}";
    in
    lib.map (
      host:
      let
        cfg = self.nixosConfigurations.${host}.config;
        opencodeSvc = cfg.services.opencode.enable or false;
        dshSvc = cfg.services.dsh.enable or false;
        hmYi = lib.attrByPath [ "home-manager" "users" "yi" ] null cfg;
        hasDeepseekSecret = cfg.sops.secrets ? "tokens/deepseek";
        hasOpencodeSecret = cfg.sops.secrets ? "passwords/opencode";
        issues =
          if host == "yifuwuqi" then
            let
              files = if hmYi == null then [ ] else hmAgentFiles hmYi;
              deepseekSecret = cfg.sops.secrets."tokens/deepseek";
            in
            lib.optional (!opencodeSvc) "services.opencode.enable must be true"
            ++ lib.optional (!dshSvc) "services.dsh.enable must be true"
            ++ lib.optional (
              hmYi == null || !(hmYi.programs.opencode.enable or false)
            ) "yi programs.opencode.enable must be true"
            ++ lib.optional (
              hmYi == null || !lib.any (p: lib.getName p == "deepseek-harness") hmYi.home.packages
            ) "yi home.packages missing deepseek-harness"
            ++ lib.optional (
              !lib.all (f: lib.elem f files) [
                ".config/opencode/AGENTS.md"
                ".config/opencode/opencode.json"
                ".dsh/AGENTS.md"
                ".dsh/cordis.patch.yml"
              ]
            ) "yi home.file missing expected opencode/dsh configs (${toString files})"
            ++ lib.optional (!hasDeepseekSecret) "sops.secrets.\"tokens/deepseek\" missing"
            ++ lib.optional (
              hasDeepseekSecret
              && (deepseekSecret.owner != "yi" || deepseekSecret.group != "yi" || deepseekSecret.mode != "0400")
            ) "sops.secrets.\"tokens/deepseek\" must be 0400 yi:yi"
            ++ lib.optional (!hasOpencodeSecret) "sops.secrets.\"passwords/opencode\" missing"
            ++
              lib.concatMap
                (
                  unit:
                  let
                    unitPath = cfg.systemd.services.${unit}.environment.PATH or "";
                  in
                  lib.optional (
                    !lib.hasInfix "/run/current-system/sw/bin" unitPath
                  ) "${unit}.service PATH missing /run/current-system/sw/bin"
                  ++ lib.optional (
                    hmYi == null || !lib.hasInfix "${hmYi.home.profileDirectory}/bin" unitPath
                  ) "${unit}.service PATH missing yi profileDirectory"
                )
                [
                  "opencode"
                  "dsh"
                ]
          else
            let
              leakedSysPkgs = leakedAgentPkgs cfg.environment.systemPackages;
            in
            lib.optional opencodeSvc "services.opencode.enable must be false"
            ++ lib.optional dshSvc "services.dsh.enable must be false"
            ++ lib.optional (
              leakedSysPkgs != [ ]
            ) "environment.systemPackages carries agent packages: ${toString leakedSysPkgs}"
            ++ lib.optionals (hmYi != null) (hmNonOrchestratorIssues hmYi)
            ++ lib.optional hasDeepseekSecret "sops.secrets.\"tokens/deepseek\" must not exist"
            ++ lib.optional hasOpencodeSecret "sops.secrets.\"passwords/opencode\" must not exist";
      in
      contractIssues "ai-orchestrator-placement" host issues
    ) (lib.attrNames self.nixosConfigurations)
    ++ [
      (contractIssues "ai-orchestrator-placement" "yijia" (
        hmNonOrchestratorIssues self.homeConfigurations.yijia.config
      ))
    ];

  contractResults =
    fleetBaseline
    ++ sshdHardening
    ++ containerIdentity
    ++ hardeningBaseline
    ++ deployRegistry
    ++ cryptoSsh
    ++ cryptoTls
    ++ cryptoLan
    ++ cryptoSops
    ++ aiOrchestratorPlacement
    ++ [
      gateCoverage
      proxyAllowlist
      ddrDoh
      ingressAllowlist
      authGate
      vhostNaming
      edgeNoTcp
      deploySshPort
      resolverPath
      listenerExposure
    ];

  nixUnitFailures =
    let
      parseIdentity = import ../modules/virtualisation/container-identity.nix { inherit lib; };
      aiModels = import ../modules/services/ai/models.nix { inherit lib; };
      opencodeYifuwuqi = aiModels.opencodeModelsForHost "yifuwuqi";
      opencodeAgents =
        self.nixosConfigurations.yifuwuqi.config.home-manager.users.yi.programs.opencode.settings.agents;
      noctaliaSettings =
        self.nixosConfigurations.yixiaoqing.config.home-manager.users.yi.programs.noctalia.settings;
      desktopWith =
        {
          env ? "umbriel",
          shell ? "noctalia",
          rate ? 0.5,
        }:
        self.nixosConfigurations.yixiaoqing.extendModules {
          modules = [
            {
              host.desktopEnvironment = lib.mkForce env;
              host.desktopShell = lib.mkForce shell;
              desktop.animationRate = lib.mkForce rate;
            }
          ];
        };
    in
    lib.debug.runTests {
      testContainerUserPair = {
        expr = parseIdentity { user = "330:331"; };
        expected = {
          uid = 330;
          gid = 331;
          rootReason = null;
        };
      };
      testContainerUidOnly = {
        expr = parseIdentity { user = "330"; };
        expected = {
          uid = 330;
          gid = null;
          rootReason = null;
        };
      };
      testContainerEnvIds = {
        expr = parseIdentity {
          environment = {
            PUID = "330";
            PGID = "331";
          };
        };
        expected = {
          uid = 330;
          gid = 331;
          rootReason = null;
        };
      };
      testContainerRootReason = {
        expr = parseIdentity { rootReason = "host net"; };
        expected = {
          uid = null;
          gid = null;
          rootReason = "host net";
        };
      };
      testAddressDomain = {
        expr = addresses.baseDomain;
        expected = "aset.love";
      };
      testYifuwuqiLanHost = {
        expr = addresses.hosts.yifuwuqi.network.lan.ipv4.host;
        expected = "10.42.0.2";
      };
      testOpencodeReasoningOutput = {
        expr = opencodeYifuwuqi."ornith-1.5-9b-uncensored".limit.output;
        expected = 32768;
      };
      testOpencodeTextOutput = {
        expr = opencodeYifuwuqi."starry-ocean-12b-uncensored".limit.output;
        expected = 8192;
      };
      testImageWidth = {
        expr = (aiModels.imageModelsForHost "yitaishi").noobai.width;
        expected = 832;
      };
      testOpencodeOffloadAgents = {
        expr = {
          title = opencodeAgents.title.model;
          summary = opencodeAgents.summary.model;
          explore = {
            inherit (opencodeAgents.explore) model steps;
          };
          ornith = {
            inherit (opencodeAgents.ornith) mode model steps;
          };
          smaug = {
            inherit (opencodeAgents.smaug) mode model;
          };
          research = opencodeAgents.research.model;
          hasCompactionOverride = opencodeAgents ? compaction;
        };
        expected = {
          title = "local/ornith-1.5-9b-uncensored#fast";
          summary = "local/ornith-1.5-9b-uncensored#fast";
          explore = {
            model = "local/ornith-1.5-9b-uncensored";
            steps = 4;
          };
          ornith = {
            mode = "subagent";
            model = "local/ornith-1.5-9b-uncensored";
            steps = 4;
          };
          smaug = {
            mode = "subagent";
            model = "yitaishi/smaug-27b-uncensored";
          };
          research = "local/ornith-1.5-9b-uncensored#research";
          hasCompactionOverride = false;
        };
      };
      testNoctaliaDmsParity = {
        expr = {
          inherit (noctaliaSettings.bar.main)
            thickness
            margin_edge
            margin_ends
            margin_opposite_edge
            padding
            scale
            capsule_padding
            capsule_radius
            ;
          barTextPx = builtins.floor (
            14.0 * noctaliaSettings.bar.main.scale * noctaliaSettings.bar.main.font_scale + 0.5
          );
          ccMembers = (lib.head noctaliaSettings.bar.main.capsule_group).members;
          taskbarPlacement = noctaliaSettings.widget.taskbar.workspace_label_placement;
          taskbarInnerCapsule = noctaliaSettings.widget.taskbar.workspace_group_capsule;
          batteryMode = noctaliaSettings.widget.battery.display_mode;
          activeWindowMax = noctaliaSettings.widget.active_window.max_length;
          cornerScaleRounded = builtins.floor (noctaliaSettings.shell.corner_radius_scale * 300.0 + 0.5);
          idleFade = noctaliaSettings.idle.pre_action_fade_seconds;
          lockBeforeSuspend = noctaliaSettings.lockscreen.lock_before_suspend;
          sessionActions = map (a: a.action) noctaliaSettings.shell.session.actions;
          ddcutil = noctaliaSettings.brightness.enable_ddcutil;
          calendar = noctaliaSettings.calendar.enabled;
          gpuPoll = noctaliaSettings.system.monitor.gpu_poll_seconds;
          umbrielAudio = noctaliaSettings.shell.umbriel_audio_provider_enabled;
        };
        expected = {
          thickness = 22;
          margin_edge = 4;
          margin_ends = 4;
          margin_opposite_edge = 0;
          padding = 0;
          scale = 0.75;
          capsule_padding = 8.0;
          capsule_radius = 8.0;
          barTextPx = 11;
          ccMembers = [
            "network"
            "bluetooth"
            "input_volume"
            "brightness"
            "privacy"
          ];
          taskbarPlacement = "inside";
          taskbarInnerCapsule = false;
          batteryMode = "graphic";
          activeWindowMax = 248;
          cornerScaleRounded = 200;
          idleFade = 0.0;
          lockBeforeSuspend = true;
          sessionActions = [
            "reboot"
            "logout"
            "shutdown"
            "lock"
            "lock_and_suspend"
            "command"
            "command"
          ];
          ddcutil = true;
          calendar = true;
          gpuPoll = 5.0;
          umbrielAudio = true;
        };
      };
      testDesktopWiring =
        let
          checkHost =
            host:
            let
              cfg = self.nixosConfigurations.${host}.config;
              hm = cfg.home-manager.users.yi;
              n = hm.programs.noctalia.settings;
              center = n.bar.main.center;
            in
            {
              hasFocusPatch = lib.any (p: lib.hasSuffix "umbriel-focus-delay.patch" (toString p)) (
                hm.programs.umbriel.package.patches or [ ]
              );
              unifiedMediaLyrics =
                lib.elem "media" center
                && !(lib.elem "lyrics" center)
                && n.widget.media.type == "tranzem/media-lyrics:now-playing"
                && n.widget.media.show_lyric_line
                && lib.elem "tranzem/media-lyrics" n.plugins.enabled
                && !(lib.elem "noctalia/lyrics" n.plugins.enabled);
              mediaInRange = n.widget.media.max_length >= 40 && n.widget.media.max_length <= 800;
              lucioleTemplate = lib.elem "luciole" n.theme.templates.builtin_ids;
              lucioleMime = cfg.xdg.mime.defaultApplications."inode/directory" == "dev.noctalia.luciole.desktop";
              luciolePortal =
                cfg.xdg.portal.config.common."org.freedesktop.impl.portal.FileChooser" == "luciole;gtk";
            };
          ok = {
            hasFocusPatch = true;
            unifiedMediaLyrics = true;
            mediaInRange = true;
            lucioleTemplate = true;
            lucioleMime = true;
            luciolePortal = true;
          };
        in
        {
          expr = {
            yitaishi = checkHost "yitaishi";
            yixiaoqing = checkHost "yixiaoqing";
          };
          expected = {
            yitaishi = ok;
            yixiaoqing = ok;
          };
        };
      testAnimationRateLaws =
        let
          rates = [
            0.0
            0.05
            0.5
            1.0
            10.0
          ];
          un = map (r: (desktopWith { rate = r; }).config.home-manager.users.yi) rates;
          nd0 =
            (desktopWith {
              env = "niri";
              shell = "dms";
              rate = 0.0;
            }).config.home-manager.users.yi;
          ndHalf =
            (desktopWith {
              env = "niri";
              shell = "dms";
              rate = 0.5;
            }).config.home-manager.users.yi;
          un0 = lib.head un;
          unHalf = lib.elemAt un 2;
        in
        {
          expr = {
            noctaliaSpeedBounded = lib.all (
              hm:
              let
                s = hm.programs.noctalia.settings.shell.animation.speed;
              in
              s >= 0.1 && s <= 4.0
            ) un;
            zeroDisablesAll =
              !un0.programs.umbriel.settings.animation.enabled
              && un0.programs.umbriel.settings.animation.duration_ms == 0
              && !un0.programs.noctalia.settings.shell.animation.enabled
              && un0.programs.noctalia.settings.shell.animation.speed == 1.0
              && un0.programs.luciole.settings.browser.reduce_animations
              && !nd0.programs.niri.settings.animations.enable
              && nd0.programs.niri.settings.animations.slowdown == 1.0
              && nd0.programs.dank-material-shell.settings.animationDuration == 0;
            sharedBaseDuration =
              ndHalf.programs.dank-material-shell.settings.animationDuration
              == unHalf.programs.umbriel.settings.animation.duration_ms;
          };
          expected = {
            noctaliaSpeedBounded = true;
            zeroDisablesAll = true;
            sharedBaseDuration = true;
          };
        };
      testKeptDesktopMatrix =
        let
          gnome =
            (desktopWith {
              env = "gnome";
              shell = "none";
            }).config;
          niriDms =
            (desktopWith {
              env = "niri";
              shell = "dms";
            }).config;
          umbrielDms =
            (desktopWith {
              env = "umbriel";
              shell = "dms";
            }).config;
        in
        {
          expr = {
            gnomeEvaluates =
              builtins.length gnome.environment.systemPackages > 0
              && gnome.home-manager.users.yi.dconf.settings."org/gnome/desktop/interface".enable-animations;
            niriSharesOsPackage =
              niriDms.home-manager.users.yi.programs.niri.package == niriDms.programs.niri.package;
            umbrielDmsPortal = umbrielDms.xdg.portal.config.umbriel;
            umbrielDmsHelpFallback =
              umbrielDms.home-manager.users.yi.programs.umbriel.settings.keybinds."Mod+Shift+Slash".action;
          };
          expected = {
            gnomeEvaluates = true;
            niriSharesOsPackage = true;
            umbrielDmsPortal = {
              default = "umbriel;gtk";
              "org.freedesktop.impl.portal.FileChooser" = "dfiles";
            };
            umbrielDmsHelpFallback = "cheatsheet-toggle";
          };
        };
    };
in
{
  perSystem =
    { config, pkgs, ... }:
    let
      docsFragmentsDrv = pkgs.linkFarm "docs-registry-fragments" (
        lib.mapAttrsToList (name: text: {
          inherit name;
          path = pkgs.writeText name text;
        }) docsFragments
      );
    in
    {
      checks = {
        # A1: SUMMARY.md chapters (including plans) build cleanly via mdbook;
        # internal file/doc links are verified offline by `docs-links` below.
        docs = pkgs.runCommand "check-docs-build" { } ''
          ${lib.getExe (import ../docs/builder.nix { inherit pkgs; })} ${
            lib.fileset.toSource {
              root = ../docs;
              fileset = lib.fileset.unions [
                ../docs/book.toml
                ../docs/src
              ];
            }
          } "$out"
        '';

        # Offline link check across docs/src (SUMMARY.md uses mdbook `<>` group
        # headings and is already checked by `docs` above). lychee builds its
        # HTTP client even with --offline, so supply cacert over the sandbox's
        # `/no-cert-file.crt` sentinel.
        docs-links =
          pkgs.runCommand "check-docs-links"
            {
              SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
            }
            ''
              ${lib.getExe pkgs.lychee} --offline --no-progress \
                --root-dir ${self} \
                --exclude-path ${self}/docs/src/SUMMARY.md \
                ${self}/docs/src
              touch "$out"
            '';

        # VM test (impermanence plan, Decision 8): boots the yirukou
        # tmpfs-root + /persist layout with its initrd-critical binds and
        # reboots twice, proving mount ordering, canary persistence, modes
        # and machine-id stability before the router is ever touched. The
        # impermanence module rides the host's mkNixosHost wiring, so the
        # test receives it explicitly.
        yirukou-storage = pkgs.testers.runNixOSTest (
          import ../hosts/yirukou/storage/test.nix {
            inherit (inputs) impermanence;
          }
        );

        # Scan the tracked flake tree for leaked secrets (pre-commit's gitleaks
        # hook scans only staged diffs on local commits).
        secrets-leak = pkgs.runCommand "check-secrets-leak" { } ''
          ${lib.getExe pkgs.gitleaks} dir --no-banner --redact ${self}
          touch "$out"
        '';

        # A3: the ai-gate behavior matrix (modules/services/ssh/scripts/).
        ai-gate = pkgs.runCommand "check-ai-gate" { } ''
          bash ${../modules/services/ssh/scripts/ai-gate-test.sh} ${../modules/services/ssh/scripts/ai-gate.sh}
          touch "$out"
        '';

        # Plan Stage 5b/5c: ML-DSA-87 mTLS interop matrix, frozen example-tested
        # against the locked runtimes. The prometheus leg asserts the CURRENT
        # upstream block (go1.27 omits ML-DSA from signature_algorithms_cert,
        # go.dev/issue/82536) — it flips to failing the moment Go fixes it,
        # re-triggering the Stage 5c PQ CA cutover.
        pq-mtls-interop =
          let
            edge = self.nixosConfigurations.yirukou.config.services.nginx.package;
            central = self.nixosConfigurations.yifuwuqi.config.services;
          in
          pkgs.runCommand "check-pq-mtls-interop"
            {
              nativeBuildInputs = with pkgs; [
                openssl
                curl
                jq
                gnugrep
              ];
            }
            ''
              bash ${../modules/services/mtls/interop-test.sh} \
                ${lib.getExe edge} \
                ${lib.getExe central.vector.package} \
                ${lib.getExe central.prometheus.package}
              touch "$out"
            '';

        sillytavern-settings-overlay =
          let
            yifuwuqiSt = self.nixosConfigurations.yifuwuqi;
            inherit (yifuwuqiSt.config.yi.services.sillytavern) package settingsOverlay;
            baseline = yifuwuqiSt.extendModules {
              modules = [ { yi.services.sillytavern.presetBase = lib.mkForce null; } ];
            };
            inherit (baseline.config.yi.services.sillytavern.settingsOverlay) presets;
            stRoot = "${package}/lib/node_modules/sillytavern";
            stDefaultSettings = "${stRoot}/default/content/settings.json";
            stTests = ../modules/services/ai/sillytavern;
          in
          pkgs.runCommand "check-sillytavern-settings-overlay"
            {
              inherit (yifuwuqiSt.config.systemd.services.sillytavern.environment)
                YI_SILLYTAVERN_LLAMA_ROUTES
                ;
              nativeBuildInputs = [
                pkgs.diffutils
                pkgs.jq
                pkgs.nodejs
              ];
            }
            ''
              for overlay in ${settingsOverlay.file} ${baseline.config.yi.services.sillytavern.settingsOverlay.file}; do
                bash ${stTests + "/settings-overlay-test.sh"} \
                  ${lib.getExe settingsOverlay.package} ${stDefaultSettings} "$overlay"
              done
              bash ${stTests + "/community-preset-test.sh"} \
                ${stTests + "/community-preset.jq"} ${settingsOverlay.communityBase} \
                ${settingsOverlay.communityBias} ${settingsOverlay.file} ${settingsOverlay.presets} ${presets}
              node ${stTests + "/logit-bias-test.mjs"} ${stRoot} ${
                (pkgs.formats.yaml { }).generate "sillytavern-check-config.yaml"
                  yifuwuqiSt.config.yi.services.sillytavern.config
              } ${settingsOverlay.file}
              touch "$out"
            '';

        sillytavern-theme-font =
          let
            inherit (self.nixosConfigurations.yifuwuqi.config.yi.services.sillytavern) themeFont;
          in
          pkgs.runCommand "check-sillytavern-theme-font"
            {
              nativeBuildInputs = [
                pkgs.diffutils
                pkgs.gawk
              ];
            }
            ''
              bash ${../modules/services/ai/sillytavern/theme-font-test.sh} \
                ${lib.getExe themeFont.package} \
                ${themeFont.file}
              touch "$out"
            '';

        # A2/A4: pure-eval config contracts; failures throw above, before this
        # derivation exists. Building it prints the pass lines.
        contracts = pkgs.runCommand "check-config-contracts" { } ''
          printf '%s\n' ${lib.escapeShellArgs contractResults}
          touch "$out"
        '';

        # Registry-derived doc fragments must match the committed tree:
        # render, then fail on any diff (fail-on-change, like treefmt).
        docs-registry-sync = pkgs.runCommand "check-docs-registry-sync" { } ''
          diff -r ${docsFragmentsDrv} ${../docs/src/generated}
          touch "$out"
        '';

        dsh-auto-continue =
          let
            src = lib.fileset.toSource {
              root = ../modules/services/dsh;
              fileset = lib.fileset.unions [
                ../modules/services/dsh/auto-continue-max-tokens.mjs
                ../modules/services/dsh/auto-continue-max-tokens.test.mjs
              ];
            };
          in
          pkgs.runCommand "check-dsh-auto-continue"
            {
              nativeBuildInputs = [ pkgs.nodejs_26 ];
            }
            ''
              node --test ${src}/auto-continue-max-tokens.test.mjs
              touch "$out"
            '';

        # Verify both DSH patch consumers on yifuwuqi compose without `not found`
        # warnings on stderr:
        # 1. Home Manager `.dsh/cordis.patch.yml` into `--profile web` (emitting
        #    both cross-GPU offload rows: `session-title-llm` and
        #    `subagent-model-selection-settings`).
        # 2. `auto-maintenance-dsh` into `--profile headless` (`localOnly = true`:
        #    `session-title-llm` disabled, `local` present, `yitaishi` absent).
        dsh-patch-compose =
          let
            yifuwuqiCfg = self.nixosConfigurations.yifuwuqi.config;
            patch = yifuwuqiCfg.home-manager.users.yi.home.file.".dsh/cordis.patch.yml".source;
            autoMaintenanceDsh =
              lib.findFirst (p: lib.getName p == "auto-maintenance-dsh")
                (throw "dsh-patch-compose: auto-maintenance-dsh missing from yifuwuqi runner hostPackages")
                yifuwuqiCfg.services.forgejo-runner.instances.yifuwuqi.hostPackages;
            expectedTitle = pkgs.writeText "expected-session-title-llm.yml" ''
              - id: session-title-llm
                name: '@deepseek-ai/dsh-session-title-first-prompt-llm'
                config:
                  maxInputBytes: 4096
                  maxOutputTokens: 4096
                  model: ornith-1.5-9b-uncensored
                  provider: local
                  targetCjkCharacters: 10
                  targetWords: 5
                  timeoutMs: 60000
            '';
            expectedSubagent = pkgs.writeText "expected-subagent-model-selection-settings.yml" ''
              - id: subagent-model-selection-settings
                name: '@deepseek-ai/dsh-tool-subagent/model-selection-settings'
                config:
                  allowedModels:
                    - model: ornith-1.5-9b-uncensored
                      provider: local
                    - model: smaug-27b-uncensored
                      provider: yitaishi
                  enabled: true
            '';
          in
          pkgs.runCommand "check-dsh-patch-compose"
            {
              nativeBuildInputs = [
                pkgs.diffutils
                pkgs.gawk
              ];
            }
            ''
              extract_row() {
                awk -v target="- id: $1" '$0 == target { p=1; print; next } /^(- |# )/ { p=0 } p' "$2"
              }
              check_no_stderr() {
                if [ -s "$1" ]; then
                  cat "$1" >&2
                  exit 1
                fi
              }

              mkdir -p "$TMPDIR/web-home" "$TMPDIR/headless-home"
              HOME="$TMPDIR/web-home" ${lib.getExe pkgs.deepseek-harness} \
                --profile web --patch ${patch} --dump-config >web.yml 2>web.err
              check_no_stderr web.err
              extract_row session-title-llm web.yml >title.yml
              extract_row subagent-model-selection-settings web.yml >subagent.yml
              diff -u ${expectedTitle} title.yml
              diff -u ${expectedSubagent} subagent.yml

              HOME="$TMPDIR/headless-home" ${lib.getExe autoMaintenanceDsh} \
                --dump-config >headless.yml 2>headless.err
              check_no_stderr headless.err
              extract_row session-title-llm headless.yml | awk '/^  disabled: true$/ { ok=1 } END { exit !ok }'
              extract_row llm-pi-ai headless.yml | awk '/^      local:$/ { loc=1 } /^      yitaishi:$/ { rem=1 } END { exit !(loc && !rem) }'

              touch "$out"
            '';

        stylelint =
          let
            config = pkgs.writeText "stylelint.json" (
              builtins.toJSON {
                rules = {
                  "block-no-empty" = true;
                  "color-no-invalid-hex" = true;
                  "declaration-block-no-duplicate-properties" = true;
                  "declaration-block-no-shorthand-property-overrides" = true;
                  "font-family-no-duplicate-names" = true;
                  "no-duplicate-selectors" = true;
                  "no-invalid-double-slash-comments" = true;
                  "property-no-unknown" = true;
                  "selector-pseudo-element-no-unknown" = true;
                  "unit-no-unknown" = true;
                };
              }
            );
          in
          pkgs.runCommand "check-stylelint"
            {
              nativeBuildInputs = [ pkgs.stylelint ];
            }
            ''
              stylelint --config ${config} ${../packages/zero-parades/src/web/style.css}
              touch "$out"
            '';

        ast-grep =
          let
            src = lib.fileset.toSource {
              root = ../.;
              fileset = lib.fileset.unions [
                ../nix/ast-grep
                (lib.fileset.fileFilter (file: file.hasExt "nix") ../.)
              ];
            };
          in
          pkgs.runCommand "check-ast-grep"
            {
              nativeBuildInputs = [ pkgs.ast-grep ];
            }
            ''
              cd ${src}
              ast-grep scan --config nix/ast-grep/sgconfig.yml --error .
              touch "$out"
            '';

        hash-registry-coverage =
          let
            src = lib.fileset.toSource {
              root = ../.;
              fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ../.;
            };
          in
          pkgs.runCommand "check-hash-registry-coverage" { } ''
            ${lib.getExe config.packages.update-hashes} --check-coverage --repo ${src}
            touch "$out"
          '';

        nix-unit-tests =
          if nixUnitFailures != [ ] then
            throw "nix-unit-tests failed: ${builtins.toJSON nixUnitFailures}"
          else
            pkgs.runCommand "check-nix-unit-tests" { } ''
              touch "$out"
            '';
      };

      packages = {
        # Refresh with: nix build .#docs-generated --out-link /tmp/docs-frag
        #   install -m 0644 /tmp/docs-frag/*.md docs/src/generated/
        docs-generated = docsFragmentsDrv;
      };
    };
}
