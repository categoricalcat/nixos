{
  self,
  lib,
  addresses,
  contractIssues,
  lines,
  ...
}:
{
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

  # --- resolver-path ---------------------------------------------------------
  # yifuwuqi keeps one global encrypted resolver path (yirukou's DoT listener)
  # with no per-link DNS/DHCP-DNS override, so dns-recovery can fail over to
  # Quad9 DoT when yirukou is down without being shadowed by eno1 and without
  # ever falling back to plaintext.
  resolverPath =
    let
      # A DHCP-backed link that accepts the lease's DNS is a plaintext resolver
      # path that no `DNS=` inspection would reveal.
      leaseDnsLinks =
        cfg:
        lib.attrNames (
          lib.filterAttrs (
            _: n: ((n.networkConfig or { }).DHCP or "no") != "no" && ((n.dhcpV4Config or { }).UseDNS or false)
          ) cfg.systemd.network.networks
        );
      quad9Host = addresses.dnsProviders.quad9.dotHost;
      recoveryIssues =
        cfg:
        let
          recovery = cfg.systemd.services.dns-recovery or { };
          recCfg = cfg.yi.networking.dnsRecovery;
        in
        lib.optional (
          !lib.elem "timers.target" (cfg.systemd.timers.dns-recovery.wantedBy or [ ])
        ) "dns-recovery.timer must be wanted by timers.target so a dead primary resolver self-heals"
        ++ lib.optional (
          (recovery.serviceConfig.ReadWritePaths or null) != [ "/run/systemd/resolved.conf.d" ]
        ) "dns-recovery.service must exist and write only /run/systemd/resolved.conf.d"
        ++ lib.optional (
          recCfg.fallbackServers == [ ]
          || !lib.all (s: lib.hasSuffix "#${quad9Host}" s) recCfg.fallbackServers
        ) "dns-recovery fallbackServers must pin #${quad9Host} for verified DoT";
    in
    [
      (
        let
          cfg = self.nixosConfigurations.yifuwuqi.config;
          resolved = (cfg.services.resolved.settings or { }).Resolve or { };
          linksWithDns = lib.attrNames (
            lib.filterAttrs (_: n: ((n.networkConfig or { }).DNS or [ ]) != [ ]) cfg.systemd.network.networks
          );
          dnsList = resolved.DNS or [ ];
          badLeaseLinks = leaseDnsLinks cfg;
        in
        contractIssues "resolver-path" "yifuwuqi" (
          lib.optional (badLeaseLinks != [ ]) "DHCP links accept the lease DNS: ${toString badLeaseLinks}"
          ++ lib.optional (
            linksWithDns != [ ]
          ) "per-link DNS would shadow global dns-recovery drop-ins: ${toString linksWithDns}"
          ++ lib.optional cfg.yi.tailscale.acceptDns "yi.tailscale.acceptDns is true, so tailscaled adds a MagicDNS link"
          ++ lib.optional (
            (resolved.FallbackDNS or null) != [ ]
          ) "FallbackDNS is not empty, so an outage falls back to the compiled-in public list"
          ++ lib.optional (
            (resolved.DNSOverTLS or "no") != "yes"
          ) "resolved must enforce global DNSOverTLS = yes"
          ++ lib.optional (
            dnsList == [ ] || !lib.all (s: lib.hasSuffix "#dns.${addresses.baseDomain}" s) dnsList
          ) "resolved DNS upstreams must all carry #dns.${addresses.baseDomain}: ${toString dnsList}"
          ++ recoveryIssues cfg
        )
      )
      (
        let
          edge = self.nixosConfigurations.yirukou.config;
          badLeaseLinks = leaseDnsLinks edge;
        in
        contractIssues "resolver-path" "yirukou" (
          lib.optional (!edge.services.resolved.enable) "yirukou must keep systemd-resolved enabled"
          ++ lib.optional (
            edge.networking.nameservers != addresses.hosts.yirukou.dns.systemNameservers
          ) "yirukou nameservers must match local stub list exactly: ${toString edge.networking.nameservers}"
          ++ lib.optional (badLeaseLinks != [ ]) "DHCP links accept the lease DNS: ${toString badLeaseLinks}"
          ++ recoveryIssues edge
        )
      )
    ];

  # --- dns-authority ---------------------------------------------------------
  # Internal host records (.lan/.ts + PTR) live in Unbound as static
  # authoritative zones projected from `addresses.hostRecords`. Forward
  # `(fqdn, rrtype) -> ip` and reverse `ip -> fqdn` must both be functional
  # (no duplicate keys/IPs), `.local` must never appear in unicast DNS, and
  # Unbound must mirror the RFC 8806 root zone with ZONEMD + fallback.
  dnsAuthority =
    let
      edge = self.nixosConfigurations.yirukou.config;
      ub = edge.services.unbound.settings;
      srv = ub.server;
      ag = edge.services.adguardhome.settings;
      records = addresses.hostRecords;
      forwardKeys = map (r: "${r.fqdn}/${r.rrtype}") records;
      ips = map (r: r.ip) records;
      suffixes = lib.unique (map (r: r.suffix) records);
      localZones = srv.local-zone or [ ];
      localData = srv.local-data or [ ];
      localDataPtr = srv.local-data-ptr or [ ];
      agRewrites = ag.filtering.rewrites or [ ];
      agDomains = map (r: r.domain) agRewrites;
      authZones = ub.auth-zone or [ ];
      rootAuthZone = lib.findFirst (z: (z.name or "") == ''"."'') null authZones;
    in
    contractIssues "dns-authority" "yirukou" (
      lib.optional (
        lib.length forwardKeys != lib.length (lib.unique forwardKeys)
      ) "duplicate (fqdn, rrtype) keys in addresses.hostRecords"
      ++ lib.optional (
        lib.length ips != lib.length (lib.unique ips)
      ) "duplicate IPs in addresses.hostRecords violate functional PTR bijection"
      ++ lib.optional (lib.any (
        r: r.suffix == "local"
      ) records) "addresses.hostRecords must not emit RFC 6762 .local entries"
      ++ lib.optional (lib.any (
        s: !lib.elem ''"${s}." static'' localZones
      ) suffixes) "Unbound local-zone missing static zone for one of ${toString suffixes}"
      ++ lib.concatMap (
        r:
        let
          wantData = ''"${r.fqdn}. ${r.rrtype} ${r.ip}"'';
          wantPtr = ''"${r.ip} ${r.fqdn}"'';
        in
        lib.optional (!lib.elem wantData localData) "Unbound local-data missing ${wantData}"
        ++ lib.optional (!lib.elem wantPtr localDataPtr) "Unbound local-data-ptr missing ${wantPtr}"
        ++ lib.optional (lib.elem r.fqdn agDomains) "AdGuard rewrite overlaps Unbound authoritative ${r.fqdn}"
      ) records
      ++ lib.optional (lib.any (
        d: lib.hasSuffix ".local" d
      ) agDomains) "AdGuard filtering.rewrites must not serve .local"
      # Matches the bare `"local."` zone as well as names under it.
      ++ lib.optional (lib.any (l: lib.match ''.*[".]local[." ].*'' l != null) (
        localZones ++ localData ++ localDataPtr
      )) "Unbound local-* must not serve .local"
      ++ lib.optional (
        rootAuthZone == null
        || !(rootAuthZone.zonemd-check or false)
        || !(rootAuthZone.fallback-enabled or false)
      ) "Unbound must declare RFC 8806 root auth-zone with zonemd-check and fallback-enabled"
    );

  # --- dns-hygiene -----------------------------------------------------------
  # Pins DNS operational, hardening, DHCPv4/RDNSS parity, Avahi removal, and
  # SSH Host deduplication invariants across yirukou, yifuwuqi, and all hosts.
  dnsHygiene =
    let
      edge = self.nixosConfigurations.yirukou.config;
      central = self.nixosConfigurations.yifuwuqi.config;
      ag = edge.services.adguardhome.settings;
      agUnit = edge.systemd.services.adguardhome;
      ubUnit = edge.systemd.services.unbound;
      acmeReload = edge.security.acme.certs.${addresses.baseDomain}.reloadServices or [ ];
      lanIface = addresses.hosts.yirukou.network.lan.interface;
      raDns = edge.systemd.network.networks."20-${lanIface}".ipv6SendRAConfig.DNS or "";
      wantRaDns = lib.concatStringsSep " " addresses.hosts.yirukou.dns.lanServersV6;
      lanSubnet = lib.findFirst (s: s.id == 1) null edge.services.kea.dhcp4.settings.subnet4;
      lanDnsOpt =
        if lanSubnet == null then
          null
        else
          lib.findFirst (o: o.name == "domain-name-servers") null lanSubnet.option-data;
      wantDhcpDns = lib.concatStringsSep ", " addresses.hosts.yirukou.dns.lanServers;
      resolvedIssues =
        host: cfg:
        let
          r = (cfg.services.resolved.settings or { }).Resolve or { };
        in
        lib.optional ((r.MulticastDNS or null) != "no") "${host}: resolved MulticastDNS must be \"no\""
        ++ lib.optional ((r.LLMNR or null) != "no") "${host}: resolved LLMNR must be \"no\""
        ++ lib.optional ((r.FallbackDNS or null) != [ ]) "${host}: resolved FallbackDNS must be empty";
      centralMdnsLinks = lib.attrNames (
        lib.filterAttrs (
          _: n: ((n.networkConfig or { }).MulticastDNS or "no") != "no"
        ) central.systemd.network.networks
      );
      sshDupIssues = lib.concatMap (
        host:
        let
          cfg = self.nixosConfigurations.${host}.config;
          headers = lib.filter (l: lib.hasPrefix "Host " l && l != "Host *") (
            lib.splitString "\n" (cfg.programs.ssh.extraConfig or "")
          );
        in
        lib.optional (
          lib.length headers != lib.length (lib.unique headers)
        ) "${host}: duplicate Host stanzas in programs.ssh.extraConfig"
      ) (lib.attrNames self.nixosConfigurations);
    in
    contractIssues "dns-hygiene" "gang" (
      lib.optional (
        !(ag.dns.use_private_ptr_resolvers or false)
      ) "AdGuard must enable use_private_ptr_resolvers"
      ++ lib.optional (
        (ag.dns.serve_http3 or true) != false
      ) "AdGuard must disable serve_http3 behind TCP-only nginx"
      ++ lib.optional (
        (ag.dns.trusted_proxies or [ ]) != [
          "127.0.0.1/32"
          "::1/128"
        ]
      ) "AdGuard trusted_proxies must pin loopback only"
      ++ lib.optional (ag.dns ? edns_client_subnet) "AdGuard must not configure dead edns_client_subnet"
      ++ lib.optional (
        (ag.dns.fallback_dns or null) != [ ]
      ) "AdGuard fallback_dns must be empty (no duplicate Unbound retry)"
      ++ lib.optional ((ag.dns.upstream_timeout or null) != "5s") "AdGuard upstream_timeout must be 5s"
      ++ lib.optional (
        lib.elem "unbound.service" (agUnit.bindsTo or [ ])
        || lib.elem "unbound.service" (agUnit.partOf or [ ])
      ) "adguardhome.service must not bindsTo/partOf unbound.service (defeats optimistic cache)"
      ++ lib.optional (
        !lib.elem "adguardhome.service" acmeReload
      ) "ACME ${addresses.baseDomain} reloadServices must include adguardhome.service"
      ++ lib.optional (
        !lib.elem "redis.service" (ubUnit.wants or [ ]) || !lib.elem "redis.service" (ubUnit.after or [ ])
      ) "unbound.service must both want and order after redis.service"
      ++ lib.optional (raDns != wantRaDns) "br0 RA RDNSS (${raDns}) != lanServersV6 (${wantRaDns})"
      ++ lib.optional (
        lanDnsOpt == null || lanDnsOpt.data != wantDhcpDns
      ) "Kea LAN DHCPv4 DNS != lanServers (${wantDhcpDns})"
      ++ resolvedIssues "yirukou" edge
      ++ resolvedIssues "yifuwuqi" central
      ++ lib.optional (central.services.avahi.enable or false) "yifuwuqi must not enable avahi"
      ++ lib.optional (
        centralMdnsLinks != [ ]
      ) "yifuwuqi networkd links enable MulticastDNS: ${toString centralMdnsLinks}"
      ++ lib.optional (lib.elem 5353 (
        central.networking.firewall.allowedUDPPorts or [ ]
      )) "yifuwuqi must not open global UDP 5353"
      ++ sshDupIssues
    );

  # --- listener-exposure -----------------------------------------------------
  # The closed disposition list of the "Interface-Level Listener Exceptions"
  # policy: every port a host opens
  # must be here with the reason it is not an nginx vhost, and every row here
  # must still match a declared port. The table is deliberately hand-written,
  # not derived: deriving it would restate the config and notice nothing, while
  # a closed list makes a new port fail until someone records its disposition.
  #
  # A port list on an interface in `trustedInterfaces` is always a finding:
  # nixpkgs' input chain accepts the whole interface before `input-allow` is
  # consulted, so the list reads as a scope and enforces nothing.
  listenerExposure =
    let
      listenerExceptions = {
        yifuwuqi = {
          tcp = {
            "53" = "systemd-resolved stub: LAN, tailnet and container DNS";
            "2049" = "NFSv4.2 over Tailscale (tailscale0 only; no HTTP shape)";
            "3000" = "workd dev server: recorded exception, declines to bind loopback";
            "6006" = "workd dev server: recorded exception, declines to bind loopback";
            "24212" = "OpenSSH, the recovery lane independent of nginx";
          };
          udp = {
            "53" = "systemd-resolved stub";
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
        yitaishi = {
          tcp = {
            "11437" = "sd-cpp tailnet listener";
            "24212" = "OpenSSH, the recovery lane independent of nginx";
            "4242" = "lan-mouse KVM";
          };
          udp = {
            "4242" = "lan-mouse KVM";
          };
        };
        yixiaoqing = {
          tcp = {
            "24212" = "OpenSSH, the recovery lane independent of nginx";
            "4242" = "lan-mouse KVM";
          };
          udp = {
            "4242" = "lan-mouse KVM";
          };
        };
      };
    in
    lib.map (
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

  # --- tailscale -------------------------------------------------------------
  # tailscaled must not run with no-logs-no-support (a tailnet that requires
  # audit logs stops the node), and every host re-applies all 7 runtime flags
  # through tailscaled-set on each switch. The AdGuard host refuses MagicDNS;
  # server/both hosts refuse subnet routes and configure UDP GRO forwarding.
  # Exit nodes on servers are a module assertion, and yifuwuqi's resolver path
  # belongs to resolverPath.
  tailscale =
    let
      requiredFlagPrefixes = [
        "--accept-dns="
        "--accept-routes="
        "--advertise-routes="
        "--advertise-exit-node="
        "--exit-node="
        "--exit-node-allow-lan-access="
        "--ssh="
      ];
      tsHosts = lib.filter (n: self.nixosConfigurations.${n}.config.services.tailscale.enable) (
        lib.attrNames self.nixosConfigurations
      );
    in
    lib.map (
      host:
      let
        cfg = self.nixosConfigurations.${host}.config;
        ts = cfg.services.tailscale;
        yiTs = cfg.yi.tailscale;
        isServer = lib.elem ts.useRoutingFeatures [
          "server"
          "both"
        ];
        # The rendered unit carries `environment`, `serviceConfig.Environment`
        # and the FLAGS built from `extraDaemonFlags`: every way to opt out.
        unit = cfg.systemd.units."tailscaled.service".text;
        missingFlags = lib.filter (
          prefix: !lib.any (lib.hasPrefix prefix) ts.extraSetFlags
        ) requiredFlagPrefixes;
        issues =
          lib.optional (lib.hasInfix "--no-logs-no-support" unit || lib.hasInfix "TS_NO_LOGS_NO_SUPPORT" unit)
            "tailscaled runs with no-logs-no-support, which a tailnet requiring audit logs answers by stopping the node"
          ++ lib.optional (
            missingFlags != [ ]
          ) "extraSetFlags missing reconciliation flags: ${toString missingFlags}"
          ++ lib.optional (
            !(cfg.systemd.services.tailscaled-set.serviceConfig.RemainAfterExit or false)
          ) "tailscaled-set lacks RemainAfterExit, so a switch never re-applies changed flags"
          ++
            lib.optional (cfg.services.adguardhome.enable && yiTs.acceptDns)
              "AdGuard Home host must keep yi.tailscale.acceptDns = false: MagicDNS would add a competing resolver"
          ++ lib.optionals isServer (
            lib.optional yiTs.acceptRoutes "server/both host must keep yi.tailscale.acceptRoutes = false"
            ++ lib.optional (
              yiTs.udpGroInterfaces == [ ]
            ) "server/both host must declare yi.tailscale.udpGroInterfaces"
          );
      in
      contractIssues "tailscale" host issues
    ) tsHosts;

  # --- llama-cpp-ingress -----------------------------------------------------
  # Hosts exposing llama-cpp over Tailscale must scope inbound peers via
  # firewall extraInputRules rather than opening the port interface-wide or
  # setting unit IPAddressDeny = "any" (which blocks outbound HuggingFace fetches).
  llamaCppIngress =
    let
      llamaHosts = lib.filter (
        n:
        let
          node = self.nixosConfigurations.${n}.config.services.llama-cpp-node or { };
        in
        (node.enable or false) && (node.allowedClients or [ ]) != [ ]
      ) (lib.attrNames self.nixosConfigurations);
    in
    lib.map (
      host:
      let
        cfg = self.nixosConfigurations.${host}.config;
        port = addresses.hosts.${host}.services.llama-cpp.port;
        clients = cfg.services.llama-cpp-node.allowedClients;
        fw = cfg.networking.firewall;
        ifacePorts = lib.concatLists (
          lib.mapAttrsToList (_: iface: iface.allowedTCPPorts or [ ]) fw.interfaces
        );
        missingClients = lib.filter (ip: !lib.hasInfix ip fw.extraInputRules) clients;
      in
      contractIssues "llama-cpp-ingress" host (
        lib.optional (
          (cfg.systemd.services.llama-cpp.serviceConfig.IPAddressDeny or null) == "any"
        ) "llama-cpp.service must not set IPAddressDeny=any (blocks outbound HuggingFace fetches)"
        ++ lib.optional (
          lib.elem port (fw.allowedTCPPorts or [ ]) || lib.elem port ifacePorts
        ) "llama-cpp port ${toString port} must not be opened globally or interface-wide"
        ++ lib.optional (
          !lib.hasInfix (toString port) fw.extraInputRules || missingClients != [ ]
        ) "extraInputRules must admit allowedClients (${toString clients}) on port ${toString port}"
      )
    ) llamaHosts;

  # --- ai-monitoring-ingress -------------------------------------------------
  # Workstation node exporter (yitaishi:9100) and tailnet Loki push proxy
  # (yifuwuqi:24101) must be peer-scoped in extraInputRules on tailscale0 and
  # never opened globally or interface-wide.
  aiMonitoringIngress =
    let
      checkPeerPort =
        {
          host,
          port,
          peerIp,
          destIp,
          iface,
        }:
        let
          fw = self.nixosConfigurations.${host}.config.networking.firewall;
          portStr = toString port;
          inRange = r: port >= r.from && port <= r.to;
          ifacePorts = lib.concatLists (lib.mapAttrsToList (_: i: i.allowedTCPPorts or [ ]) fw.interfaces);
          allRanges =
            (fw.allowedTCPPortRanges or [ ])
            ++ lib.concatLists (lib.mapAttrsToList (_: i: i.allowedTCPPortRanges or [ ]) fw.interfaces);
          portLines = lib.filter (
            line:
            !lib.hasPrefix "#" line
            && lib.hasInfix "tcp dport " line
            && builtins.match ".*tcp dport[^#]*[^0-9]${portStr}([^0-9].*|$)" line != null
          ) (lines fw.extraInputRules);
          exactRule =
            line:
            lib.hasInfix ''iifname "${iface}"'' line
            && lib.hasInfix "ip saddr ${peerIp} " line
            && lib.hasInfix "ip daddr ${destIp} " line
            && lib.hasInfix "tcp dport ${portStr} " line
            && lib.hasInfix " accept" line;
        in
        contractIssues "ai-monitoring-ingress" "${host}:${portStr}" (
          lib.optional (lib.elem iface (
            fw.trustedInterfaces or [ ]
          )) "interface ${iface} must not be in trustedInterfaces"
          ++ lib.optional (
            lib.elem port (fw.allowedTCPPorts or [ ]) || lib.elem port ifacePorts || lib.any inRange allRanges
          ) "port ${portStr} must not be opened globally or interface-wide"
          ++ lib.optional (
            portLines == [ ] || !lib.all exactRule portLines
          ) "extraInputRules must admit only ${peerIp} -> ${destIp} on ${iface} tcp dport ${portStr}"
        );
      yitaishiCfg = self.nixosConfigurations.yitaishi.config;
      yifuwuqiCfg = self.nixosConfigurations.yifuwuqi.config;
      yitaishiNode = yitaishiCfg.services.prometheus.exporters.node;
      loki = addresses.hosts.yifuwuqi.services.loki;
      lokiPushVhost = yifuwuqiCfg.services.nginx.virtualHosts._loki-push or null;
      lokiProxySocket = yifuwuqiCfg.systemd.sockets.loki-tailnet-proxy or null;
      lokiProxyService = yifuwuqiCfg.systemd.services.loki-tailnet-proxy or null;
      workstationScrape = lib.findFirst (
        j: j.job_name == "node-workstation"
      ) null yifuwuqiCfg.services.prometheus.scrapeConfigs;
      expectedNodeTarget = "${yitaishiNode.listenAddress}:${toString yitaishiNode.port}";
      yitaishiTsIp = addresses.hosts.yitaishi.network.tailscale.ipv4.host;
      yifuwuqiTsIp = addresses.hosts.yifuwuqi.network.tailscale.ipv4.host;
    in
    [
      (checkPeerPort {
        host = "yitaishi";
        inherit (yitaishiNode) port;
        peerIp = addresses.hosts.yifuwuqi.network.vpn.ipv4.host;
        destIp = addresses.hosts.yitaishi.network.vpn.ipv4.host;
        iface = addresses.hosts.yitaishi.network.vpn.interface;
      })
      (checkPeerPort {
        host = "yifuwuqi";
        port = loki.tailnetPort;
        peerIp = yitaishiTsIp;
        destIp = yifuwuqiTsIp;
        iface = addresses.hosts.yifuwuqi.network.tailscale.interface;
      })
      (contractIssues "ai-monitoring-ingress" "yifuwuqi:node-workstation-target" (
        lib.optional (
          workstationScrape == null
          ||
            lib.concatMap (sc: sc.targets) (workstationScrape.static_configs or [ ]) != [
              expectedNodeTarget
            ]
        ) "node-workstation scrape target must match yitaishi node exporter (${expectedNodeTarget})"
      ))
      (contractIssues "ai-monitoring-ingress" "yifuwuqi:loki-push-vhost" (
        lib.optional (lokiPushVhost == null) "_loki-push vhost missing"
        ++ lib.optionals (lokiPushVhost != null) (
          let
            vhostLines = lines lokiPushVhost.extraConfig;
            pushLoc = lokiPushVhost.locations."= /loki/api/v1/push" or null;
            pushLines = if pushLoc == null then [ ] else lines pushLoc.extraConfig;
          in
          lib.optional (
            map (l: { inherit (l) addr port ssl; }) lokiPushVhost.listen != [
              {
                addr = "127.0.0.1";
                port = loki.pushPort;
                ssl = false;
              }
            ]
          ) "_loki-push must listen only on loopback 127.0.0.1:${toString loki.pushPort}"
          ++ lib.optional (
            !lib.elem "allow 127.0.0.1;" vhostLines || !lib.elem "deny all;" vhostLines
          ) "_loki-push must restrict access to 127.0.0.1"
          ++ lib.optional (
            lib.attrNames lokiPushVhost.locations != [
              "/"
              "= /loki/api/v1/push"
            ]
            || (lokiPushVhost.locations."/".return or null) != 404
            || (pushLoc.proxyPass or null) != "http://127.0.0.1:${toString loki.port}/loki/api/v1/push"
            || !lib.elem "if ($request_method != POST) {" pushLines
            || !lib.elem "return 404;" pushLines
          ) "_loki-push must allow only POST /loki/api/v1/push and return 404 otherwise"
        )
        ++ lib.optional (
          lokiProxySocket == null
          ||
            (lokiProxySocket.socketConfig.ListenStream or null)
            != "${yifuwuqiTsIp}:${toString loki.tailnetPort}"
          || !(lokiProxySocket.socketConfig.FreeBind or false)
        ) "loki-tailnet-proxy.socket must FreeBind ${yifuwuqiTsIp}:${toString loki.tailnetPort}"
        ++
          lib.optional
            (
              lokiProxyService == null
              || (lokiProxyService.serviceConfig.IPAddressDeny or null) != "any"
              ||
                (lokiProxyService.serviceConfig.IPAddressAllow or [ ]) != [
                  "localhost"
                  "${yitaishiTsIp}/32"
                ]
              || !lib.hasSuffix " 127.0.0.1:${toString loki.pushPort}" (
                lokiProxyService.serviceConfig.ExecStart or ""
              )
            )
            "loki-tailnet-proxy.service must forward only localhost/${yitaishiTsIp} to 127.0.0.1:${toString loki.pushPort}"
      ))
    ];
}
