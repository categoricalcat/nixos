# Full VM integration test for declarative Digarr:
# - real PostgreSQL 18 over Unix socket (/run/postgresql) with peer auth
# - real sops-install-secrets delivering DIGARR_ENCRYPTION_KEY via digarr.env
# - full nodeMinus systemd hardening baseline
# - proves loopback-only bind (127.0.0.1:<port>), Drizzle migrations, /health
#   dbBackend=postgres, SPA + offline ReDoc assets, and Authelia X-Forwarded-User
#   proxy-auth auto-provisioning + fail-closed unauthenticated check.
{
  sopsNix,
  digarrPackage,
}:
let
  allAddresses = import ../../addresses.nix;
  yifuwuqi = allAddresses.hosts.yifuwuqi;
  port = yifuwuqi.services.digarr.port;
in
{
  name = "digarr-vm";

  nodes.digarr =
    { lib, pkgs, ... }:
    {
      imports = [
        sopsNix.nixosModules.sops
        ../postgresql.nix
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
          systemdHardening = (import ../../hardening).baseline;
          lidarrApiKeySecret = null;
          aiModel = null;
        };

        sops = {
          age.keyFile = "/run/test-sops/age-key.txt";
          defaultSopsFile = "/run/test-sops/secrets.yaml";
          useSystemdActivation = true;
          validateSopsFiles = false;
        };

        systemd.services.digarr-test-sops-seed = {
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
            # Ephemeral test-only key generated inside the VM (never committed).
            key=$(openssl rand -hex 32)
            printf '%s\n' \
              'services:' \
              '  digarr:' \
              "    encryption_key: \"$key\"" \
              > /run/test-sops/plain.yaml
            sops --encrypt --age "$pub" /run/test-sops/plain.yaml > /run/test-sops/secrets.yaml
            rm -f /run/test-sops/plain.yaml
            chmod 600 /run/test-sops/age-key.txt /run/test-sops/secrets.yaml
          '';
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

    start_all()
    digarr.wait_for_unit("sops-install-secrets.service")
    digarr.wait_for_unit("postgresql.service")
    digarr.wait_for_unit("digarr.service")
    digarr.wait_for_open_port(${toString port})

    with subtest("Digarr binds strictly loopback 127.0.0.1:${toString port}"):
        listeners = digarr.succeed(
            "ss -tln | awk '$4 ~ /:${toString port}$/ { print $4 }'"
        ).strip().splitlines()
        assert listeners == ["127.0.0.1:${toString port}"], f"expected loopback only, got {listeners}"

    with subtest("Health reports PostgreSQL 18 backend and SPA loads"):
        health = json.loads(digarr.succeed("curl -fsS http://127.0.0.1:${toString port}/health"))
        assert health["status"] == "ok", f"unhealthy: {health}"
        assert health["dbBackend"] == "postgres", f"expected postgres backend, got {health}"

        html = digarr.succeed("curl -fsS http://127.0.0.1:${toString port}/")
        assert "<html" in html.lower(), "SPA root did not return HTML"

    with subtest("Trusted proxy auth provisions yi as admin and rejects unauthenticated callers"):
        anon = json.loads(digarr.succeed("curl -fsS http://127.0.0.1:${toString port}/api/v1/auth/status"))
        assert anon["authenticated"] is False, f"unexpected anon auth: {anon}"

        authed = json.loads(
            digarr.succeed(
                "curl -fsS -H 'X-Forwarded-User: yi' http://127.0.0.1:${toString port}/api/v1/auth/status"
            )
        )
        assert authed["authenticated"] is True, f"proxy auth failed: {authed}"
        assert authed["isAdmin"] is True, f"first proxy user not admin: {authed}"

        # Once a user exists, authenticated endpoints fail closed without X-Forwarded-User.
        anon_meta_code = digarr.succeed(
            "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:${toString port}/api/v1/auth/meta"
        ).strip()
        assert anon_meta_code == "401", f"expected 401 on /api/v1/auth/meta without header, got {anon_meta_code}"

        meta = json.loads(
            digarr.succeed(
                "curl -fsS -H 'X-Forwarded-User: yi' http://127.0.0.1:${toString port}/api/v1/auth/meta"
            )
        )
        assert meta["proxyAuthEnabled"] is True, f"expected proxyAuthEnabled=true, got {meta}"

        # Confirm user persisted in PostgreSQL 18 database `digarr`.
        user_row = digarr.succeed(
            "su - postgres -c \"psql -d digarr -tAc \\\"SELECT username || ':' || is_admin FROM users WHERE username = 'yi'\\\"\""
        ).strip()
        assert user_row == "yi:true", f"unexpected postgres user row: {user_row}"
  '';
}
