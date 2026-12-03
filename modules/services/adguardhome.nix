{
  addresses,
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (allAddresses) baseDomain legacyDomain;
  hasCertificate = config.security.acme.certs ? ${baseDomain};
  yirukouLan = allAddresses.hosts.yirukou.network.lan.ipv4.host;
  yifuwuqi = allAddresses.hosts.yifuwuqi;
  yifuwuqiLan = yifuwuqi.network.lan.ipv4.host;

  mkRewrite =
    host: alias:
    let
      answer = lib.attrByPath alias.path null host;
    in
    lib.optional (answer != null) {
      domain = "${host.hostName}.${alias.suffix}";
      inherit answer;
      enabled = true;
    };
  hostRewrites = lib.concatMap (
    host: lib.concatMap (alias: mkRewrite host alias) allAddresses.aliases
  ) (builtins.attrValues allAddresses.hosts);
in
{
  # https://github.com/AdguardTeam/AdGuardHome/wiki/Configuration#configuration-file
  services.adguardhome = {
    enable = true;
    package = pkgs.adguardhome;
    mutableSettings = false;
    settings = {

      http = {
        # Admin UI is loopback-only: yirukou reaches its own through nginx
        # (adguardhome.aset.love), yifuwuqi's is managed through an SSH tunnel.
        address = "127.0.0.1:${
          toString allAddresses.hosts.${config.networking.hostName}.services.adguardhome.port
        }";
        session_ttl = "12h";
        doh = lib.mkIf hasCertificate {
          # nginx terminates TLS before forwarding to the loopback web listener.
          insecure_enabled = true;
          routes = [
            "GET /dns-query"
            "POST /dns-query"
            "GET /dns-query/{ClientID}"
            "POST /dns-query/{ClientID}"
          ];
        };
      };

      dns = {
        # Per-host, see addresses.nix. A wildcard entry must not be combined
        # with specific addresses: only the plain-DNS listeners set
        # SO_REUSEADDR, so the TLS listener would fail to bind both.
        # Exposure is gated per interface by the host firewall.
        bind_hosts = allAddresses.hosts.${config.networking.hostName}.services.adguardhome.dnsBindHosts;

        # Forward everything to local Unbound
        upstream_dns = [ "[::1]:5335" ];
        fallback_dns = [ "127.0.0.1:5335" ];

        bootstrap_prefer_ipv6 = false;
        bootstrap_dns = [
          "[::1]:5335"
          "127.0.0.1:5335"
        ];
        local_ptr_upstreams = [
          "[::1]:5335"
          "127.0.0.1:5335"
        ];

        # load_balance: weighted random algorithm to select the best upstream server.
        # parallel: Parallel queries to all configured upstream servers to speed up resolving.
        # fastest_addr: It finds an IP address with the lowest latency and returns this IP address in DNS response.
        # upstream_mode = "parallel";

        safebrowsing_enabled = false;
        parental_enabled = false;
        safesearch_enabled = false;

        edns_client_subnet = {
          enabled = true;
          use_custom = true;
          custom_ip = "200.20.186.76";
        };
        ecs_use_subnet_opt = true;
        ratelimit = 0; # no per-client rate limit

        # Edge quick cache (AGH) in front of the slow-but-huge unbound+valkey
        # resolver. AGH answers the hot working set from RAM in ~sub-ms; the
        # cache is keyed per (qname,qtype,DO).
        cache_enabled = true;
        cache_size = 67108864; # 64 MiB (default is 4 MiB)
        # cache_ttl_max caps stored AND served TTLs at 5m (dnsproxy clamps
        # every upstream response via setMinMaxTTL), so a hot name re-queries
        # unbound ~every 300s. Unbound and valkey respect upstream TTLs without
        # artificial minimum floors (cache-min-ttl = 0), preventing CDN edge
        # staleness.
        cache_ttl_max = 300;
        # Optimistic refresh: on expiry AGH serves the stale answer (with TTL
        # cache_optimistic_answer_ttl) and re-resolves in the background on
        # EVERY expired hit, so client latency stays ~0. max_age is NOT a
        # refresh cadence: it only bounds how long a *failed* refresh may
        # still be served past expiry (only matters when local unbound is
        # down). 1h instead of the 12h default -- this is a short edge cache.
        cache_optimistic = true;
        cache_optimistic_answer_ttl = "30s";
        cache_optimistic_max_age = "1h";
        enable_dnssec = true;
        ipv6_disabled = false;
        max_goroutines = 1000;
        upstream_timeout = "2s";
        serve_http3 = true;
        # Nix YAML: omitted bools unmarshal false; AGH then forwards DDR to Unbound.
        handle_ddr = true;
      };

      filtering = {
        blocking_mode = "custom_ip";
        blocking_ipv4 = addresses.network.sinkhole.ipv4.host;
        blocking_ipv6 = addresses.network.sinkhole.ipv6.host;
        blocked_response_ttl = 60;

        rewrites = [
          {
            domain = "smb.${legacyDomain}";
            answer = yifuwuqiLan;
            enabled = true;
          }
          {
            domain = "ssh.${legacyDomain}";
            answer = yifuwuqiLan;
            enabled = true;
          }
          {
            domain = "*.${legacyDomain}";
            answer = yirukouLan;
            enabled = true;
          }
          {
            domain = legacyDomain;
            answer = yirukouLan;
            enabled = true;
          }
          {
            domain = "smb.${baseDomain}";
            answer = yifuwuqiLan;
            enabled = true;
          }
          {
            domain = "ssh.${baseDomain}";
            answer = yifuwuqiLan;
            enabled = true;
          }
          {
            domain = "*.${baseDomain}";
            answer = yirukouLan;
            enabled = true;
          }
          {
            domain = baseDomain;
            answer = yirukouLan;
            enabled = true;
          }
        ]
        ++ hostRewrites;
      };

      filters = [
        {
          id = 1;
          url = "https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt";
          name = "AdGuard Home Default Filter";
          enabled = false;
        }
        {
          id = 2;
          url = "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/pro.txt";
          name = "Hagezi Multi PRO";
          enabled = true;
        }
        {
          id = 3;
          url = "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/pro.plus.txt";
          name = "Hagezi Multi PRO++";
          enabled = false;
        }
        {
          id = 4;
          url = "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/tif.txt";
          name = "Hagezi TIF";
          enabled = true;
        }
      ];

      user_rules = [ "||api.miwifi.com^" ];

      tls = lib.mkIf hasCertificate {
        enabled = true;
        server_name = "dns.${baseDomain}";
        port_https = addresses.services.adguardhome.dohPort;
        port_dns_over_tls = 853;
        port_dns_over_quic = 853;

        # Use the centralized ACME wildcard certificates
        certificate_path = "/var/lib/acme/${baseDomain}/fullchain.pem";
        private_key_path = "/var/lib/acme/${baseDomain}/key.pem";

        # Enable all secure DNS protocols
        serve_plain_dns = true;
        strict_sni_check = false;
      };

      log = {
        enabled = true;
        file = "";
      };

      querylog = {
        enabled = true;
        file_enabled = false;
        interval = "24h";
        size_memory = 50000; # entries (the real retention knob with file_enabled = false)
      };

      statistics = {
        enabled = true;
        interval = "720h";
      };
    };
  };

  systemd.services.adguardhome = {
    # Private LAN rewrites stay out of the public repo and Nix store
    # (docs/src/services/dns-and-proxy.md). A missing file skips cleanly.
    #
    # Never `yq -i`: in-place mode rewrites through a temp file and calls
    # fchownat to restore ownership, and this unit's seccomp filter excludes
    # @chown (upstream sets "~@privileged"), so the process dies on SIGSYS and
    # preStart aborts with it. Merging to stdout and writing through the
    # existing inode keeps both the ownership and the filter untouched.
    preStart = lib.mkAfter ''
      rewrites=/persist/keys/adguardhome/rewrites.yaml
      if [ -r "$rewrites" ]; then
        merged=$(
          ${lib.getExe pkgs.yq-go} \
            '.filtering.rewrites += ((load("'"$rewrites"'") // []) | map({"enabled": true} * .))' \
            "$STATE_DIRECTORY/AdGuardHome.yaml"
        )
        printf '%s\n' "$merged" > "$STATE_DIRECTORY/AdGuardHome.yaml"
      fi
    '';

    bindsTo = lib.optional config.services.unbound.enable "unbound.service";
    partOf = lib.optional config.services.unbound.enable "unbound.service";
    wants = [
      "network-online.target"
      "unbound.service"
    ];
    after = [
      "network-online.target"
      "unbound.service"
    ]
    ++ (lib.optional config.services.tailscale.enable "tailscaled.service");

    environment = {
      GOMEMLIMIT = "2560MiB";
    };
  };
}
