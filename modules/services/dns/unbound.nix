{
  addresses,
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  localZoneSuffixes = lib.unique (map (r: r.suffix) allAddresses.hostRecords);
  localZones = map (s: ''"${s}." static'') localZoneSuffixes;
  localData = map (r: ''"${r.fqdn}. ${r.rrtype} ${r.ip}"'') allAddresses.hostRecords;
  localDataPtr = map (r: ''"${r.ip} ${r.fqdn}"'') allAddresses.hostRecords;
in
{
  config = lib.mkIf config.services.unbound.enable {
    # The L2 cache is per-host and local: this module requires a valkey instance
    # on the same machine. It is deliberately not shared between hosts -- see
    # the cachedb comment below.
    assertions = [
      {
        assertion = config.services.redis.servers ? "" && config.services.redis.servers."".enable;
        message = ''
          modules/services/dns/unbound.nix needs a host-local valkey for its cachedb
          L2 cache. Enable services.redis.servers."".enable on this host.
        '';
      }
    ];

    services.unbound = {
      # Upstream's default lists 127.0.0.1/::1 as system nameservers, assuming
      # Unbound owns :53. It listens on 5335 behind AdGuard, and resolv.conf
      # cannot name a port.
      resolveLocalQueries = false;

      # nixpkgs builds the cachedb/redis module only when withRedis is set.
      package = pkgs.unbound-with-systemd.override { withRedis = true; };

      localControlSocketPath = "/run/unbound/unbound.ctl";
      settings = {
        server = {
          interface = [
            "127.0.0.1"
            "::1"
          ];
          port = 5335;

          # Enable the cachedb module (second-level cache in valkey). It sits
          # between the in-memory cache and iterative resolution. Quoted: the
          # freeform renderer doesn't quote string values, and unbound reads
          # only the first token of an unquoted value.
          module-config = ''"validator cachedb iterator"'';

          access-control = [
            "127.0.0.0/8 allow"
            "::1/128 allow"
          ];

          # Authoritative internal zones (.lan/.ts) and reverse PTRs projected
          # from the canonical hostRecords relation. Nonexistent names return
          # local NXDOMAIN without leaking to internet root servers.
          local-zone = localZones;
          local-data = localData;
          local-data-ptr = localDataPtr;

          # Performance & Threading (per-host, see addresses/hosts.nix dns.threads).
          # Home QPS doesn't need a thread per core; caches are shared slabhashes,
          # not per-thread, so fewer threads also mean fewer idle event loops.
          num-threads = addresses.dns.threads or 4;
          # *-cache-slabs left unset: auto power-of-2 matching num-threads
          so-reuseport = "yes";

          # Cache Sizing (sized for yirukou's 7.5 GiB RAM alongside 2 GiB tmpfs,
          # AdGuard's 1 GiB Go ceiling, and 512 MiB Valkey L2 cap).
          msg-cache-size = "128m";
          rrset-cache-size = "256m"; # 2x msg-cache-size (docs ratio)

          # Stale-while-revalidate: hold popular records, refresh in background,
          # serve stale instantly on expiry, keep stale entries alive on refresh failure.
          # cache-min-ttl is 0 so dynamic CDN/video records (e.g. googlevideo.com) with
          # short authoritative TTLs are not pinned to stale or drained cache nodes.
          cache-min-ttl = 0;
          cache-max-ttl = 86400; # 1 day max TTL cap
          prefetch = "yes";
          prefetch-key = "yes";
          serve-expired = "yes";
          serve-expired-ttl = 86400; # 1 day stale window (aligned with RFC 8767)
          serve-expired-ttl-reset = "yes";
          # failed refresh -> stale TTL resets to the
          # serve-expired-ttl window (SWR resilience)
          serve-expired-client-timeout = 0; # Serve stale immediately while revalidating
          # serve-expired-reply-ttl stays default 30 (RFC 8767 recommendation)

          # Concurrency (libevent build: no 1024 fd limit)
          outgoing-range = 8192;
          num-queries-per-thread = 4096;

          # Socket buffers: survive spikes on the busy LAN
          # (net.core.rmem_max/wmem_max are already >= 8 MiB on both hosts)
          so-rcvbuf = "4m";
          so-sndbuf = "4m";

          # Prefer the fastest servers; num 3 keeps the three fastest in the
          # candidate band so a hiccuping single server doesn't force retransmits.
          fast-server-permil = 1000;
          fast-server-num = 3;

          # Security Hardening & Privacy
          hide-identity = "yes";
          hide-version = "yes";
          qname-minimisation = "yes";
          aggressive-nsec = "yes";
          harden-glue = "yes";
          harden-dnssec-stripped = "yes";
          harden-below-nxdomain = "yes";

          # Privacy Logging (silent in normal operation, log servfail only)
          verbosity = 0;
          log-queries = "no";
          log-replies = "no";
          log-servfail = "yes";

          # DNS Rebinding Protection (RFC 1918 / RFC 3927 / RFC 4193 / RFC 4291)
          # Note: 100.64.0.0/10 is intentionally excluded for Tailscale/CGNAT space.
          private-address = [
            "10.0.0.0/8"
            "172.16.0.0/12"
            "192.168.0.0/16"
            "169.254.0.0/16"
            "fd00::/8"
            "fe80::/10"
          ];

          # Infrastructure Cache & Resilience
          # Prevent temporary network hiccups/boot races from blacklisting upstreams for 15m.
          infra-host-ttl = 60;
          infra-keep-probing = "yes";

          # Extended statistics (required by prometheus-unbound-exporter for
          # per-query-type counters and recursion time percentiles)
          extended-statistics = "yes";

          # Network & Fragmentation
          edns-buffer-size = 1232;
          do-ip4 = "yes";
          do-ip6 = "yes"; # keeps ::1 loopback listener active
          prefer-ip4 = "yes";
          # WAN has no IPv6 egress. Stop Unbound from querying internet authoritative
          # servers over IPv6 to avoid packet drops, timeouts, and intermittent SERVFAIL.
          do-not-query-address = [ "::/0" ];
          do-udp = "yes";
          do-tcp = "yes";
        };

        # RFC 8806 local copy of the root zone: eliminates ~130-310ms WAN trips
        # to root servers while failing open to iterative hints if unreachable.
        auth-zone = [
          {
            name = ''"."'';
            url = "https://www.internic.net/domain/root.zone";
            zonefile = "root.zone";
            for-downstream = false;
            for-upstream = true;
            fallback-enabled = true;
            zonemd-check = true;
          }
        ];

        # Second-level cache: the host-local valkey, over its unix socket.
        #
        # This must never cross a network link. cachedb speaks to redis
        # synchronously and the thread waiting on it cannot serve other DNS
        # queries, so upstream states that frequent timeouts make unbound
        # "effectively unusable with this backend" (unbound.conf(5), cachedb).
        #
        # redis-expire-records: redis_store SETs with EX = clamped_ttl +
        # serve-expired-ttl (cachedb/redis.c: ttl += cfg->serve_expired_ttl),
        # i.e. TTL + 1d. Keys thus expire exactly when the read side
        # (good_expiry_and_qinfo) would refuse them (older than expiry +
        # serve-expired-ttl). Turning EX off would desync L2 from the 1d stale
        # window and grow the db until the LRU cap.
        cachedb = {
          backend = "redis";
          redis-server-path = config.services.redis.servers."".unixSocket;
          redis-timeout = 100;
          redis-expire-records = "yes";
        };
      };
    };

    # The socket is mode 0660 owned redis:redis, so unbound needs the group to
    # open it (same reason searx joins the redis group).
    users.users.${config.services.unbound.user}.extraGroups = [ "redis" ];

    # unbound's cachedb redis_init probes SET-with-EX only once at startup and
    # never re-checks on reconnect (cachedb/redis.c). If it boots before valkey
    # is up, every store falls back to plain SET for the process lifetime -- no
    # key TTLs, LRU-only eviction. Pull and order after redis.service so
    # redis_init succeeds.
    systemd.services.unbound = {
      wants = [
        "network-online.target"
        "redis.service"
      ];
      after = [
        "network-online.target"
        "redis.service"
      ];
    };
  };
}
