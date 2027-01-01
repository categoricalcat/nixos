# Full-stack VM integration check for the arr package: real Servarr daemons,
# Bazarr Dynaconf wiring, arr-reconcile, custom Cardigann parser, and
# qBittorrent 5.x [WebUI] host validation with matching ports and a mismatched proxy.
{
  sopsNix,
  arrPackage ? null,
  torrentIndexerPackage ? null,
}:
let
  prowlarrDomain = "prowlarr.example.invalid";
  ports = {
    radarr = 24878;
    sonarr = 24989;
    lidarr = 24686;
    readarr = 24787;
    bazarr = 24767;
    prowlarr = 24696;
    torrentIndexer = 24181;
    seerr = 24055;
    jellyfin = 24096;
    qbittorrent = 24080;
    flaresolverr = 24191;
    flaresolverrInternal = 8191;
    gluetun = 8889;
    gluetunInternal = 8888;
    slskd = 24530;
    slskdListen = 2234;
    bitmagnet = 24333;
    bitmagnetInternal = 3333;
  };
in
{
  name = "arr-vm";

  nodes.arr =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      qbtImage = config.yi.services.arr.services.qbittorrent.imageStream;
      stubScript = pkgs.writeText "arr-vm-stubs.py" ''
        import http.server
        import json
        import threading

        RESULT = {
            "results": [{
                "title": "Matrix (1999) Bluray 1080p Dual Audio (brazilian)",
                "original_title": "Matrix",
                "details": "https://example.invalid/matrix",
                "magnet_link": "magnet:?xt=urn:btih:8cc4fdc2c777d1464d9043397309f45859b9297b",
                "info_hash": "8cc4fdc2c777d1464d9043397309f45859b9297b",
                "date": "2016-09-02T06:28:49Z",
                "size": "2.03 GB",
                "seed_count": 3,
                "leech_count": 1,
                "imdb": "https://www.imdb.com/title/tt0133093/",
            }],
            "count": 1,
        }

        TORZNAB_CAPS = b"""<?xml version="1.0" encoding="UTF-8"?>
        <caps>
          <server title="bitmagnet"/>
          <limits max="100" default="100"/>
          <searching>
            <search available="yes" supportedParams="q"/>
            <tv-search available="yes" supportedParams="q,imdbid,tmdbid,season,ep"/>
            <movie-search available="yes" supportedParams="q,imdbid,tmdbid"/>
            <music-search available="yes" supportedParams="q"/>
            <book-search available="yes" supportedParams="q"/>
          </searching>
          <categories>
            <category id="2000" name="Movies"/>
            <category id="3000" name="Audio"/>
            <category id="5000" name="TV"/>
            <category id="7000" name="Books"/>
          </categories>
        </caps>"""

        TORZNAB_RSS = b"""<?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
          <channel>
            <title>bitmagnet</title>
            <item>
              <title>Matrix (1999) 1080p BluRay</title>
              <guid>8cc4fdc2c777d1464d9043397309f45859b9297b</guid>
              <pubDate>Fri, 02 Sep 2016 06:28:49 +0000</pubDate>
              <size>2179695902</size>
              <enclosure url="magnet:?xt=urn:btih:8cc4fdc2c777d1464d9043397309f45859b9297b" length="2179695902" type="application/x-bittorrent"/>
              <torznab:attr name="category" value="2000"/>
              <torznab:attr name="seeders" value="5"/>
              <torznab:attr name="peers" value="6"/>
              <torznab:attr name="infohash" value="8cc4fdc2c777d1464d9043397309f45859b9297b"/>
            </item>
          </channel>
        </rss>"""

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == "/torznab" or self.path.startswith("/torznab?"):
                    query = self.path[len("/torznab"):]
                    self.send_response(301)
                    self.send_header("Location", "/torznab/" + query)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if self.path.startswith("/torznab/"):
                    body = TORZNAB_CAPS if "t=caps" in self.path else TORZNAB_RSS
                    self.send_response(200)
                    self.send_header("Content-Type", "application/xml; charset=utf-8")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return
                body = json.dumps(RESULT if self.path.startswith("/indexers/") else {"status": "ok"}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                if length:
                    self.rfile.read(length)
                body = json.dumps({"status": "ok", "version": "3.3.21"}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        for port in (${toString ports.torrentIndexer}, ${toString ports.flaresolverr}, ${toString ports.bitmagnet}):
            srv = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
            threading.Thread(target=srv.serve_forever, daemon=True).start()

        threading.Event().wait()
      '';
    in
    {
      imports = [
        sopsNix.nixosModules.sops
        ./module.nix
      ];

      virtualisation = {
        cores = 4;
        diskSize = 4096;
        podman.enable = true;
        # Seven Servarr .NET daemons plus Jellyfin and qBittorrent; 3072 MiB
        # OOM-killed the guest under CI load after the nixpkgs .NET bump.
        memorySize = 4096;
      };
      # Avoid python3.14-doc sphinx 9.2 failure (missing tools/static/search_scorer.js).
      documentation.doc.enable = false;
      # Bazarr's tzlocal warns on every start without /etc/localtime.
      time.timeZone = "UTC";
      networking = {
        hostName = "arr";
        useNetworkd = true;
        useDHCP = false;
        firewall.enable = false;
      };

      yi.services.arr = {
        localIndexersOnly = true;
        enable = true;
        package = arrPackage;
        systemdHardening = (import ../hardening).baseline;
        services = {
          radarr.port = ports.radarr;
          sonarr.port = ports.sonarr;
          lidarr.port = ports.lidarr;
          readarr.port = ports.readarr;
          bazarr.port = ports.bazarr;
          prowlarr = {
            port = ports.prowlarr;
            domain = prowlarrDomain;
          };
          torrentIndexer = {
            package = torrentIndexerPackage;
            port = ports.torrentIndexer;
          };
          seerr.port = ports.seerr;
          jellyfin.port = ports.jellyfin;
          qbittorrent.port = ports.qbittorrent;
          flaresolverr = {
            port = ports.flaresolverr;
            internalPort = ports.flaresolverrInternal;
          };
          gluetun = {
            port = ports.gluetun;
            internalPort = ports.gluetunInternal;
          };
          slskd = {
            port = ports.slskd;
            listenPort = ports.slskdListen;
          };
          bitmagnet = {
            port = ports.bitmagnet;
            internalPort = ports.bitmagnetInternal;
          };
        };
      };

      # Container and external-fetch units are stubbed or tested separately; keep
      # real Servarr, Bazarr, and arr-reconcile units from ./module.nix intact.
      virtualisation.oci-containers.containers = lib.mkForce { };
      services = {
        # No upstream network access inside the VM test sandbox.
        recyclarr.enable = lib.mkForce false;
        # Seerr overlay is tested standalone in the arr package checkPhase.
        seerr.enable = lib.mkForce false;
        prowlarr.settings.log.consolelevel = "Warn";
        radarr.settings.log.consolelevel = "Warn";
        sonarr.settings.log.consolelevel = "Warn";
        lidarr.settings.log.consolelevel = "Warn";
        readarr.settings.log.consolelevel = "Warn";
      };

      sops = {
        age.keyFile = "/run/test-sops/age-key.txt";
        defaultSopsFile = "/run/test-sops/secrets.yaml";
        useSystemdActivation = true;
        validateSopsFiles = false;
      };

      systemd = {

        # OCI containers and Seerr/VPN/Soularr timers stay disabled in the offline VM.
        timers = {
          "restart-gluetun".enable = lib.mkForce false;
          "qbittorrent-trackers".enable = lib.mkForce false;
          soularr.enable = lib.mkForce false;
          bitmagnet-prune.enable = lib.mkForce false;
        };
        services = {
          "podman-gluetun".enable = lib.mkForce false;
          "podman-qbittorrent".enable = lib.mkForce false;
          "podman-flaresolverr".enable = lib.mkForce false;
          "podman-torrent-indexer-valkey".enable = lib.mkForce false;
          "podman-torrent-indexer".enable = lib.mkForce false;
          "podman-slskd".enable = lib.mkForce false;
          "podman-bitmagnet".enable = lib.mkForce false;
          "podman-bitmagnet-db".enable = lib.mkForce false;
          bitmagnet-prune.enable = lib.mkForce false;
          soularr.enable = lib.mkForce false;
          "restart-gluetun".enable = lib.mkForce false;
          "qbittorrent-trackers".enable = lib.mkForce false;
          seerr.enable = lib.mkForce false;

          arr-test-sops-seed = {
            wantedBy = [ "sops-install-secrets.service" ];
            after = [ "local-fs.target" ];
            before = [
              "sops-install-secrets.service"
              "sysinit.target"
            ];
            unitConfig.DefaultDependencies = false;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            path = [
              pkgs.age
              pkgs.sops
            ];
            script = ''
              mkdir -p /run/test-sops
              chmod 700 /run/test-sops
              age-keygen -o /run/test-sops/age-key.txt 2>/dev/null
              pub=$(age-keygen -y /run/test-sops/age-key.txt)
              # Synthetic test-only secrets (never real keys).
              printf '%s\n' \
                'arr:' \
                '  radarr_api_key: "a1111111111111111111111111111111"' \
                '  sonarr_api_key: "b2222222222222222222222222222222"' \
                '  lidarr_api_key: "c3333333333333333333333333333333"' \
                '  readarr_api_key: "d4444444444444444444444444444444"' \
                '  prowlarr_api_key: "e5555555555555555555555555555555"' \
                'services:' \
                '  proton:' \
                '    wireguard_private_key: "test-wireguard-key"' \
                '  slskd:' \
                '    username: "test-slskd-user"' \
                '    password: "test-slskd-password"' \
                '    api_key: "f6666666666666666666666666666666"' > /run/test-sops/plain.yaml
              sops --encrypt --age "$pub" /run/test-sops/plain.yaml > /run/test-sops/secrets.yaml
              rm -f /run/test-sops/plain.yaml
              chmod 600 /run/test-sops/age-key.txt /run/test-sops/secrets.yaml
            '';
          };

          arr-test-stubs = {
            wantedBy = [ "multi-user.target" ];
            before = [
              "prowlarr.service"
              "arr-reconcile.service"
            ];
            serviceConfig.ExecStart = "${lib.getExe pkgs.python3} ${stubScript}";
          };

          # Keep a remapped proxy for the negative port-mismatch case.
          arr-test-qbittorrent = {

            wantedBy = [ "multi-user.target" ];
            before = [ "arr-reconcile.service" ];
            # Reproduce LinuxServer's XDG layout before testing the image switch.
            environment = {
              HOME = "/var/lib/test-qbt";
              XDG_CONFIG_HOME = "/var/lib/test-qbt";
              XDG_DATA_HOME = "/var/lib/test-qbt";
            };
            preStart = ''
              conf=/var/lib/test-qbt/qBittorrent/qBittorrent.conf
              mkdir -p "$(dirname "$conf")"
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI LocalHostAuth false
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI HostHeaderValidation true
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI ServerDomains '"localhost;127.0.0.1"'
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI AuthSubnetWhitelistEnabled true
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI AuthSubnetWhitelist "127.0.0.1/32"
            '';
            serviceConfig = {
              StateDirectory = "test-qbt";
              ExecStart = "${lib.getExe' pkgs.qbittorrent-nox "qbittorrent-nox"} --webui-port=${toString ports.qbittorrent} --confirm-legal-notice";
            };
          };

          # Exercise the same dependency edges in a network-free namespace.
          arr-vpn-fixture.serviceConfig = {
            Type = "exec";
            ExecStart = "${lib.getExe' pkgs.coreutils "sleep"} infinity";
            ExecStartPre = "${lib.getExe' pkgs.coreutils "test"} -e /run/arr-vpn-ready";
            PrivateNetwork = true;
          };
          arr-vpn-client = {
            bindsTo = [ "arr-vpn-fixture.service" ];
            after = [ "arr-vpn-fixture.service" ];
            partOf = [ "arr-vpn-fixture.service" ];
            unitConfig.JoinsNamespaceOf = "arr-vpn-fixture.service";
            serviceConfig = {
              Type = "exec";
              PrivateNetwork = true;
              ExecStart = "${lib.getExe' pkgs.coreutils "sleep"} infinity";
            };
          };
          arr-test-qbt-proxy = {
            after = [ "arr-test-qbittorrent.service" ];
            requires = [ "arr-test-qbittorrent.service" ];
            wantedBy = [ "multi-user.target" ];
            before = [ "arr-reconcile.service" ];
            serviceConfig.ExecStart = "${lib.getExe pkgs.socat} TCP-LISTEN:8080,bind=127.0.0.1,reuseaddr,fork TCP:127.0.0.1:${toString ports.qbittorrent}";
          };
        };
      };

      environment.systemPackages = [
        config.yi.services.arr.cliPackage
        pkgs.util-linux
        (pkgs.writeShellApplication {
          name = "arr-test-load-qbt";
          runtimeInputs = [ pkgs.podman ];
          text = ''
            ${qbtImage} | podman load
            podman tag ${qbtImage.imageName}:${qbtImage.imageTag} localhost/arr-test:latest
          '';
        })
        pkgs.curl
        pkgs.jq
        pkgs.python3
      ];
    };

  testScript = ''
    import datetime as dt
    import json
    import shlex
    import textwrap

    KEYS = {
        "radarr": "a1111111111111111111111111111111",
        "sonarr": "b2222222222222222222222222222222",
        "lidarr": "c3333333333333333333333333333333",
        "readarr": "d4444444444444444444444444444444",
        "prowlarr": "e5555555555555555555555555555555",
    }

    def api(url: str, key: str, method: str = "GET", payload=None):
        py = (
            "import json, sys, urllib.request; "
            "data = None if len(sys.argv) < 5 else sys.argv[4].encode(); "
            "req = urllib.request.Request(sys.argv[1], data=data, method=sys.argv[3], "
            "headers={'X-Api-Key': sys.argv[2], 'Content-Type': 'application/json'}); "
            "resp = urllib.request.urlopen(req, timeout=15); "
            "raw = resp.read().decode(); "
            "print(raw or 'null')"
        )
        args = [url, key, method]
        if payload is not None:
            args.append(json.dumps(payload))
        quoted = " ".join(json.dumps(a) for a in args)
        return json.loads(arr.succeed(f"python3 -c {json.dumps(py)} {quoted}"))

    start_all()
    arr.wait_for_unit("sops-install-secrets.service")
    arr.wait_for_unit("arr-test-stubs.service")
    arr.wait_for_unit("arr-test-qbt-proxy.service")
    arr.wait_for_open_port(${toString ports.qbittorrent})
    arr.wait_for_unit("arr-reconcile.service")
    arr.wait_for_unit("bazarr.service")

    with subtest("Namespace startup failure, isolation, replacement and shutdown"):
        arr.fail("systemctl start arr-vpn-client.service")
        arr.succeed("touch /run/arr-vpn-ready && systemctl start arr-vpn-client.service")
        def namespace(unit):
            return arr.succeed(f"readlink /proc/$(systemctl show -p MainPID --value {unit})/ns/net").strip()
        def invocation(unit):
            return arr.succeed(f"systemctl show -p InvocationID --value {unit}").strip()

        def assert_isolated():
            client_ns = namespace("arr-vpn-client")
            fixture_ns = namespace("arr-vpn-fixture")
            host_ns = arr.succeed("readlink /proc/1/ns/net").strip()
            assert client_ns == fixture_ns and client_ns != host_ns, (
                f"VPN namespace mismatch: client={client_ns}, fixture={fixture_ns}, host={host_ns}"
            )

        assert_isolated()
        units = ("arr-vpn-fixture", "arr-vpn-client")
        before = {unit: invocation(unit) for unit in units}
        arr.succeed("systemctl restart arr-vpn-fixture.service")
        arr.wait_for_unit("arr-vpn-client.service")
        # Namespace inode numbers can be reused after both processes exit.
        for unit in units:
            current = invocation(unit)
            assert current and current != before[unit], f"{unit} did not restart"
        assert_isolated()
        arr.succeed("systemctl stop arr-vpn-fixture.service")
        arr.fail("systemctl is-active --quiet arr-vpn-client.service")

    with subtest("qBittorrent accepts matching WebUI port and rejects unknown hosts and remaps"):
        arr.fail("curl -fsS http://127.0.0.1:8080/api/v2/app/webapiVersion")
        arr.fail("curl -fsS -H 'Host: unknown.invalid' http://127.0.0.1:${toString ports.qbittorrent}/api/v2/app/webapiVersion")
        ver = arr.succeed(
            "curl -sf http://127.0.0.1:${toString ports.qbittorrent}/api/v2/app/webapiVersion"
        ).strip()
        assert ver, "empty qBittorrent webapiVersion"
        arr.succeed("curl -fsS -o /dev/null -H 'Host: localhost:${toString ports.qbittorrent}' http://127.0.0.1:${toString ports.qbittorrent}/")

        # Exercise the exact setPreferences payload used by qbittorrent-trackers.service.
        arr.succeed(
            "payload=$(jq -cn --arg t $'udp://tracker.example.invalid:6969/announce\\nhttp://tracker2.example.invalid:80/announce' "
            "'{add_trackers_enabled: true, add_trackers: $t}') && "
            "curl -fsS --data-urlencode \"json=$payload\" "
            "http://127.0.0.1:${toString ports.qbittorrent}/api/v2/app/setPreferences >/dev/null"
        )
        prefs = json.loads(
            arr.succeed("curl -fsS http://127.0.0.1:${toString ports.qbittorrent}/api/v2/app/preferences")
        )
        assert prefs["add_trackers_enabled"] is True, prefs
        assert prefs["add_trackers"] == "udp://tracker.example.invalid:6969/announce\nhttp://tracker2.example.invalid:80/announce", prefs

    with subtest("Prowlarr has FlareSolverr + tag, local indexers, and all 4 Applications"):
        tags = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/tag", KEYS["prowlarr"])
        flare_tag = next(t for t in tags if t["label"] == "flaresolverr")
        flare_tag_id = flare_tag["id"]

        proxies = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexerproxy", KEYS["prowlarr"])
        fs_proxy = next(p for p in proxies if p["implementation"] == "FlareSolverr")
        assert flare_tag_id in fs_proxy["tags"], f"FlareSolverr proxy missing tag {flare_tag_id}: {fs_proxy}"

        indexers = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer", KEYS["prowlarr"])
        by_name = {i["name"]: i for i in indexers}
        bm = by_name["BitMagnet"]
        assert bm["implementation"] == "Torznab"
        assert bm["appProfileId"] > 0 and bm["enable"] is True
        assert flare_tag_id not in bm["tags"]
        bm_base = next((f.get("value") for f in bm["fields"] if f["name"] == "baseUrl"), None)
        assert bm_base == "http://127.0.0.1:${toString ports.bitmagnet}/torznab", bm
        # Exercise Prowlarr's real Torznab caps/search test against the BitMagnet stub.
        api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer/test", KEYS["prowlarr"], "POST", bm)

        ti = by_name["Torrent-Indexer BR"]
        assert ti["implementation"] == "Cardigann"
        assert ti["definitionName"] == "torrent-indexer"
        assert ti["appProfileId"] > 0 and ti["enable"] is True
        assert flare_tag_id not in ti["tags"]
        # Exercise the real Cardigann YAML parser against the JSON stub.
        api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer/test", KEYS["prowlarr"], "POST", ti)

        apps = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/applications", KEYS["prowlarr"])
        assert {a["implementation"].lower() for a in apps} == {"radarr", "sonarr", "lidarr", "readarr"}

    with subtest("Every *arr app has its RootFolder, MediaManagement, and working qBittorrent client"):
        checks = [
            ("http://127.0.0.1:${toString ports.radarr}/api/v3", KEYS["radarr"], "rootfolder", "/persist/media/movies", "autoUnmonitorPreviouslyDownloadedMovies", "movieCategory", "radarr"),
            ("http://127.0.0.1:${toString ports.sonarr}/api/v3", KEYS["sonarr"], "rootfolder", "/persist/media/tv", "autoUnmonitorPreviouslyDownloadedEpisodes", "tvCategory", "tv-sonarr"),
            ("http://127.0.0.1:${toString ports.readarr}/api/v1", KEYS["readarr"], "rootFolder", "/persist/media/books", "autoUnmonitorPreviouslyDownloadedBooks", "musicCategory", "readarr"),
            ("http://127.0.0.1:${toString ports.lidarr}/api/v1", KEYS["lidarr"], "rootFolder", "/persist/media/music", "autoUnmonitorPreviouslyDownloadedTracks", "musicCategory", "music"),
        ]
        for base, key, rf_ep, rf_path, unmonitor_key, cat_field, cat_val in checks:
            rfs = api(f"{base}/{rf_ep}", key)
            assert any(r["path"].rstrip("/") == rf_path for r in rfs), f"missing {rf_path} on {base}"
            mm = api(f"{base}/config/mediamanagement", key)
            assert mm["copyUsingHardlinks"] is True, f"copyUsingHardlinks false on {base}"
            assert mm["deleteEmptyFolders"] is True, f"deleteEmptyFolders false on {base}"
            assert mm[unmonitor_key] is True, f"{unmonitor_key} false on {base}"
            dcs = api(f"{base}/downloadclient", key)
            qb = next(d for d in dcs if d["implementation"] == "QBittorrent")
            assert qb["enable"] is True
            got_cat = next((f.get("value") for f in qb["fields"] if f["name"] == cat_field), None)
            assert got_cat == cat_val, f"expected {cat_field}={cat_val} on {base}, got {got_cat}"
            api(f"{base}/downloadclient/test", key, "POST", qb)

        # Dirty Radarr MediaManagement and confirm arr-reconcile restores it.
        dirty_mm = api("http://127.0.0.1:${toString ports.radarr}/api/v3/config/mediamanagement", KEYS["radarr"])
        dirty_mm["copyUsingHardlinks"] = False
        dirty_mm["deleteEmptyFolders"] = False
        dirty_mm["autoUnmonitorPreviouslyDownloadedMovies"] = False
        api(
            f"http://127.0.0.1:${toString ports.radarr}/api/v3/config/mediamanagement/{dirty_mm['id']}",
            KEYS["radarr"],
            "PUT",
            dirty_mm,
        )
        arr.succeed("systemctl restart arr-reconcile.service")
        fixed_mm = api("http://127.0.0.1:${toString ports.radarr}/api/v3/config/mediamanagement", KEYS["radarr"])
        assert fixed_mm["copyUsingHardlinks"] is True
        assert fixed_mm["deleteEmptyFolders"] is True
        assert fixed_mm["autoUnmonitorPreviouslyDownloadedMovies"] is True

        # Verify Lidarr album-folder naming, metadata profile, and All-in-One quality profile converge and recover from drift.
        lidarr_mps = api("http://127.0.0.1:${toString ports.lidarr}/api/v1/metadataprofile", KEYS["lidarr"])
        lidarr_std_mp = next(p for p in lidarr_mps if p["name"] == "Standard")
        prim_allowed = {e["albumType"]["name"] for e in lidarr_std_mp["primaryAlbumTypes"] if e["allowed"]}
        sec_allowed = {e["albumType"]["name"] for e in lidarr_std_mp["secondaryAlbumTypes"] if e["allowed"]}
        stat_allowed = {e["releaseStatus"]["name"] for e in lidarr_std_mp["releaseStatuses"] if e["allowed"]}
        assert prim_allowed == {"Album", "EP"}, f"unexpected Lidarr primaryAlbumTypes: {prim_allowed}"
        assert sec_allowed == {"Studio", "Live", "Compilation", "Soundtrack", "Remix", "Demo", "Mixtape/Street"}, f"unexpected Lidarr secondaryAlbumTypes: {sec_allowed}"
        assert stat_allowed == {"Official"}, f"unexpected Lidarr releaseStatuses: {stat_allowed}"

        lidarr_qps = api("http://127.0.0.1:${toString ports.lidarr}/api/v1/qualityprofile", KEYS["lidarr"])
        lidarr_aio = next(p for p in lidarr_qps if p["name"] == "All-in-One")
        assert lidarr_aio["upgradeAllowed"] is True
        lidarr_rfs = api("http://127.0.0.1:${toString ports.lidarr}/api/v1/rootFolder", KEYS["lidarr"])
        assert lidarr_rfs[0]["defaultQualityProfileId"] == lidarr_aio["id"]
        assert lidarr_rfs[0]["defaultMetadataProfileId"] == lidarr_std_mp["id"]

        naming = api("http://127.0.0.1:${toString ports.lidarr}/api/v1/config/naming", KEYS["lidarr"])
        assert naming["renameTracks"] is True, f"Lidarr renameTracks not enabled: {naming}"
        assert naming["replaceIllegalCharacters"] is True
        assert "{Album Title} ({Release Year})/" in naming["standardTrackFormat"]
        assert "{Album Title} ({Release Year})/{Medium Format} {medium:00}/" in naming["multiDiscTrackFormat"]
        assert naming["artistFolderFormat"] == "{Artist Name}"

        dirty_lidarr_mp = dict(lidarr_std_mp)
        dirty_lidarr_mp["primaryAlbumTypes"] = [
            dict(e, allowed=(e["albumType"]["name"] == "Album"))
            for e in lidarr_std_mp["primaryAlbumTypes"]
        ]
        api(
            f"http://127.0.0.1:${toString ports.lidarr}/api/v1/metadataprofile/{dirty_lidarr_mp['id']}",
            KEYS["lidarr"],
            "PUT",
            dirty_lidarr_mp,
        )

        dirty_naming = dict(naming)
        dirty_naming["renameTracks"] = False
        dirty_naming["standardTrackFormat"] = "{track:00} - {Track Title}"
        api(
            f"http://127.0.0.1:${toString ports.lidarr}/api/v1/config/naming/{dirty_naming['id']}",
            KEYS["lidarr"],
            "PUT",
            dirty_naming,
        )

        # Verify Readarr metadata profile, quality profiles, and book naming converge and recover from drift.
        readarr_mps = api("http://127.0.0.1:${toString ports.readarr}/api/v1/metadataprofile", KEYS["readarr"])
        readarr_std_mp = next(p for p in readarr_mps if p["name"] == "Standard")
        assert readarr_std_mp["allowedLanguages"] == "eng, por, null", readarr_std_mp
        assert readarr_std_mp["minPopularity"] == 10, readarr_std_mp

        readarr_qps = api("http://127.0.0.1:${toString ports.readarr}/api/v1/qualityprofile", KEYS["readarr"])
        readarr_ebook = next(p for p in readarr_qps if p["name"] == "eBook")
        readarr_spoken = next(p for p in readarr_qps if p["name"] == "Spoken")
        assert readarr_ebook["upgradeAllowed"] is True
        assert readarr_spoken["upgradeAllowed"] is True
        ebook_allowed = {i["quality"]["name"] for i in readarr_ebook["items"] if i["allowed"]}
        assert ebook_allowed == {"EPUB", "AZW3", "MOBI", "PDF"}, ebook_allowed

        readarr_naming = api("http://127.0.0.1:${toString ports.readarr}/api/v1/config/naming", KEYS["readarr"])
        assert readarr_naming["renameBooks"] is True, readarr_naming
        assert readarr_naming["replaceIllegalCharacters"] is True
        assert "{Book Title} ({Release Year})/" in readarr_naming["standardBookFormat"]

        dirty_readarr_mp = dict(readarr_std_mp, allowedLanguages="eng", minPopularity=350)
        api(
            f"http://127.0.0.1:${toString ports.readarr}/api/v1/metadataprofile/{dirty_readarr_mp['id']}",
            KEYS["readarr"],
            "PUT",
            dirty_readarr_mp,
        )

        arr.succeed("systemctl restart arr-reconcile.service")
        fixed_naming = api("http://127.0.0.1:${toString ports.lidarr}/api/v1/config/naming", KEYS["lidarr"])
        assert fixed_naming["renameTracks"] is True
        assert "{Album Title} ({Release Year})/" in fixed_naming["standardTrackFormat"]
        fixed_lidarr_mp = next(
            p for p in api("http://127.0.0.1:${toString ports.lidarr}/api/v1/metadataprofile", KEYS["lidarr"])
            if p["name"] == "Standard"
        )
        assert {e["albumType"]["name"] for e in fixed_lidarr_mp["primaryAlbumTypes"] if e["allowed"]} == {"Album", "EP"}
        fixed_readarr_mp = next(
            p for p in api("http://127.0.0.1:${toString ports.readarr}/api/v1/metadataprofile", KEYS["readarr"])
            if p["name"] == "Standard"
        )
        assert fixed_readarr_mp["allowedLanguages"] == "eng, por, null"
        assert fixed_readarr_mp["minPopularity"] == 10

    with subtest("slskd/soularr rendered templates and tmpfiles directories are provisioned"):
        arr.succeed("test -d /persist/media/downloads/soulseek/.incomplete")
        assert arr.succeed("stat -c '%a %G' /persist/media/downloads/soulseek/.incomplete").strip() == "2775 media"
        assert arr.succeed("stat -c '%U' /run/secrets/rendered/slskd.yml").strip() == "slskd"
        arr.succeed("test -f /run/secrets/rendered/soularr.ini")

    with subtest("Dirty stale state converges and second run is idempotent"):
        dirty_prowlarr = textwrap.dedent("""\
            import json, urllib.request
            def call(url, key, method="GET", body=None):
                req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), method=method, headers={"X-Api-Key": key, "Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=15) as r:
                    raw = r.read().decode()
                    return json.loads(raw) if raw else None

            pkey = "e5555555555555555555555555555555"
            pbase = "http://127.0.0.1:${toString ports.prowlarr}/api/v1"

            ti = next(i for i in call(f"{pbase}/indexer", pkey) if i["name"] == "Torrent-Indexer BR")
            call(f"{pbase}/indexer/{ti['id']}", pkey, "DELETE")
            torznab = next(s for s in call(f"{pbase}/indexer/schema", pkey) if s["implementation"] == "Torznab")
            torznab["name"] = "Torrent-Indexer BR"
            torznab["enable"] = False
            torznab["appProfileId"] = ti["appProfileId"]
            for f in torznab["fields"]:
                if f["name"] == "baseUrl":
                    f["value"] = "http://127.0.0.1:${toString ports.torrentIndexer}"
            call(f"{pbase}/indexer?forceSave=true", pkey, "POST", torznab)

            # Seed one removed definition (eztv) and one UI-managed indexer (limetorrents)
            # to prove pruning removes only declared removals and preserves user indexers.
            schemas = call(f"{pbase}/indexer/schema", pkey)
            seeded = []
            for def_name, label in (("eztv", "EZTV-stale"), ("limetorrents", "LimeTorrents-UI")):
                schema = next((s for s in schemas if (s.get("definitionName") or "").lower() == def_name), None)
                if schema is not None:
                    schema["name"] = label
                    schema["enable"] = False
                    schema["appProfileId"] = ti["appProfileId"]
                    call(f"{pbase}/indexer?forceSave=true", pkey, "POST", schema)
                    seeded.append(def_name)
            print(json.dumps(seeded))
        """)
        seeded = json.loads(arr.succeed(f"python3 -c {shlex.quote(dirty_prowlarr)}"))

        arr.succeed("systemctl restart arr-reconcile.service")
        indexers2 = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer", KEYS["prowlarr"])
        assert not any((i.get("definitionName") or "").lower() == "eztv" for i in indexers2), indexers2
        if "limetorrents" in seeded:
            assert any(i["name"] == "LimeTorrents-UI" for i in indexers2), indexers2
        ti2 = next(i for i in indexers2 if i["name"] == "Torrent-Indexer BR")
        assert ti2["implementation"] == "Cardigann" and ti2["enable"] is True
        expected_base = f"http://127.0.0.1:${toString ports.prowlarr}/{ti2['id']}/"

        # Wait for Prowlarr's async ApplicationIndexerSync command queue to
        # finish and push the new indexer ID into Radarr before mutating Radarr,
        # so background cleanup or a second queued sync cannot race our
        # stale-URL normalization check.
        def find_radarr_prowlarr_indexer():
            for idx in api("http://127.0.0.1:${toString ports.radarr}/api/v3/indexer", KEYS["radarr"]):
                base = next((f.get("value") for f in idx["fields"] if f["name"] == "baseUrl"), "")
                if base == expected_base:
                    return idx
            return None

        arr.wait_until_succeeds(
            f"curl -sf -H 'X-Api-Key: {KEYS['prowlarr']}' http://127.0.0.1:${toString ports.prowlarr}/api/v1/command"
            " | jq -e 'all(.[]; ((.commandName // .name // \"\") != \"ApplicationIndexerSync\") or (.status != \"queued\" and .status != \"started\"))'"
            f" && curl -sf -H 'X-Api-Key: {KEYS['radarr']}' http://127.0.0.1:${toString ports.radarr}/api/v3/indexer"
            f" | jq -e --arg u {shlex.quote(expected_base)} 'any(.[]; any(.fields[]; .name == \"baseUrl\" and .value == $u))'",
            timeout=dt.timedelta(seconds=60),
        )

        synced = find_radarr_prowlarr_indexer()
        assert synced is not None, f"missing synced Radarr indexer for {expected_base}"
        stale_url = f"https://${prowlarrDomain}/{ti2['id']}/"
        synced["enableRss"] = False
        for f in synced["fields"]:
            if f["name"] == "baseUrl":
                f["value"] = stale_url
            elif f["name"] == "apiKey":
                f["value"] = "stale"
        api(
            f"http://127.0.0.1:${toString ports.radarr}/api/v3/indexer/{synced['id']}?forceSave=true",
            KEYS["radarr"],
            "PUT",
            synced,
        )

        arr.succeed("systemctl restart arr-reconcile.service")
        inv_id = arr.succeed("systemctl show -p InvocationID --value arr-reconcile.service").strip()
        # The unit can exit before journald has stored its last lines.
        arr.succeed("journalctl --sync")
        out = arr.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id)} --no-pager")
        assert f"{stale_url} -> {expected_base}" in out, f"expected normalization log, got:\n{out}"
        assert "prowlarr_changed=False" in out, f"expected idempotent Prowlarr run, got:\n{out}"

        fixed = find_radarr_prowlarr_indexer()
        assert fixed is not None, f"normalized Radarr indexer missing for {expected_base}"
        assert fixed["enableRss"] is True

        # Converged restart must report zero Prowlarr changes and zero app updates.
        arr.succeed("systemctl restart arr-reconcile.service")
        inv_id2 = arr.succeed("systemctl show -p InvocationID --value arr-reconcile.service").strip()
        arr.succeed("journalctl --sync")
        out2 = arr.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id2)} --no-pager")
        assert "prowlarr_changed=False, app_updates=0" in out2, f"expected zero updates on converged run, got:\n{out2}"

    with subtest("Lidarr LimeTorrents reconciles against real Lidarr without enable drift"):
        seed_limetorrents = textwrap.dedent("""\
            import json, urllib.request
            def call(url, key, method="GET", body=None):
                req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), method=method, headers={"X-Api-Key": key, "Content-Type": "application/json"})
                with urllib.request.urlopen(req, timeout=15) as r:
                    raw = r.read().decode()
                    return json.loads(raw) if raw else None

            pkey = "e5555555555555555555555555555555"
            pbase = "http://127.0.0.1:${toString ports.prowlarr}/api/v1"
            schemas = call(f"{pbase}/indexer/schema", pkey)
            ti = next(i for i in call(f"{pbase}/indexer", pkey) if i["name"] == "Torrent-Indexer BR")
            lt_schema = next(s for s in schemas if s["implementation"] == "Torznab")
            lt_schema["name"] = "LimeTorrents-UI"
            lt_schema["enable"] = False
            lt_schema["appProfileId"] = ti["appProfileId"]
            for f in lt_schema["fields"]:
                if f["name"] == "baseUrl":
                    f["value"] = "http://127.0.0.1:${toString ports.bitmagnet}"
                elif f["name"] == "apiPath":
                    f["value"] = "/torznab/api"
                elif f["name"] == "apiKey":
                    f["value"] = "dummy"
            call(f"{pbase}/indexer?forceSave=true", pkey, "POST", lt_schema)
        """)
        arr.succeed(f"python3 -c {shlex.quote(seed_limetorrents)}")
        arr.wait_until_succeeds(
            f"curl -sf -H 'X-Api-Key: {KEYS['prowlarr']}' http://127.0.0.1:${toString ports.prowlarr}/api/v1/command"
            " | jq -e 'all(.[]; ((.commandName // .name // \"\") != \"ApplicationIndexerSync\") or (.status != \"queued\" and .status != \"started\"))'"
            f" && curl -sf -H 'X-Api-Key: {KEYS['lidarr']}' http://127.0.0.1:${toString ports.lidarr}/api/v1/indexer"
            " | jq -e 'any(.[]; (.name | contains(\"LimeTorrents-UI\")))'",
            timeout=dt.timedelta(seconds=60),
        )

        arr.succeed("systemctl reset-failed arr-reconcile.service; systemctl restart arr-reconcile.service")
        lidarr_indexers = api("http://127.0.0.1:${toString ports.lidarr}/api/v1/indexer", KEYS["lidarr"])
        lt_lidarr = next((i for i in lidarr_indexers if i["name"] == "LimeTorrents (Prowlarr)"), None)
        assert lt_lidarr is not None, lidarr_indexers
        assert "enable" not in lt_lidarr, lt_lidarr
        assert lt_lidarr["enableRss"] is True, lt_lidarr

        arr.succeed("systemctl reset-failed arr-reconcile.service; systemctl restart arr-reconcile.service")
        inv_id3 = arr.succeed("systemctl show -p InvocationID --value arr-reconcile.service").strip()
        arr.succeed("journalctl --sync")
        out3 = arr.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id3)} --no-pager")
        assert "prowlarr_changed=False, app_updates=0" in out3, f"expected zero updates on second LimeTorrents run, got:\n{out3}"

    with subtest("Bazarr connects to Radarr and Sonarr via declarative Dynaconf settings"):
        arr.wait_until_succeeds(
            "journalctl -u bazarr.service --no-pager | grep -q 'SignalR client for Radarr is connected'",
            timeout=dt.timedelta(seconds=60),
        )
        arr.wait_until_succeeds(
            "journalctl -u bazarr.service --no-pager | grep -q 'SignalR client for Sonarr is connected'",
            timeout=dt.timedelta(seconds=60),
        )

    with subtest("media-audit and media-rm verify hardlinks, fail closed on untracked paths, and prune orphan torrents"):
        seed_media = textwrap.dedent("""\
            import hashlib, os, urllib.request

            def bencode(obj):
                if isinstance(obj, int):
                    return f"i{obj}e".encode()
                if isinstance(obj, bytes):
                    return f"{len(obj)}:".encode() + obj
                if isinstance(obj, str):
                    raw = obj.encode()
                    return f"{len(raw)}:".encode() + raw
                if isinstance(obj, list):
                    return b"l" + b"".join(bencode(x) for x in obj) + b"e"
                if isinstance(obj, dict):
                    items = sorted((k.encode() if isinstance(k, str) else k, v) for k, v in obj.items())
                    return b"d" + b"".join(bencode(k) + bencode(v) for k, v in items) + b"e"
                raise TypeError(type(obj))

            def add_torrent(name, payload):
                path = f"/persist/media/downloads/complete/{name}"
                with open(path, "wb") as f:
                    f.write(payload)
                info = {
                    "length": len(payload),
                    "name": name,
                    "piece length": 16384,
                    "pieces": hashlib.sha1(payload).digest(),
                }
                raw_torrent = bencode({"info": info})
                info_hash = hashlib.sha1(bencode(info)).hexdigest()
                boundary = "----arrvmboundary"
                body = (
                    f"--{boundary}\\r\\n"
                    f'Content-Disposition: form-data; name="savepath"\\r\\n\\r\\n'
                    f"/persist/media/downloads/complete\\r\\n"
                    f"--{boundary}\\r\\n"
                    f'Content-Disposition: form-data; name="skip_checking"\\r\\n\\r\\n'
                    f"true\\r\\n"
                    f"--{boundary}\\r\\n"
                    f'Content-Disposition: form-data; name="torrents"; filename="{name}.torrent"\\r\\n'
                    f"Content-Type: application/x-bittorrent\\r\\n\\r\\n"
                ).encode() + raw_torrent + f"\\r\\n--{boundary}--\\r\\n".encode()
                req = urllib.request.Request(
                    "http://127.0.0.1:${toString ports.qbittorrent}/api/v2/torrents/add",
                    data=body,
                    method="POST",
                    headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
                )
                with urllib.request.urlopen(req, timeout=15) as r:
                    assert r.status == 200
                return info_hash, path

            os.makedirs("/persist/media/podcasts", exist_ok=True)
            os.makedirs("/persist/media/movies/SampleMovie", exist_ok=True)
            os.makedirs("/persist/media/downloads/soulseek/failed_imports/Bad", exist_ok=True)
            linked_hash, linked_path = add_torrent("linked.mkv", b"A" * 16384)
            os.link(linked_path, "/persist/media/movies/SampleMovie/linked.mkv")
            orphan_hash, _ = add_torrent("orphan.mkv", b"B" * 16384)
            with open("/persist/media/downloads/soulseek/failed_imports/Bad/01.flac", "wb") as f:
                f.write(b"C" * 4096)
            print(f"{linked_hash} {orphan_hash}")
        """)
        hashes = arr.succeed(f"python3 -c {shlex.quote(seed_media)}").strip().split()
        linked_hash, orphan_hash = hashes[0], hashes[1]

        arr.wait_until_succeeds(
            "media-audit --json | jq -e '(.torrents | length) == 2 and (.orphanTorrents | length) == 1'",
            timeout=dt.timedelta(seconds=30),
        )
        audit = json.loads(arr.succeed("media-audit --json"))
        movies = next(l for l in audit["libraries"] if l["name"] == "movies")
        assert movies["linkedBytes"] == 16384 and movies["suspectedCopies"] == []
        assert [t["hash"] for t in audit["orphanTorrents"]] == [orphan_hash]
        assert audit["soulseek"]["failedImportsBytes"] == 4096

        # Fail closed on root folder and on untracked Radarr path (exercising real SOPS secret read).
        arr.fail("media-rm /persist/media/movies")
        arr.fail("media-rm /persist/media/movies/SampleMovie")

        # Refuse to orphan-delete a linked torrent; dry-run then apply orphan delete on real qBittorrent.
        arr.fail(f"media-rm --orphan-torrent {linked_hash[:8]} --apply")
        dry = arr.succeed(f"media-rm --orphan-torrent {orphan_hash[:8]}")
        assert "DRY-RUN" in dry and orphan_hash[:8] in dry
        arr.succeed("test -f /persist/media/downloads/complete/orphan.mkv")
        arr.succeed(f"media-rm --orphan-torrent {orphan_hash[:8]} --apply")
        arr.wait_until_succeeds(
            "media-audit --json | jq -e '(.orphanTorrents | length) == 0'",
            timeout=dt.timedelta(seconds=30),
        )
        arr.succeed("test ! -e /persist/media/downloads/complete/orphan.mkv")
        arr.succeed("test -f /persist/media/movies/SampleMovie/linked.mkv")

    with subtest("Reopen a populated LinuxServer-style profile in the Nix image"):
        arr.succeed("systemctl stop arr-test-qbt-proxy.service arr-test-qbittorrent.service")
        resume = f"/var/lib/test-qbt/qBittorrent/BT_backup/{linked_hash}.fastresume"
        arr.succeed(f"test -s {resume}")
        arr.succeed("chown -R qbittorrent:media /var/lib/test-qbt /persist/media/downloads")
        arr.succeed("arr-test-load-qbt")
        run_qbt = (
            "podman run -d --name arr-resume --pull=never --network=container:gluetun --stop-timeout=30 "
            "-v /var/lib/test-qbt:/config -v /persist/media:/persist/media localhost/arr-test:latest"
        )
        arr.fail(run_qbt)
        arr.fail("podman container exists arr-resume")
        arr.succeed("podman run -d --name gluetun --pull=never --network=none --entrypoint /bin/sleep localhost/arr-test:latest infinity")
        arr.succeed(run_qbt)
        vpn_pid = arr.succeed("podman inspect --format '{{.State.Pid}}' gluetun").strip()
        pid = arr.succeed("podman inspect --format '{{.State.Pid}}' arr-resume").strip()
        arr.succeed(f"test $(stat -c %u /proc/{pid}) = $(id -u qbittorrent)")
        arr.succeed(f"test /proc/{pid}/ns/net -ef /proc/{vpn_pid}/ns/net")
        arr.fail(f"test /proc/{pid}/ns/net -ef /proc/1/ns/net")
        query = f"nsenter --target {pid} --net curl -fsS http://127.0.0.1:${toString ports.qbittorrent}/api/v2/torrents/info"
        arr.wait_until_succeeds(
            query + f""" | jq -e 'any(.[]; .hash == "{linked_hash}" and .progress == 1 and (.save_path | rtrimstr("/")) == "/persist/media/downloads/complete" and .state != "missingFiles")'""",
            timeout=dt.timedelta(seconds=60),
        )
        arr.succeed("podman stop arr-resume")
        assert arr.succeed("podman inspect --format '{{.State.ExitCode}}' arr-resume").strip() == "0"
        arr.succeed(f"test -s {resume}")

        run_restricted = (
            "podman run -d --name arr-restricted --pull=never --network=container:gluetun --stop-timeout=30 "
            "-v /var/lib/test-qbt:/config "
            "-v /persist/media/downloads:/persist/media/downloads "
            "localhost/arr-test:latest"
        )
        arr.succeed(run_restricted)
        restricted_pid = arr.succeed("podman inspect --format '{{.State.Pid}}' arr-restricted").strip()
        arr.wait_until_succeeds(
            f"nsenter --target {restricted_pid} --net curl -fsS http://127.0.0.1:${toString ports.qbittorrent}/api/v2/torrents/info"
            f""" | jq -e 'any(.[]; .hash == "{linked_hash}" and .progress == 1 and (.save_path | rtrimstr("/")) == "/persist/media/downloads/complete" and .state != "missingFiles")'""",
            timeout=dt.timedelta(seconds=60),
        )
        arr.fail("podman exec arr-restricted test -e /persist/media/movies")
        # ln fails with EXDEV if incomplete and complete are separate mounts.
        arr.succeed(
            "podman exec arr-restricted ln /persist/media/downloads/complete/linked.mkv /persist/media/downloads/incomplete/probe"
            " && rm /persist/media/downloads/incomplete/probe"
        )
        arr.succeed(
            "test $(stat -c '%d:%i' /persist/media/downloads/complete/linked.mkv)"
            " = $(stat -c '%d:%i' /persist/media/movies/SampleMovie/linked.mkv)"
        )
        arr.succeed(
            f"curl -fsS -H 'X-Api-Key: {KEYS['radarr']}' http://127.0.0.1:${toString ports.radarr}/api/v3/system/status >/dev/null"
        )
        arr.fail(
            f"nsenter --target {restricted_pid} --net curl -fsS --max-time 2 http://127.0.0.1:${toString ports.radarr}/api/v3/system/status"
        )
        old_vpn_pid = arr.succeed("podman inspect --format '{{.State.Pid}}' gluetun").strip()
        old_vpn_id = arr.succeed("podman inspect --format '{{.Id}}' gluetun").strip()
        arr.succeed(f"test /proc/{restricted_pid}/ns/net -ef /proc/{old_vpn_pid}/ns/net")
        arr.fail(f"test /proc/{restricted_pid}/ns/net -ef /proc/1/ns/net")
        arr.succeed("podman stop arr-restricted && podman stop gluetun")
        assert arr.succeed("podman inspect --format '{{.State.ExitCode}}' arr-restricted").strip() == "0"
        arr.succeed(f"test -s {resume}")

    with subtest("Gluetun namespace lifecycle covers outage, replacement, and restart"):
        qbt_query = (
            f"curl -fsS http://127.0.0.1:${toString ports.qbittorrent}/api/v2/torrents/info"
            f""" | jq -e 'any(.[]; .hash == "{linked_hash}" and .progress == 1 and (.save_path | rtrimstr("/")) == "/persist/media/downloads/complete" and .state != "missingFiles")'"""
        )

        def verify_isolated_container(name: str):
            vpn_pid = arr.succeed("podman inspect --format '{{.State.Pid}}' gluetun").strip()
            app_pid = arr.succeed(f"podman inspect --format '{{{{.State.Pid}}}}' {name}").strip()
            arr.succeed(f"test /proc/{app_pid}/ns/net -ef /proc/{vpn_pid}/ns/net")
            arr.fail(f"test /proc/{app_pid}/ns/net -ef /proc/1/ns/net")
            arr.fail(
                f"nsenter --target {app_pid} --net curl -fsS --max-time 2 http://127.0.0.1:${toString ports.radarr}/api/v3/system/status"
            )
            arr.wait_until_succeeds(
                f"nsenter --target {app_pid} --net " + qbt_query,
                timeout=dt.timedelta(seconds=60),
            )
            return app_pid, arr.succeed("podman inspect --format '{{.Id}}' gluetun").strip()

        # Refuse dropping gluetun while a shared-namespace dependent still exists.
        arr.fail("podman rm gluetun")

        # Restarting arr-restricted brings gluetun back first and preserves isolation + resume state.
        arr.succeed("podman start arr-restricted")
        verify_isolated_container("arr-restricted")

        # Dependent startup fails cleanly when gluetun is completely absent (no host-network fallback).
        arr.succeed(
            "podman stop arr-restricted && podman stop gluetun && podman rm arr-resume arr-restricted && podman rm gluetun"
        )
        arr.fail(
            "podman run --rm --pull=never --network=container:gluetun --entrypoint /bin/true localhost/arr-test:latest"
        )

        # Recreating gluetun yields a fresh container and network namespace with zero stale binding.
        arr.succeed(
            "podman run -d --name gluetun --pull=never --network=none --entrypoint /bin/sleep localhost/arr-test:latest infinity"
        )
        arr.succeed(
            "podman run -d --name arr-recreated --pull=never --network=container:gluetun --stop-timeout=30 "
            "-v /var/lib/test-qbt:/config "
            "-v /persist/media/downloads:/persist/media/downloads "
            "localhost/arr-test:latest"
        )
        fresh_app_pid, fresh_vpn_id = verify_isolated_container("arr-recreated")
        assert fresh_vpn_id != old_vpn_id, f"gluetun container was not replaced: {fresh_vpn_id}"

        # Stopping gluetun while arr-recreated runs keeps the dependent isolated off host networking.
        arr.succeed("podman stop gluetun")
        assert arr.succeed("podman inspect --format '{{.State.Running}}' arr-recreated").strip() == "true"
        arr.fail(f"test /proc/{fresh_app_pid}/ns/net -ef /proc/1/ns/net")
        arr.fail(
            f"nsenter --target {fresh_app_pid} --net curl -fsS --max-time 2 http://127.0.0.1:${toString ports.radarr}/api/v3/system/status"
        )
        arr.succeed("podman stop arr-recreated")
        assert arr.succeed("podman inspect --format '{{.State.ExitCode}}' arr-recreated").strip() == "0"
        arr.succeed(f"test -s {resume}")
  '';
}
