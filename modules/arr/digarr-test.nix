# Full VM integration test for declarative Digarr + digarr-reconcile:
# - real PostgreSQL 18 over Unix socket (/run/postgresql) with peer auth
# - real sops-install-secrets delivering DIGARR_ENCRYPTION_KEY + integration API keys
# - full nodeMinus systemd hardening baseline on digarr + digarr-reconcile
# - proves loopback-only bind, Drizzle migrations, Authelia X-Forwarded-User
#   proxy-auth + fail-closed unauthenticated check, automated reconciliation of
#   Lidarr, Jellyfin, and linked slskd targets against loopback stubs, real
#   Digarr /test connection probes, and second-run idempotency.
{
  sopsNix,
  digarrPackage,
  digarrReconcilePackage,
}:
let
  allAddresses = import ../addresses.nix;
  yifuwuqi = allAddresses.hosts.yifuwuqi;
  port = yifuwuqi.services.digarr.port;
  lidarrPort = yifuwuqi.services.lidarr.port;
  jellyfinPort = yifuwuqi.services.jellyfin.port;
  slskdPort = yifuwuqi.services.slskd.port;
  domain = yifuwuqi.services.digarr.domain;
in
{
  name = "digarr-vm";

  nodes.digarr =
    { lib, pkgs, ... }:
    let
      stubScript = pkgs.writeText "digarr-vm-stubs.py" ''
        import http.server
        import json
        import threading
        import urllib.parse

        LIDARR_KEY = "a1111111111111111111111111111111"
        JELLYFIN_KEY = "b2222222222222222222222222222222"
        SLSKD_KEY = "c3333333333333333333333333333333"
        JF_USER_ID = "00000000000000000000000000000001"
        JF_MUSIC_LIB_ID = "00000000000000000000000000000002"

        def send_json(handler, status, payload):
            body = json.dumps(payload).encode()
            handler.send_response(status)
            handler.send_header("Content-Type", "application/json")
            handler.send_header("Content-Length", str(len(body)))
            handler.end_headers()
            handler.wfile.write(body)

        class LidarrHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.headers.get("X-Api-Key") != LIDARR_KEY:
                    return send_json(self, 401, {"error": "unauthorized"})
                parsed = urllib.parse.urlsplit(self.path)
                path = parsed.path
                if path == "/api/v1/system/status":
                    return send_json(self, 200, {"version": "2.9.6", "appName": "Lidarr"})
                if path == "/api/v1/filesystem":
                    req_path = urllib.parse.parse_qs(parsed.query).get("path", [""])[0].rstrip("/")
                    dirs = (
                        [{"path": "/persist/media/downloads/soulseek"}]
                        if req_path == "/persist/media/downloads"
                        else []
                    )
                    return send_json(self, 200, {"directories": dirs, "files": []})
                return send_json(self, 200, [])

            def log_message(self, *args):
                pass

        class JellyfinHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                # Jellyfin 12.x rejects legacy X-Emby-Token and requires MediaBrowser Authorization.
                auth = self.headers.get("Authorization", "")
                if not auth.startswith("MediaBrowser ") or f'Token="{JELLYFIN_KEY}"' not in auth:
                    return send_json(self, 401, {"error": "unauthorized"})
                path = self.path.split("?", 1)[0]
                if path == "/System/Info":
                    return send_json(self, 200, {"ServerName": "yifuwuqi", "Version": "10.11.0"})
                if path == "/Users":
                    return send_json(self, 200, [{"Id": JF_USER_ID, "Name": "yi"}])
                if path == f"/Users/{JF_USER_ID}":
                    return send_json(self, 200, {"Id": JF_USER_ID, "Name": "yi"})
                if path == f"/Users/{JF_USER_ID}/Views":
                    return send_json(
                        self,
                        200,
                        {"Items": [{"Id": JF_MUSIC_LIB_ID, "Name": "Music", "CollectionType": "music"}]},
                    )
                if path == "/Library/VirtualFolders":
                    return send_json(
                        self,
                        200,
                        [{"ItemId": JF_MUSIC_LIB_ID, "Name": "Music", "CollectionType": "music"}],
                    )
                return send_json(self, 200, {"Items": []})

            def log_message(self, *args):
                pass

        class SlskdHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.headers.get("X-API-Key") != SLSKD_KEY:
                    return send_json(self, 401, {"error": "unauthorized"})
                path = self.path.split("?", 1)[0]
                if path == "/api/v0/application":
                    return send_json(self, 200, {"version": {"current": "0.24.0"}})
                return send_json(self, 200, {})

            def log_message(self, *args):
                pass

        for bind_port, cls in (
            (${toString lidarrPort}, LidarrHandler),
            (${toString jellyfinPort}, JellyfinHandler),
            (${toString slskdPort}, SlskdHandler),
        ):
            srv = http.server.ThreadingHTTPServer(("127.0.0.1", bind_port), cls)
            threading.Thread(target=srv.serve_forever, daemon=True).start()

        threading.Event().wait()
      '';
    in
    {
      imports = [
        sopsNix.nixosModules.sops
        ../services/postgresql.nix
        ./digarr.nix
      ];

      options.yi.maintenance.slots = lib.mkOption {
        type = lib.types.attrsOf lib.types.attrs;
        default.backups = {
          calendar = "*-*-* 01:30:00";
          timerConfig = { };
        };
      };

      config = {
        _module.args = {
          inherit allAddresses;
          addresses = yifuwuqi;
        };

        virtualisation = {
          cores = 2;
          diskSize = 2048;
          memorySize = 1536;
        };
        documentation.doc.enable = false;
        time.timeZone = "UTC";
        networking = {
          hostName = "digarr";
          useNetworkd = true;
          useDHCP = false;
          firewall.enable = false;
        };

        services.postgresql.enable = true;

        yi.services.digarr = {
          enable = true;
          package = digarrPackage;
          reconcilePackage = digarrReconcilePackage;
          systemdHardening = (import ../hardening).baseline;
          aiModel = null;
          reconcile = {
            enable = true;
            lidarr = true;
            jellyfin = true;
            slskd = true;
          };
        };

        sops = {
          age.keyFile = "/run/test-sops/age-key.txt";
          defaultSopsFile = "/run/test-sops/secrets.yaml";
          useSystemdActivation = true;
          validateSopsFiles = false;
        };

        systemd.services = {
          digarr-test-sops-seed = {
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
              pkgs.openssl
              pkgs.sops
            ];
            script = ''
              mkdir -p /run/test-sops
              chmod 700 /run/test-sops
              age-keygen -o /run/test-sops/age-key.txt 2>/dev/null
              pub=$(age-keygen -y /run/test-sops/age-key.txt)
              # Ephemeral test-only keys generated inside the VM (never committed).
              key=$(openssl rand -hex 32)
              printf '%s\n' \
                'arr:' \
                '  lidarr_api_key: "a1111111111111111111111111111111"' \
                'services:' \
                '  digarr:' \
                "    encryption_key: \"$key\"" \
                '  jellyfin:' \
                '    api_key: "b2222222222222222222222222222222"' \
                '  slskd:' \
                '    api_key: "c3333333333333333333333333333333"' \
                > /run/test-sops/plain.yaml
              sops --encrypt --age "$pub" /run/test-sops/plain.yaml > /run/test-sops/secrets.yaml
              rm -f /run/test-sops/plain.yaml
              chmod 600 /run/test-sops/age-key.txt /run/test-sops/secrets.yaml
            '';
          };

          digarr-test-stubs = {
            wantedBy = [ "multi-user.target" ];
            before = [ "digarr-reconcile.service" ];
            serviceConfig.ExecStart = "${lib.getExe pkgs.python3} ${stubScript}";
          };
        };

        environment.systemPackages = [
          pkgs.curl
          pkgs.iproute2
          pkgs.jq
        ];
      };
    };

  testScript = ''
    import json
    import shlex

    BASE = "http://127.0.0.1:${toString port}"
    AUTH_HDR = "-H 'X-Forwarded-User: yi'"
    CSRF_HDRS = "-H 'Origin: https://${domain}' -H 'X-Digarr-CSRF: 1'"

    start_all()
    digarr.wait_for_unit("sops-install-secrets.service")
    digarr.wait_for_unit("postgresql.service")
    digarr.wait_for_unit("digarr-test-stubs.service")
    digarr.wait_for_unit("digarr.service")
    digarr.wait_for_open_port(${toString port})
    digarr.wait_for_unit("digarr-reconcile.service")

    with subtest("Digarr binds strictly loopback 127.0.0.1:${toString port}"):
        listeners = digarr.succeed(
            "ss -tln | awk '$4 ~ /:${toString port}$/ { print $4 }'"
        ).strip().splitlines()
        assert listeners == ["127.0.0.1:${toString port}"], f"expected loopback only, got {listeners}"

    with subtest("Health reports PostgreSQL 18 backend and SPA loads"):
        health = json.loads(digarr.succeed(f"curl -fsS {BASE}/health"))
        assert health["status"] == "ok", f"unhealthy: {health}"
        assert health["dbBackend"] == "postgres", f"expected postgres backend, got {health}"

        html = digarr.succeed(f"curl -fsS {BASE}/")
        assert "<html" in html.lower(), "SPA root did not return HTML"

    with subtest("Trusted proxy auth provisions yi as admin and fails closed unauthenticated"):
        anon = json.loads(digarr.succeed(f"curl -fsS {BASE}/api/v1/auth/status"))
        assert anon["authenticated"] is False, f"unexpected anon auth: {anon}"

        authed = json.loads(
            digarr.succeed(f"curl -fsS {AUTH_HDR} {BASE}/api/v1/auth/status")
        )
        assert authed["authenticated"] is True and authed["isAdmin"] is True, authed

        anon_meta_code = digarr.succeed(
            f"curl -s -o /dev/null -w '%{{http_code}}' {BASE}/api/v1/auth/meta"
        ).strip()
        assert anon_meta_code == "401", f"expected 401 without header, got {anon_meta_code}"

        user_row = digarr.succeed(
            "su - postgres -c \"psql -d digarr -tAc \\\"SELECT username || ':' || is_admin FROM users WHERE username = 'yi'\\\"\""
        ).strip()
        assert user_row == "yi:true", f"unexpected postgres user row: {user_row}"

    with subtest("digarr-reconcile wired Lidarr, Jellyfin, and linked slskd targets and all probes pass"):
        settings = json.loads(
            digarr.succeed(f"curl -fsS {AUTH_HDR} {BASE}/api/v1/settings")
        )
        assert settings["setupComplete"] is True, settings
        assert settings["lidarrUrl"] == "http://127.0.0.1:${toString lidarrPort}", settings
        assert settings["lidarrApiKey"] == "***", settings
        assert settings["preferences"]["lidarrPublicUrl"] == "https://${yifuwuqi.services.lidarr.domain}", settings
        assert settings["jellyfinUrl"] == "http://127.0.0.1:${toString jellyfinPort}", settings
        assert settings["jellyfinApiKey"] == "***", settings
        assert settings["jellyfinUserId"] == "00000000000000000000000000000001", settings
        assert settings["jellyfinLibraryId"] == "00000000000000000000000000000002", settings

        targets = json.loads(
            digarr.succeed(f"curl -fsS {AUTH_HDR} {BASE}/api/v1/targets")
        )
        by_type = {t["type"]: t for t in targets}
        assert set(by_type) == {"lidarr", "slskd", "jellyfin-playlist"}, targets
        assert by_type["lidarr"]["config"].get("useServerConnection") is True, by_type["lidarr"]
        assert by_type["slskd"]["config"].get("lidarrTargetId") == by_type["lidarr"]["id"], by_type["slskd"]
        assert by_type["slskd"]["config"].get("lidarrDownloadPath") == "/persist/media/downloads/soulseek", by_type["slskd"]
        assert by_type["jellyfin-playlist"]["config"].get("userId") == "00000000000000000000000000000001", by_type["jellyfin-playlist"]

        # Exercise Digarr's real connection probes against the loopback stubs.
        for svc in ("lidarr", "jellyfin"):
            digarr.succeed(
                f"curl -fsS -X POST {AUTH_HDR} {CSRF_HDRS} -H 'Content-Type: application/json' -d '{{}}' {BASE}/api/v1/settings/test/{svc}"
            )

        for ttype, row in by_type.items():
            res = json.loads(
                digarr.succeed(
                    f"curl -fsS -X POST {AUTH_HDR} {CSRF_HDRS} {BASE}/api/v1/targets/{row['id']}/test"
                )
            )
            assert res.get("success") is True, f"target test failed for {ttype}: {res}"

    with subtest("digarr-reconcile second run is idempotent (changes=0)"):
        digarr.succeed("systemctl restart digarr-reconcile.service")
        inv_id = digarr.succeed("systemctl show -p InvocationID --value digarr-reconcile.service").strip()
        digarr.succeed("journalctl --sync")
        out = digarr.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id)} --no-pager")
        assert "changes=0" in out, f"expected idempotent run, got:\n{out}"

    with subtest("digarr-reconcile recovers from setting drift while preserving UI-managed targets"):
        digarr.succeed(
            f"curl -fsS -X POST {AUTH_HDR} {CSRF_HDRS} -H 'Content-Type: application/json' "
            f"-d '{{\"type\":\"slskd\",\"name\":\"Custom UI Soulseek\",\"config\":{{\"url\":\"http://127.0.0.1:5030\",\"apiKey\":\"ui-key\"}}}}' "
            f"{BASE}/api/v1/targets"
        )
        digarr.succeed(
            f"curl -fsS -X PATCH {AUTH_HDR} {CSRF_HDRS} -H 'Content-Type: application/json' "
            f"-d '{{\"lidarrUrl\":\"http://127.0.0.1:9999\"}}' {BASE}/api/v1/settings"
        )
        digarr.succeed("systemctl restart digarr-reconcile.service")
        inv_id2 = digarr.succeed("systemctl show -p InvocationID --value digarr-reconcile.service").strip()
        digarr.succeed("journalctl --sync")
        out2 = digarr.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id2)} --no-pager")
        assert "changes=1" in out2, f"expected drift recovery (changes=1), got:\n{out2}"

        restored = json.loads(digarr.succeed(f"curl -fsS {AUTH_HDR} {BASE}/api/v1/settings"))
        assert restored["lidarrUrl"] == "http://127.0.0.1:${toString lidarrPort}", restored
        targets_after = json.loads(digarr.succeed(f"curl -fsS {AUTH_HDR} {BASE}/api/v1/targets"))
        names_after = {t["name"] for t in targets_after}
        assert "Custom UI Soulseek" in names_after and "Soulseek (slskd)" in names_after, targets_after
  '';
}
