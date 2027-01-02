# VM test for Phase 3b confined services:
# - Wave 1: docs + docs-watcher (yifuwuqi), prometheus-adguard-exporter +
#   goaccess (yirukou). Proves RootDirectory confinement, PrivateUsers=yes,
#   non-vacuous /proc/$pid/root isolation, live mdbook rebuild via watchexec,
#   AdGuard metrics scraping, and GoAccess HTML + WebSocket generation.
# - Wave 2: sillytavern + loki + vector (yifuwuqi). Proves Node startup with
#   the passwd/CA binds, Loki /ready on its /persist data bind, and vector's
#   journalctl-in-chroot feeding the full vector -> nginx -> loki pipeline.
{ sopsNix }:
{ pkgs, ... }:
let
  allAddresses = import ../../../modules/addresses.nix;
  systemdHardening = (import ../../../modules/hardening).baseline;
  docsPort = allAddresses.hosts.yifuwuqi.services.docs.port;
  adguardPort = allAddresses.hosts.yirukou.services.adguardhome.port;
  lokiPort = allAddresses.hosts.yifuwuqi.services.loki.port;
  sillytavernPort = allAddresses.hosts.yifuwuqi.services.sillytavern.port;
  localLan = allAddresses.hosts.yifuwuqi.network.lan.ipv4.host;
