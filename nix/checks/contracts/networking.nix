{
  self,
  lib,
  addresses,
  contractIssues,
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
  # yifuwuqi keeps exactly one resolver path (eno1 -> yirukou's DoT listener),
  # and that path is encrypted. Nothing generates these settings: they are
  # hand-written per host, and dropping any one of them silently adds a
  # plaintext path rather than breaking anything, which is the case a runtime
  # check cannot see. A DHCP-backed link is the future-facing half: a new
  # interface with DHCP on inherits the lease's DNS unless it refuses it.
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
    in
    [
      (
        let
          cfg = self.nixosConfigurations.yifuwuqi.config;
          networks = cfg.systemd.network.networks;
          carriesServers = lib.filterAttrs (_: n: ((n.networkConfig or { }).DNS or [ ]) != [ ]) networks;
          # `DNSOverTLS = "yes"` is the strict profile: no plaintext fallback. The
          # name after `#` is what makes the certificate checkable at all.
          plainLinks = lib.attrNames (
            lib.filterAttrs (_: n: ((n.networkConfig or { }).DNSOverTLS or "no") != "yes") carriesServers
          );
          unnamedUpstreams = lib.concatLists (
            lib.mapAttrsToList (
              _: n: lib.filter (s: !lib.hasInfix "#" s) ((n.networkConfig or { }).DNS or [ ])
            ) carriesServers
          );
          badLeaseLinks = leaseDnsLinks cfg;
        in
        contractIssues "resolver-path" "yifuwuqi" (
          lib.optional (badLeaseLinks != [ ]) "DHCP links accept the lease DNS: ${toString badLeaseLinks}"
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
        )
      )
      (
        let
          edge = self.nixosConfigurations.yirukou.config;
          badLeaseLinks = leaseDnsLinks edge;
          recovery = edge.systemd.services.dns-recovery or { };
        in
        contractIssues "resolver-path" "yirukou" (
          lib.optional (!edge.services.resolved.enable) "yirukou must keep systemd-resolved enabled"
          ++ lib.optional (
            edge.networking.nameservers != addresses.hosts.yirukou.dns.systemNameservers
          ) "yirukou nameservers must match local stub list exactly: ${toString edge.networking.nameservers}"
          ++ lib.optional (badLeaseLinks != [ ]) "DHCP links accept the lease DNS: ${toString badLeaseLinks}"
          # The yirukou-dns-recovery VM check exercises the unit; these pin that it
          # is scheduled and that it can write nothing beyond resolved's drop-ins.
          ++ lib.optional (
            !lib.elem "timers.target" (edge.systemd.timers.dns-recovery.wantedBy or [ ])
          ) "dns-recovery.timer must be wanted by timers.target so a dead local resolver self-heals"
          ++ lib.optional (
            (recovery.serviceConfig.ReadWritePaths or null) != [ "/run/systemd/resolved.conf.d" ]
          ) "dns-recovery.service must exist and write only /run/systemd/resolved.conf.d"
        )
      )
    ];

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
}
