{
  addresses,
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (allAddresses) baseDomain;
  hasCertificate = config.security.acme.certs ? ${baseDomain};
  yirukouLan = allAddresses.hosts.yirukou.network.lan.ipv4.host;
  yifuwuqiLan = allAddresses.hosts.yifuwuqi.network.lan.ipv4.host;
  unboundPort = toString config.services.unbound.settings.server.port;
  unboundUpstreams = [
    "[::1]:${unboundPort}"
    "127.0.0.1:${unboundPort}"
  ];
in
{
  config = lib.mkIf config.services.adguardhome.enable {
    # https://github.com/AdguardTeam/AdGuardHome/wiki/Configuration#configuration-file
    services.adguardhome = {
      package = pkgs.adguardhome;
      mutableSettings = false;
      settings = {

        http = {
          # Admin UI is loopback-only: yirukou reaches its own through nginx
          # (adguardhome.aset.love).
          address = "127.0.0.1:${toString addresses.services.adguardhome.port}";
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
          # Per-host, see addresses/hosts.nix. A wildcard entry must not be combined
          # with specific addresses: only the plain-DNS listeners set
          # SO_REUSEADDR, so the TLS listener would fail to bind both.
          # Exposure is gated per interface by the host firewall.
          bind_hosts = addresses.services.adguardhome.dnsBindHosts;

          # Forward everything to local Unbound; no fallback_dns pointing at the
          # same PID (retrying the same failing Unbound doubles timeout latency).
          upstream_dns = unboundUpstreams;
          fallback_dns = [ ];

          bootstrap_prefer_ipv6 = false;
          bootstrap_dns = unboundUpstreams;
          use_private_ptr_resolvers = true;
          local_ptr_upstreams = unboundUpstreams;
          trusted_proxies = [
            "127.0.0.1/32"
            "::1/128"
          ];

          safebrowsing_enabled = false;
          parental_enabled = false;
          safesearch_enabled = false;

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
          # EVERY expired hit, so client latency stays ~0. max_age bounds how
          # long a *failed* refresh may still be served past expiry while local
          # unbound restarts.
          cache_optimistic = true;
          cache_optimistic_answer_ttl = "30s";
          cache_optimistic_max_age = "1h";
          enable_dnssec = true;
          ipv6_disabled = false;
          max_goroutines = 1000;
          # Accommodate ~130-310ms ISP root/TLD RTT + QNAME minimisation + DNSSEC chains.
          upstream_timeout = "5s";
          # nginx terminates DoH over TCP (:443 and :3443); UDP :3443 is closed.
          serve_http3 = false;
          # Nix YAML: omitted bools unmarshal false; AGH then forwards DDR to Unbound.
          handle_ddr = true;
        };

        filtering = {
          blocking_mode = "custom_ip";
          blocking_ipv4 = addresses.network.sinkhole.ipv4.host;
          blocking_ipv6 = addresses.network.sinkhole.ipv6.host;
          blocked_response_ttl = 60;

          # Internal .lan/.ts host records and PTRs live authoritatively in
          # Unbound. Only split-horizon baseDomain routes and out-of-store
          # private rewrites stay here.
          rewrites = [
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
          ];
        };

        filters = [
          {
            id = 2;
            url = "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/adblock/pro.txt";
            name = "Hagezi Multi PRO";
            enabled = true;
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
      # Private LAN rewrites stay out of the public repo and Nix store.
      # A missing file skips cleanly.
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

      # Loose coupling (wants/after, not bindsTo/partOf): an Unbound restart
      # must not tear down AdGuard Home or defeat cache_optimistic_max_age.
      wants = [
        "network-online.target"
      ]
      ++ lib.optional config.services.unbound.enable "unbound.service";
      after = [
        "network-online.target"
      ]
      ++ lib.optional config.services.unbound.enable "unbound.service"
      ++ lib.optional config.services.tailscale.enable "tailscaled.service";

      environment = {
        GOMEMLIMIT = "1024MiB";
      };
    };
  };
}
