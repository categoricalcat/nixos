# Full VM integration test for declarative Jellyfin v12.4:
# - reuses yifuwuqi's actual i18n, system, encoding, branding, libraries, and users
# - pure preStart network.xml binds strictly 127.0.0.1:24096 with no UDP 7359 on first boot
# - cold-start /Startup/* wizard + REST API convergence + locale-derived languages
# - EnableMetrics in-process restart exposes real Prometheus /metrics matching the Grafana dashboard
# - jellyfin-seed-apikey preStart seeds sops API key into jellyfin.db as User=jellyfin
# - dirty-state drift converges and a rerun is strictly idempotent (changes=0, restarted=false)
{
  sopsNix,
  jellyfinPackage,
  hostConfig,
}:
let
  hostJf = hostConfig.yi.services.jellyfin;
  port = hostJf.network.internalHttpPort;
  apiKey = "77777777777777777777777777777777";
in
{
  name = "jellyfin-vm";

  nodes.media =
    { pkgs, ... }:
    {
      imports = [
        sopsNix.nixosModules.sops
        ./jellyfin.nix
      ];

      virtualisation = {
        cores = 4;
        diskSize = 4096;
        memorySize = 2048;
      };
      documentation.doc.enable = false;
      time.timeZone = "UTC";
      i18n = {
        inherit (hostConfig.i18n) defaultLocale extraLocales;
      };
      networking = {
        hostName = "media";
        useNetworkd = true;
        useDHCP = false;
        firewall.enable = false;
      };

      services.jellyfin.enable = true;

      yi.services.jellyfin = {
        package = jellyfinPackage;
        systemdHardening = (import ../../hardening).baseline;
        # The QEMU test VM has no physical DRM render node; keep DeviceAllow off
        # while still exercising yifuwuqi's full VA-API encoding JSON over the REST API.
        hardwareAcceleration.enable = false;
        network = {
          internalHttpPort = port;
          autoDiscovery = false;
          localNetworkAddresses = [ "127.0.0.1" ];
          inherit (hostJf.network) knownProxies localNetworkSubnets;
        };
        inherit (hostJf)
          system
          encoding
          branding
          libraries
          users
          plugins
          ;
      };

      sops = {
        age.keyFile = "/run/test-sops/age-key.txt";
        defaultSopsFile = "/run/test-sops/secrets.yaml";
        useSystemdActivation = true;
        validateSopsFiles = false;
      };

      systemd = {
        tmpfiles.rules = map (p: "d ${p} 2775 root media - -") (
          pkgs.lib.concatMap (l: l.paths) hostJf.libraries
        );

        services.jellyfin-test-sops-seed = {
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
            cat > /run/test-sops/plain.yaml <<'YAML'
            services:
              jellyfin:
                api_key: "${apiKey}"
            samba:
              credentials:
                yi: |
                  username=yi
                  password=test-jellyfin-pass
            YAML
            sops --encrypt --age "$pub" /run/test-sops/plain.yaml > /run/test-sops/secrets.yaml
            rm -f /run/test-sops/plain.yaml
            chmod 600 /run/test-sops/age-key.txt /run/test-sops/secrets.yaml
          '';
        };
      };

      environment.systemPackages = [
        pkgs.curl
        pkgs.jq
        pkgs.python3
      ];
    };

  testScript = ''
    import json
    import shlex

    BASE = "http://127.0.0.1:${toString port}"
    API_KEY = "${apiKey}"

    def api(endpoint: str, method: str = "GET", payload=None):
        py = (
            "import json, sys, urllib.request; "
            "data = None if len(sys.argv) < 5 else sys.argv[4].encode(); "
            "req = urllib.request.Request(sys.argv[1], data=data, method=sys.argv[3], "
            "headers={'Authorization': f'MediaBrowser Token=\"{sys.argv[2]}\"', 'Content-Type': 'application/json'}); "
            "resp = urllib.request.urlopen(req, timeout=15); "
            "raw = resp.read().decode(); "
            "print(raw or 'null')"
        )
        args = [f"{BASE}/{endpoint.lstrip('/')}", API_KEY, method]
        if payload is not None:
            args.append(json.dumps(payload))
        quoted = " ".join(json.dumps(a) for a in args)
        return json.loads(media.succeed(f"python3 -c {json.dumps(py)} {quoted}"))

    start_all()
    media.wait_for_unit("sops-install-secrets.service")
    media.wait_for_unit("jellyfin.service")
    media.wait_for_unit("jellyfin-reconcile.service")

    with subtest("First boot binds strictly 127.0.0.1:${toString port} with no UDP 7359"):
        tcp = media.succeed("ss -tln | awk '$4 ~ /:(24096|8096)$/ { print $4 }'").strip().splitlines()
        assert tcp == ["127.0.0.1:${toString port}"], f"expected only 127.0.0.1:${toString port}, got {tcp}"
        udp = media.succeed("ss -uln | awk '$4 ~ /:(7359|1900)$/ { print $4 }'").strip()
        assert udp == "", f"unexpected discovery UDP listener: {udp}"

    with subtest("EnableMetrics restart exposed real Prometheus metrics on loopback"):
        metrics = media.succeed(f"curl -sf {BASE}/metrics")
        for expected in (
            "http_requests_received_total",
            "http_request_duration_seconds_bucket",
            "http_requests_in_progress",
        ):
            assert expected in metrics, f"missing expected Prometheus metric {expected}"

    with subtest("preStart jellyfin-seed-apikey activates SOPS API key auth after restart"):
        media.succeed("systemctl restart jellyfin.service")
        media.wait_until_succeeds(f'test "$(curl -sf {BASE}/health)" = "Healthy"')

        sys_cfg = api("System/Configuration")
        assert sys_cfg["ServerName"] == "yifuwuqi", sys_cfg
        assert sys_cfg["UICulture"] == "pt-BR", sys_cfg
        assert sys_cfg["PreferredMetadataLanguage"] == "pt", sys_cfg
        assert sys_cfg["MetadataCountryCode"] == "BR", sys_cfg
        assert sys_cfg["EnableMetrics"] is True, sys_cfg
        assert sys_cfg["TrickplayOptions"]["EnableHwAcceleration"] is True, sys_cfg["TrickplayOptions"]
        assert sys_cfg["TrickplayOptions"]["EnableHwEncoding"] is False, sys_cfg["TrickplayOptions"]
        assert sys_cfg["TrickplayOptions"]["Qscale"] == 2, sys_cfg["TrickplayOptions"]

        enc = api("System/Configuration/encoding")
        assert enc["HardwareAccelerationType"] == "vaapi", enc
        assert enc["VaapiDevice"] == "/dev/dri/renderD128", enc
        assert enc["EnableHardwareEncoding"] is True, enc
        assert enc["AllowHevcEncoding"] is True, enc
        assert enc["AllowAv1Encoding"] is False, enc
        assert enc["HardwareDecodingCodecs"] == ["h264", "hevc", "vp9", "av1"], enc
        assert enc["EnableTonemapping"] is True, enc
        assert enc["TonemappingAlgorithm"] == "bt2390", enc
        assert enc["DeinterlaceMethod"] == "bwdif", enc
        assert enc["DeinterlaceDoubleRate"] is True, enc
        assert enc["EnableAudioVbr"] is True, enc
        assert enc["H264Crf"] == 18 and enc["H265Crf"] == 22, enc

        folders = {f["Name"]: f for f in api("Library/VirtualFolders")}
        assert set(folders) == {"Movies", "Shows", "Music", "Books"}, folders.keys()
        for name in ("Movies", "Shows"):
            subs = folders[name]["LibraryOptions"]["SubtitleDownloadLanguages"]
            assert subs == ["pt-br", "en"], f"{name} subs={subs}"

        users = {u["Name"]: u for u in api("Users")}
        assert "yi" in users, users.keys()
        assert users["yi"]["Policy"]["IsAdministrator"] is True, users["yi"]["Policy"]
        assert users["yi"]["Configuration"]["SubtitleLanguagePreference"] == "por", users["yi"]["Configuration"]

    with subtest("Dirty drift converges and subsequent reconcile is strictly idempotent"):
        drifted_sys = api("System/Configuration")
        drifted_sys["ServerName"] = "drifted-name"
        api("System/Configuration", "POST", drifted_sys)

        drifted_enc = api("System/Configuration/encoding")
        drifted_enc["H264Crf"] = 30
        api("System/Configuration/encoding", "POST", drifted_enc)

        media.succeed("systemctl restart jellyfin-reconcile.service")
        assert api("System/Configuration")["ServerName"] == "yifuwuqi"
        assert api("System/Configuration/encoding")["H264Crf"] == 18

        media.succeed("systemctl restart jellyfin-reconcile.service")
        inv_id = media.succeed("systemctl show -p InvocationID --value jellyfin-reconcile.service").strip()
        logs = media.succeed(f"journalctl _SYSTEMD_INVOCATION_ID={shlex.quote(inv_id)} --no-pager")
        assert "changes=0, restarted=false" in logs, f"expected idempotent run, got:\n{logs}"
  '';
}
