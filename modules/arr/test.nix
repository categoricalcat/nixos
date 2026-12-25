# Full-stack VM integration check for the arr package: real Servarr daemons,
# Bazarr Dynaconf wiring, arr-reconcile, custom Cardigann parser, and
# qBittorrent 5.x [WebUI] HostHeaderValidation=false behind a port remap.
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
  };
in
{
  name = "arr-vm";

  nodes.arr =
    { lib, pkgs, ... }:
    let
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

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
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

        for port in (${toString ports.torrentIndexer}, ${toString ports.flaresolverr}):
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
        memorySize = 3072;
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
          soularr.enable = lib.mkForce false;
        };
        services = {
          "podman-gluetun".enable = lib.mkForce false;
          "podman-qbittorrent".enable = lib.mkForce false;
          "podman-flaresolverr".enable = lib.mkForce false;
          "podman-torrent-indexer".enable = lib.mkForce false;
          "podman-slskd".enable = lib.mkForce false;
          soularr.enable = lib.mkForce false;
          "restart-gluetun".enable = lib.mkForce false;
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

          # Real qBittorrent listening on 8080 behind a 24080->8080 proxy, reproducing
          # the container port-remap where [WebUI] HostHeaderValidation=false is required.
          arr-test-qbittorrent = {
            wantedBy = [ "multi-user.target" ];
            before = [ "arr-reconcile.service" ];
            environment.HOME = "/var/lib/test-qbt";
            preStart = ''
              conf=/var/lib/test-qbt/.config/qBittorrent/qBittorrent.conf
              mkdir -p "$(dirname "$conf")"
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI LocalHostAuth false
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI HostHeaderValidation false
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI AuthSubnetWhitelistEnabled true
              ${lib.getExe' pkgs.crudini "crudini"} --set "$conf" WebUI AuthSubnetWhitelist "127.0.0.1/32"
            '';
            serviceConfig = {
              StateDirectory = "test-qbt";
              ExecStart = "${lib.getExe' pkgs.qbittorrent-nox "qbittorrent-nox"} --webui-port=8080 --confirm-legal-notice";
            };
          };

          arr-test-qbt-proxy = {
            after = [ "arr-test-qbittorrent.service" ];
            requires = [ "arr-test-qbittorrent.service" ];
            wantedBy = [ "multi-user.target" ];
            before = [ "arr-reconcile.service" ];
            serviceConfig.ExecStart = "${lib.getExe pkgs.socat} TCP-LISTEN:${toString ports.qbittorrent},bind=127.0.0.1,reuseaddr,fork TCP:127.0.0.1:8080";
          };
        };
      };

      environment.systemPackages = [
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

    with subtest("qBittorrent [WebUI] HostHeaderValidation=false accepts port-remapped Host"):
        ver = arr.succeed(
            "curl -sf http://127.0.0.1:${toString ports.qbittorrent}/api/v2/app/webapiVersion"
        ).strip()
        assert ver, "empty qBittorrent webapiVersion"

    with subtest("Prowlarr has FlareSolverr, Cardigann Torrent-Indexer BR, and all 4 Applications"):
        proxies = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexerproxy", KEYS["prowlarr"])
        assert any(p["implementation"] == "FlareSolverr" for p in proxies)

        indexers = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer", KEYS["prowlarr"])
        ti = next(i for i in indexers if i["name"] == "Torrent-Indexer BR")
        assert ti["implementation"] == "Cardigann"
        assert ti["definitionName"] == "torrent-indexer"
        assert ti["appProfileId"] > 0 and ti["enable"] is True
        # Exercise the real Cardigann YAML parser against the JSON stub.
        api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer/test", KEYS["prowlarr"], "POST", ti)

        apps = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/applications", KEYS["prowlarr"])
        assert {a["implementation"].lower() for a in apps} == {"radarr", "sonarr", "lidarr", "readarr"}

    with subtest("Every *arr app has its RootFolder and a working qBittorrent client"):
        checks = [
            ("http://127.0.0.1:${toString ports.radarr}/api/v3", KEYS["radarr"], "rootfolder", "/persist/media/movies"),
            ("http://127.0.0.1:${toString ports.sonarr}/api/v3", KEYS["sonarr"], "rootfolder", "/persist/media/tv"),
            ("http://127.0.0.1:${toString ports.readarr}/api/v1", KEYS["readarr"], "rootFolder", "/persist/media/books"),
            ("http://127.0.0.1:${toString ports.lidarr}/api/v1", KEYS["lidarr"], "rootFolder", "/persist/media/music"),
        ]
        for base, key, rf_ep, rf_path in checks:
            rfs = api(f"{base}/{rf_ep}", key)
            assert any(r["path"].rstrip("/") == rf_path for r in rfs), f"missing {rf_path} on {base}"
            dcs = api(f"{base}/downloadclient", key)
            qb = next(d for d in dcs if d["implementation"] == "QBittorrent")
            assert qb["enable"] is True
            api(f"{base}/downloadclient/test", key, "POST", qb)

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
        """)
        arr.succeed(f"python3 -c {shlex.quote(dirty_prowlarr)}")

        arr.succeed("systemctl restart arr-reconcile.service")
        indexers2 = api("http://127.0.0.1:${toString ports.prowlarr}/api/v1/indexer", KEYS["prowlarr"])
        ti2 = next(i for i in indexers2 if i["name"] == "Torrent-Indexer BR")
        assert ti2["implementation"] == "Cardigann" and ti2["enable"] is True
        expected_base = f"http://127.0.0.1:${toString ports.prowlarr}/{ti2['id']}/"

        # Wait for Prowlarr's async ApplicationIndexerSync to push the new
        # indexer ID into Radarr before mutating Radarr, so background cleanup
        # of the deleted ID cannot race our stale-URL normalization check.
        def find_radarr_prowlarr_indexer():
            for idx in api("http://127.0.0.1:${toString ports.radarr}/api/v3/indexer", KEYS["radarr"]):
                base = next((f.get("value") for f in idx["fields"] if f["name"] == "baseUrl"), "")
                if base == expected_base:
                    return idx
            return None

        arr.wait_until_succeeds(
            f"curl -sf -H 'X-Api-Key: {KEYS['radarr']}' http://127.0.0.1:${toString ports.radarr}/api/v3/indexer"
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
        out = arr.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id)} --no-pager")
        assert f"{stale_url} -> {expected_base}" in out, f"expected normalization log, got:\n{out}"
        assert "prowlarr_changed=False" in out, f"expected idempotent Prowlarr run, got:\n{out}"

        fixed = find_radarr_prowlarr_indexer()
        assert fixed is not None, f"normalized Radarr indexer missing for {expected_base}"
        assert fixed["enableRss"] is True

    with subtest("Bazarr connects to Radarr and Sonarr via declarative Dynaconf settings"):
        arr.wait_until_succeeds(
            "journalctl -u bazarr.service --no-pager | grep -q 'SignalR client for Radarr is connected'",
            timeout=dt.timedelta(seconds=60),
        )
        arr.wait_until_succeeds(
            "journalctl -u bazarr.service --no-pager | grep -q 'SignalR client for Sonarr is connected'",
            timeout=dt.timedelta(seconds=60),
        )
  '';
}