in
{
  name = "service-confinement";

  defaults =
    { pkgs, ... }:
    {
      _module.args = {
        inherit allAddresses systemdHardening;
      };
      networking = {
        useNetworkd = true;
        useDHCP = false;
        firewall.enable = false;
      };
      environment.systemPackages = [
        pkgs.curl
        pkgs.iproute2
      ];
      # Match the servers' persistent journal so vector reads /var/log/journal
      # exactly like production.
      services.journald.settings.Journal.Storage = "persistent";
      system.activationScripts.confinementMarker.text = ''
        install -d -m 0700 /persist/keys/sops
        printf secret >/persist/keys/sops/marker
      '';
    };

  nodes = {
    central =
      { pkgs, ... }:
      {
        imports = [
          sopsNix.nixosModules.sops
          ../../../docs/service.nix
          ../../../modules/services/ingress/nginx
          ../../../modules/services/observe/monitoring/loki.nix
          ../../../modules/services/observe/monitoring/promtail.nix
          ../../../modules/services/ai/sillytavern
        ];
        # edge.nix assigns sops.secrets under mkIf, and mkIf still needs the
        # option declared. No secret is installed: the local role leaves that
        # assignment disabled.
        sops = {
          validateSopsFiles = false;
          defaultSopsFile = "/var/empty/secrets.yaml";
          age = {
            keyFile = "/var/empty/age.key";
            sshKeyPaths = [ ];
            generateKey = false;
          };
        };
        systemd.services.sops-install-secrets.enable = false;
        _module.args.addresses = allAddresses.hosts.yifuwuqi;
        networking = {
          hostName = "yifuwuqi";
          # Vector pushes to this address and nginx binds it. The test VLAN
          # creates eth1 but assigns 192.168.1.x, not the LAN address.
          interfaces.eth1.ipv4.addresses = [
            {
              address = localLan;
              prefixLength = 24;
            }
          ];
        };
        virtualisation.memorySize = 3072;
        docs.enable = true;
        services = {
          nginx.enable = true;
          loki.enable = true;
          vector.enable = true;
        };
        # The ingress rides plain HTTP here: the drill proves confinement, not
        # TLS (nginx-confinement covers the mTLS variant).
        yi = {
          ingress.role = "local";
          mtls.enable = false;
          services.sillytavern = {
            enable = true;
            tools = pkgs.callPackage ../../../packages/sillytavern { };
          };
        };

        system.activationScripts.seedDocsSrc.text = ''
          install -d -m 0755 /var/lib/gang-docs/src/src/plans
          install -d -m 0755 -o docs -g docs /var/lib/gang-docs/book
          cat >/var/lib/gang-docs/src/book.toml <<'EOF'
          [book]
          title = "Test Docs"
          src = "src"

          [preprocessor.mermaid]
          command = "mdbook-mermaid"
          EOF
          cat >/var/lib/gang-docs/src/src/SUMMARY.md <<'EOF'
          # Summary
          - [Intro](intro.md)
          EOF
          printf '# Intro\n\ninitial-docs-sentinel\n' >/var/lib/gang-docs/src/src/intro.md
        '';

        # Loki's persistent data root, provisioned like the production volume.
        system.activationScripts.seedLokiData.text = ''
          install -d -m 0750 -o loki -g loki /persist/monitoring/loki
        '';
      };

    edge =
      { lib, pkgs, ... }:
      let
        adguardStub = pkgs.writers.writePython3 "adguard-stub" { } ''
          import http.server
          import json

          ROUTES = {
              "/control/status": {
                  "running": True,
                  "protection_enabled": True,
                  "version": "0.107.0",
              },
              "/control/stats": {
                  "num_dns_queries": 42,
                  "num_blocked_filtering": 7,
                  "num_replaced_safebrowsing": 0,
                  "num_replaced_safesearch": 0,
                  "num_replaced_parental": 0,
                  "avg_processing_time": 0.002,
                  "top_queried_domains": [{"example.com": 10}],
                  "top_blocked_domains": [{"ads.example": 3}],
                  "top_clients": [{"10.42.0.2": 42}],
                  "top_upstreams_responses": [{"127.0.0.1:5335": 42}],
                  "top_upstreams_avg_time": [{"127.0.0.1:5335": 0.002}],
              },
              "/control/querylog": {"data": []},
              "/control/dhcp/status": {"enabled": False, "leases": []},
          }


          class Handler(http.server.BaseHTTPRequestHandler):
              def do_GET(self):
                  path = self.path.split("?", 1)[0]
                  payload = ROUTES.get(path, {})
                  body = json.dumps(payload).encode()
                  self.send_response(200)
                  self.send_header("Content-Type", "application/json")
                  self.send_header("Content-Length", str(len(body)))
                  self.end_headers()
                  self.wfile.write(body)

              def log_message(self, *args):
                  pass


          http.server.HTTPServer(("127.0.0.1", ${toString adguardPort}), Handler).serve_forever()
        '';
      in
      {
        imports = [
          ../../../modules/services/observe/monitoring/adguard-exporter
          ../../../hosts/yirukou/goaccess.nix
        ];
        _module.args.addresses = allAddresses.hosts.yirukou;
        networking.hostName = "yirukou";

        users = {
          groups.nginx = { };
          users.nginx = {
            isSystemUser = true;
            group = "nginx";
          };
        };

        services.prometheus.exporters.adguard = {
          enable = true;
          scrapeInterval = "1";
        };

        systemd.services = {
          adguardhome = {
            description = "AdGuard Home API stub";
            wantedBy = [ "multi-user.target" ];
            serviceConfig.ExecStart = "${adguardStub}";
          };
          nginx = {
            description = "Stub nginx owning /var/log/nginx for goaccess";
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              User = "nginx";
              Group = "nginx";
              LogsDirectory = "nginx";
              LogsDirectoryMode = "0750";
              ExecStartPre = lib.getExe (
                pkgs.writeShellApplication {
                  name = "seed-nginx-log";
                  text = ''
                    printf '10.42.0.2 - - [16/Dec/2026:16:00:00 -0300] "GET /confinement-probe HTTP/1.1" 200 123 "-" "curl/8"\n' \
                      >/var/log/nginx/access.log
                  '';
                }
              );
              ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
            };
          };
        };
      };
  };

  testScript = ''
    def check_confined(node, unit, bin_path=None):
        node.wait_for_unit(f"{unit}.service")
        root = node.succeed(f"systemctl show -p RootDirectory --value {unit}").strip()
        assert root == f"/run/confinement/{unit}.service", root
        users = node.succeed(f"systemctl show -p PrivateUsers --value {unit}").strip()
        assert users == "yes", users
        pid = node.succeed(f"systemctl show -p MainPID --value {unit}").strip()
        assert pid.isdigit() and int(pid) > 1, pid
        node.succeed(f"test -x /proc/{pid}/root/bin/sh")
        if bin_path is not None:
            node.succeed(f"test -x /proc/{pid}/root{bin_path}")
        node.succeed(
            f"test -f /persist/keys/sops/marker && test ! -e /proc/{pid}/root/persist/keys/sops/marker"
        )
        node.succeed(
            "outside=$(readlink -f /run/current-system/sw/bin/nix-store) && "
            f"test -e \"$outside\" && test ! -e \"/proc/{pid}/root$outside\""
        )

    start_all()

    check_confined(central, "docs", "${pkgs.darkhttpd}/bin/darkhttpd")
    check_confined(central, "docs-watcher", "${pkgs.watchexec}/bin/watchexec")
    central.succeed(
        "curl --fail --silent --show-error http://127.0.0.1:${toString docsPort}/intro.html "
        # grep -q exits on the first match and SIGPIPEs curl (exit 23) under
        # pipefail, failing the assertion even on a match; plain grep reads to
        # EOF so the pipeline reflects the match only.
        "| grep initial-docs-sentinel >/dev/null"
    )
    central.succeed(
        "printf '# Intro\\n\\nrebuilt-docs-sentinel\\n' >/var/lib/gang-docs/src/src/intro.md"
    )
    central.wait_until_succeeds(
        "curl --fail --silent --show-error http://127.0.0.1:${toString docsPort}/intro.html "
        "| grep rebuilt-docs-sentinel >/dev/null"
    )

    check_confined(edge, "prometheus-adguard-exporter")
    edge.wait_for_open_port(9617)
    edge.wait_until_succeeds(
        "curl --fail --silent --show-error http://127.0.0.1:9617/metrics "
        "| grep '^adguard_dns_queries_total 42' >/dev/null"
    )

    check_confined(edge, "goaccess", "${pkgs.goaccess}/bin/goaccess")
    edge.wait_for_open_port(7890)
    edge.wait_until_succeeds("grep -q confinement-probe /var/lib/goaccess/index.html")
    edge.succeed(
        "grep -q 'wss://goaccess.${allAddresses.baseDomain}:443/ws' /var/lib/goaccess/index.html"
    )
    goaccess_listeners = edge.succeed(
        "ss -tln | awk '$4 ~ /:7890$/ { print $4 }'"
    ).strip().splitlines()
    assert goaccess_listeners == ["127.0.0.1:7890"], f"expected loopback only, got {goaccess_listeners}"

    # --- Wave 2 (yifuwuqi): sillytavern, loki, vector ---
    central.wait_for_open_port(${toString sillytavernPort})
    check_confined(central, "sillytavern")
    central.succeed(
        "curl --fail --silent --show-error -o /dev/null http://127.0.0.1:${toString sillytavernPort}/"
    )

    check_confined(central, "loki", "${pkgs.grafana-loki}/bin/loki")
    central.wait_for_open_port(${toString lokiPort})
    central.wait_until_succeeds(
        "curl --fail --silent --show-error http://127.0.0.1:${toString lokiPort}/ready"
    )

    check_confined(central, "vector", "${pkgs.vector}/bin/vector")
    central.wait_until_succeeds(
        "journalctl -u vector --no-pager | grep -q 'Starting journalctl'"
    )
    central.fail(
        "journalctl -u vector --no-pager | grep -qE 'Failed to get boot ID|No such file or directory'"
    )
    # End to end: vector's journalctl (inside the chroot) -> confined nginx
    # ingress -> loki, with vector's own host label on the stream.
    central.wait_until_succeeds(
        "curl --fail --silent --show-error --get "
        "http://127.0.0.1:${toString lokiPort}/loki/api/v1/query_range "
        "--data-urlencode 'query={host=\"yifuwuqi\"}' "
        "--data-urlencode 'limit=1' | grep '\"values\"' >/dev/null"
    )
  '';
}
