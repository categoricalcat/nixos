{
  lib,
  pkgs,
  allAddresses,
  config,
  ...
}:

let
  secretDir = "/run/searx-secret";
  secretEnv = "${secretDir}/env";
  searxng = allAddresses.hosts.${config.networking.hostName}.services.searxng;
in
{
  config = lib.mkIf config.services.searx.enable {
    # The local valkey's unix socket is owned redis:redis mode 660; searx needs
    # group access to use it (rate-limiter keys live on logical db 1).
    users.users.searx.extraGroups = [ "redis" ];

    services.searx = {
      # Patch four upstream bugs:
      # 1. duckduckgo sets Content-Type explicitly on POST; curl_cffi then emits
      #    Content-Type before Content-Length, triggering DuckDuckGo HTTP 202
      #    CAPTCHA on every request (removing it lets curl_cffi emit standard
      #    Content-Length -> Content-Type order).
      # 2. duckduckgo_extra.fetch_vqd hardcodes timeout=2, failing >50% over Tor.
      # 3. bing_news passes empty HTTP 200 bodies to lxml, failing with parsing error.
      # 4. json_engine iterates `results_query` without guarding JSON `null`
      #    (e.g. wallstreetcn zero-hit `items: null`), crashing with TypeError.
      # 5. bing never sends cc=cn (upstream claims Bing sends junk for it; live
      #    probes show Chinese queries return zero results without it) and routes
      #    locale-less CJK queries to the CN market (IP geolocation otherwise
      #    serves them to a zero-result market).
      # 6. brave serves click-cloak URLs ("/go/v1/<token>") in its JSON payload,
      #    which SearXNG emits as dead "http:///go/v1/..." links; absolutize them
      #    (resolving each cloak costs one extra fetch per result and would blow
      #    the engine's timeout budget over Tor).
      package = pkgs.searxng.overridePythonAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace searx/engines/duckduckgo.py \
            --replace-fail $'            "Content-Type": "application/x-www-form-urlencoded",\n' ""
          substituteInPlace searx/engines/duckduckgo_extra.py \
            --replace-fail $'        impersonate=params["impersonate"],\n        timeout=2,' '        impersonate=params["impersonate"],'
          substituteInPlace searx/engines/bing_news.py \
            --replace-fail '    dom = resp.html()' $'    if not resp.text.strip():\n        return results\n\n    dom = resp.html()'
            substituteInPlace searx/engines/json_engine.py \
              --replace-fail '    for result in rs:' $'    if not rs:\n        return results\n\n    for result in rs:'
            # Upstream comment claims Bing sends junk for cc=cn, but live probes
            # show the opposite: without cc=cn, Chinese queries on www.bing.com
            # return zero results (li.b_no). Setting cc=cn restores 10 results.
            substituteInPlace searx/engines/bing.py \
              --replace-fail 'if cc and cc not in ("us", "cn", "ru"):' 'if cc and cc not in ("us", "ru"):'
            # With no request locale Bing routes by IP geolocation, and
            # Chinese-script queries return zero results (li.b_no) from a
            # non-CN market; send them to the CN market when none was picked.
            substituteInPlace searx/engines/bing.py \
              --replace-fail '    params["url"] = f"{base_url}/search?{urlencode(query_params)}"' $'    if (not engine_region or engine_region == "clear") and any(ord(c) >= 0x2E80 for c in query):\n        query_params["setlang"] = "zh"\n        query_params["cc"] = "cn"\n    params["url"] = f"{base_url}/search?{urlencode(query_params)}"'
            substituteInPlace searx/engines/brave.py \
              --replace-fail 'def parse_search_result(result: dict[str, t.Any]) -> MainResult:' $'def _absolutize_cloak(url: str | None) -> str:\n    if url and url.startswith("/"):\n        return base_url.rstrip("/") + url\n    return url or ""\n\n\ndef parse_search_result(result: dict[str, t.Any]) -> MainResult:'
            substituteInPlace searx/engines/brave.py \
              --replace-fail '        url=result.get("url", ""),' '        url=_absolutize_cloak(result.get("url")),'
            substituteInPlace searx/engines/brave.py \
              --replace-fail '        url=result.get("url"),' '        url=_absolutize_cloak(result.get("url")),'
        '';
      });
      environmentFile = secretEnv;

      settings = {
        # Rate-limiter keys live in logical db 1 of the host-local valkey.
        valkey.url = "unix://${config.services.redis.servers."".unixSocket}?db=1";

        general = {
          instance_name = "yi search";
          debug = false;
          privacypolicy_url = false;
          donation_url = false;
          contact_url = false;
          enable_metrics = false;
        };

        server = {
          # Firecrawl reaches this from its container via host.containers.internal
          # (the podman bridge gateway, not loopback), so it cannot bind loopback.
          # The firewall scopes exposure: eno1 allows only the gateway ingress and
          # Loki; tailscale0 has its own port list; containers get an explicit rule.
          bind_address = "0.0.0.0";
          inherit (searxng) port;
          # `searx-init.service` runs envsubst over this YAML and loads
          # `EnvironmentFile=/run/searx-secret/env`, so `$SEARXNG_SECRET` here is
          # replaced with the runtime-generated value before SearXNG starts.
          secret_key = "$SEARXNG_SECRET";
          base_url = "https://${searxng.domain}/";
          image_proxy = true;
          limiter = false;
          public_instance = false;
          method = "GET";
        };

        search = {
          safe_search = 0;
          autocomplete = "duckduckgo";
          autocomplete_min = 2;
          # JSON enabled for scripted clients.
          formats = [
            "html"
            "json"
          ];
          # Behind Tor, a timeout or CAPTCHA/403/429 belongs to one exit circuit,
          # not the host IP. Disable transient fail bans so the next request can
          # immediately use a fresh pool circuit, and keep exhausted-retry
          # suspension windows short (upstream defaults: Captcha 3600s, CF 15d).
          ban_time_on_fail = 0;
          max_ban_time_on_fail = 0;
          suspended_times = {
            SearxEngineAccessDenied = 30;
            SearxEngineCaptcha = 60;
            SearxEngineTooManyRequests = 30;
            cf_SearxEngineCaptcha = 60;
            cf_SearxEngineAccessDenied = 60;
            recaptcha_SearxEngineCaptcha = 60;
          };
        };

        ui = {
          default_theme = "simple";
          theme_args.simple_style = "auto";
          infinite_scroll = true;
          query_in_title = true;
          center_alignment = true;
        };

        outgoing = {
          # Route all outbound requests through Tor's SOCKS proxy.
          # `socks5h` resolves DNS through Tor too, which is essential for
          # bypassing DNS-based censorship. This lets us re-enable engines
          # that were previously blocked/rate-limited from this server IP.
          #
          # Intentionally NOT setting `using_tor_proxy = true`: that flag
          # makes SearXNG perform a real Tor handshake at startup and refuse
          # to start otherwise. systemd marks `tor.service` active the moment
          # the daemon launches, NOT when bootstrap (consensus + circuit
          # build) completes, so SearXNG would race Tor on cold boot and
          # crash with "Invalid network configuration". Leaving it off lets
          # SearXNG boot without blocking multi-user.target while Tor finishes
          # bootstrapping.
          #
          # `proxies` is the curl_cffi pattern map -- the awkward attribute name
          # `all://` must be quoted because of `:` and `//`. Four distinct dummy
          # credentials trigger Tor's default `IsolateSOCKSAuth`, giving SearXNG's
          # round-robin cycle four independent exit circuits per engine.
          proxies = {
            "all://" = map (n: "socks5h://pool${toString n}:x@127.0.0.1:9050") (lib.range 1 4);
          };
          # 10s covers normal Tor RTT (0.5-5s) while failing stalled circuits fast
          # enough for firecrawl-mcp's single retry to finish inside its timeout.
          request_timeout = 10.0;
          max_request_timeout = 15.0;
          retries = 1;
          pool_connections = 100;
          pool_maxsize = 15;
          enable_http2 = true;
          # Dedicated named network per engine (referenced by string in
          # engines.nix) decouples brave.news from brave's SuspendedStatus,
          # rotates across all 4 Tor circuits on 403/429 (plus 202 for
          # DuckDuckGo's CAPTCHA challenge) within one search, and avoids
          # SearXNG's settings_loader.update_dict TypeError when overriding
          # brave.news's upstream string `network: brave` with a dict.
          networks =
            lib.genAttrs
              [
                "brave-tor"
                "brave.news-tor"
                "duckduckgo-tor"
                "duckduckgo news-tor"
              ]
              (name: {
                retries = 3;
                retry_on_http_error = [
                  403
                  429
                ]
                ++ lib.optional (lib.hasPrefix "duckduckgo" name) 202;
              })
            // {
              # Selective clearnet bypass for engines whose CN endpoints timeout
              # or return empty/blocked bodies over Tor. searx.network.initialize
              # (`new_network`) does a shallow dict update over default_params, so
              # `proxies = { }` replaces `all://` for engines referencing this
              # network only.
              direct.proxies = { };
            };
        };

        engines = (import ./engines.nix) ++ (import ./custom-engines.nix);

        enabled_plugins = [
          "Basic Calculator"
          "Hash plugin"
          "Open Access DOI rewrite"
          "Unit converter plugin"
          # "Tracker URL remover" disabled - upstream issue searxng/searxng#4951:
          # the per-result SQLite cache at /tmp/sxng_cache_DATA_CACHE.db locks
          # itself readonly under our hardened systemd unit and spams every
          # query with sqlite3.OperationalError. Scripted search results don't
          # need utm_* stripping anyway.
        ];
      };
    };

    systemd.services = {
      # Generate a fresh runtime secret before each start. Rotating it is
      # acceptable here because it only signs limiter / image-proxy tokens.
      #
      # The upstream NixOS searx module wires `services.searx.environmentFile`
      # into both `searx-init.service` (envsubst) and `searx.service`, so this
      # unit must finish before either of them, otherwise EnvironmentFile= fails
      # on first boot and `searx-init` never writes /run/searx/settings.yml.
      searx-secret-init = {
        description = "Generate runtime SearXNG secret_key";
        wantedBy = [
          "searx-init.service"
          "searx.service"
        ];
        before = [
          "searx-init.service"
          "searx.service"
        ];
        serviceConfig.Type = "oneshot";
        script = ''
          install -d -m 0750 -o root -g searx ${secretDir}
          umask 077
          printf 'SEARXNG_SECRET=%s\n' \
            "$(${lib.getExe pkgs.openssl} rand -hex 32)" \
            > ${secretEnv}
          chown root:searx ${secretEnv}
          chmod 0440 ${secretEnv}
        '';
      };

      # Ordering against searx-secret-init is handled by that unit's
      # `before`/`wantedBy` above. `using_tor_proxy` is off, so SearXNG starts
      # cleanly as soon as network-online, tor, and local valkey are up without
      # waiting on an external Tor circuit probe (Type=simple adds ~0s to boot).
      # SyslogLevel=err ensures SearXNG's own errors are clearly distinguished in
      # the journal.
      searx = {
        wants = [
          "network-online.target"
          "tor.service"
          "redis.service"
        ];
        after = [
          "network-online.target"
          "tor.service"
          "redis.service"
        ];
        # Upstream NixOS searx.nix sets restartTriggers only on uwsgi, not the
        # non-uwsgi unit; trigger a restart whenever settings.yml changes.
        restartTriggers = [
          (builtins.toJSON config.services.searx.settings)
        ];
        serviceConfig.SyslogLevel = "err";
      };
    };
  };
}
