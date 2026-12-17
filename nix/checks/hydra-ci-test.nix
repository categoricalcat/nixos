# Disposable VM compatibility test for Hydra CI (Phase 2 steps 1–3):
# - Fleet Nix 2.35.6 (`pkgs.nix`), locked flakes, PostgreSQL socket init +
#   restart (`hydra-init` as sole DB owner; no `pgDatabases`/`ensureDatabases`).
# - Local (`coordinator`) + remote (`builder`) gRPC builds, KVM routing, and
#   no recursive offloading when `nix.distributedBuilds` is enabled on host.
# - Trusted Ed25519 upstream substitution (0 builder executions; builder would
#   `exit 1` if executed).
# - Failed dependency (`buildstatus = 2`) alongside an independent successful
#   job (`buildstatus = 0`) in the same evaluation.
# - Shared dependency deduplication + replay counting real builder executions
#   (not Hydra rows) across both VMs.
# - Builder disconnection (`yitaishi` offline), local progress without remote
#   builder, held KVM job, and recovery on reconnect.
# - Pinned Hydra API (flake rev attribution, eval membership, output paths,
#   terminal status, reused builds), signed Gitea webhooks from real Forgejo
#   (`POST /api/push-gitea`), `GiteaStatus.pm` non-support on flake jobsets,
#   and Forgejo commit status reporting.
{ nixpkgs, hydraBridge }:
{ pkgs, lib, ... }:
let
  inherit (import (nixpkgs + "/nixos/tests/hydra/common.nix")) baseConfig;
  nixPkg = pkgs.nix;

  mkLockedFlake =
    name: jobsNix:
    pkgs.runCommand name { } ''
      mkdir "$out"
      cat > "$out/flake.nix" <<'EOF'
      {
        description = "Locked hydra-ci fixture.";
        outputs = { self }:
          let
            mkDrv = name: cmd: extra: derivation ({
              inherit name;
              system = "x86_64-linux";
              builder = "/bin/sh";
              args = [ "-c" cmd ];
            } // extra);
            sharedDep = mkDrv "hydra-ci-shared-dep" "echo shared-v1 > ''$out" { };
            brokenDep = mkDrv "hydra-ci-broken-dep" "echo broken >&2; exit 1" { };
          in {
            hydraJobs = {
      ${jobsNix}
            };
          };
      }
      EOF
      cat > "$out/flake.lock" <<'EOF'
      {
        "nodes": { "root": { "inputs": {} } },
        "root": "root",
        "version": 7
      }
      EOF
    '';

  flakeV1 = mkLockedFlake "hydra-ci-flake-v1" ''
    local-job = mkDrv "hydra-ci-local" "echo local > ''$out" {
      requiredSystemFeatures = [ "local-only" ];
    };
    remote-job = mkDrv "hydra-ci-remote" "echo remote > ''$out" {
      requiredSystemFeatures = [ "remote-only" ];
    };
    kvm-job = mkDrv "hydra-ci-kvm" "echo kvm-ok > ''$out" {
      requiredSystemFeatures = [ "kvm" ];
    };
    sub-job = mkDrv "hydra-ci-sub" "echo MUST_NOT_BUILD >&2; exit 1" { };
    consumer-a = mkDrv "hydra-ci-consumer-a" "read -r v < ''${sharedDep}; echo consumer-a:''$v > ''$out" { };
    consumer-b = mkDrv "hydra-ci-consumer-b" "read -r v < ''${sharedDep}; echo consumer-b:''$v > ''$out" { };
    broken-dep = brokenDep;
    dependent-on-broken = mkDrv "hydra-ci-dep-broken" "read -r v < ''${brokenDep}; echo ''$v > ''$out" { };
    independent-ok = mkDrv "hydra-ci-independent-ok" "echo independent > ''$out" { };
  '';

  flakeReplay = mkLockedFlake "hydra-ci-flake-replay" ''
    consumer-a = mkDrv "hydra-ci-consumer-a" "read -r v < ''${sharedDep}; echo consumer-a:''$v > ''$out" { };
    consumer-c = mkDrv "hydra-ci-consumer-c" "read -r v < ''${sharedDep}; echo consumer-c:''$v > ''$out" { };
  '';

  flakeOffline = mkLockedFlake "hydra-ci-flake-offline" ''
    offline-local-progress = mkDrv "hydra-ci-offline-local" "echo offline-local > ''$out" { };
    offline-kvm-queued = mkDrv "hydra-ci-offline-kvm" "echo offline-kvm > ''$out" {
      requiredSystemFeatures = [ "kvm" ];
    };
  '';

  demoFlakeNix = pkgs.writeText "demo-flake.nix" ''
    {
      description = "Git flake fixture for Phase 2.3";
      outputs = { self }: {
        hydraJobs = {
          always-same = derivation {
            name = "hydra-ci-git-same";
            system = "x86_64-linux";
            builder = "/bin/sh";
            args = [ "-c" "echo same > $out" ];
          };
          changes-with-rev = derivation {
            name = "hydra-ci-git-rev";
            system = "x86_64-linux";
            builder = "/bin/sh";
            args = [ "-c" "echo ''${self.rev} > $out" ];
          };
        };
      };
    }
  '';

  demoFlakeLock = pkgs.writeText "demo-flake.lock" ''
    {
      "nodes": { "root": { "inputs": {} } },
      "root": "root",
      "version": 7
    }
  '';

  hydraPutJobset = pkgs.writeShellApplication {
    name = "hydra-put-jobset";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      jobset="$1"
      flake_uri="$2"
      interval="''${3:-60}"
      url=http://localhost:3000
      cookie=/run/hydra-test-cookie.txt
      if [ ! -f "$cookie" ]; then
        curl --fail --silent --show-error --referer "$url" \
          -H "Accept: application/json" -H "Content-Type: application/json" \
          -c "$cookie" \
          -d '{"username":"admin","password":"admin"}' \
          -X POST "$url/login"
        curl --fail --silent --show-error --referer "$url" \
          -H "Accept: application/json" -H "Content-Type: application/json" \
          -b "$cookie" \
          -d '{"displayname":"CI","enabled":"1","visible":"1"}' \
          -X PUT "$url/project/ci"
      fi
      curl --fail --silent --show-error --referer "$url" \
        -H "Accept: application/json" -H "Content-Type: application/json" \
        -b "$cookie" \
        -d @- \
        -X PUT "$url/jobset/ci/$jobset" <<EOF
      {
        "description": "Locked flake $jobset",
        "checkinterval": "$interval",
        "enabled": "1",
        "visible": "1",
        "keepnr": "1",
        "type": 1,
        "flake": "$flake_uri"
      }
      EOF
    '';
  };

  seedUpstreamCache = pkgs.writeShellApplication {
    name = "seed-upstream-cache";
    runtimeInputs = [
      nixPkg
      pkgs.coreutils
    ];
    text = ''
      flake_path="$1"
      sub_out=$(nix eval --raw "path:''${flake_path}#hydraJobs.sub-job.outPath")
      base=$(basename "$sub_out")
      mkdir -p /tmp/upstream-store/nix/store /var/cache/upstream-cache /run/upstream-cache
      printf 'from-trusted-upstream-cache\n' > "/tmp/upstream-store/nix/store/$base"
      nix-store --dump "/tmp/upstream-store/nix/store/$base" > /tmp/sub.nar
      nar_hash=$(nix-hash --flat --type sha256 /tmp/sub.nar)
      nar_size=$(stat -c %s /tmp/sub.nar)
      printf '%s\n%s\n%s\n\n0\n' "$sub_out" "$nar_hash" "$nar_size" \
        | nix-store --store local?root=/tmp/upstream-store --load-db
      nix key generate-secret --key-name upstream-test-1 > /run/upstream-cache/secret
      nix key convert-secret-to-public < /run/upstream-cache/secret > /run/upstream-cache/pub
      nix store sign --store local?root=/tmp/upstream-store \
        --key-file /run/upstream-cache/secret "$sub_out"
      nix copy --from local?root=/tmp/upstream-store \
        --to "file:///var/cache/upstream-cache?compression=none" "$sub_out"
      {
        printf 'extra-substituters = file:///var/cache/upstream-cache\n'
        printf 'extra-trusted-public-keys = %s\n' "$(cat /run/upstream-cache/pub)"
      } > /run/upstream-cache/nix.conf
      rm -rf /tmp/upstream-store /tmp/sub.nar
    '';
  };

  nixModule = {
    nix = {
      enable = true;
      package = lib.mkForce nixPkg;
      settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        substituters = lib.mkForce [ ];
      };
    };
  };
in
{
  name = "hydra-ci";
  nodes = {
    coordinator =
      { config, ... }:
      {
        imports = [
          baseConfig
          nixModule
        ];
        virtualisation.vlans = [ 1 ];
        networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
          {
            address = "192.168.1.1";
            prefixLength = 24;
          }
        ];
        networking.firewall.allowedTCPPorts = [ config.services.hydra.queueRunner.grpc.port ];
        nix = {
          # Exercise ordinary host distributed builds alongside Hydra: an
          # unreachable high-priority machine must never be contacted by
          # hydra-builder builds (no recursive offloading).
          distributedBuilds = true;
          buildMachines = [
            {
              hostName = "192.0.2.1";
              sshUser = "nobody";
              systems = [ "x86_64-linux" ];
              maxJobs = 100;
              speedFactor = 9999;
              supportedFeatures = [
                "local-only"
                "kvm"
                "benchmark"
                "big-parallel"
                "nixos-test"
              ];
            }
          ];
          settings = {
            extra-system-features = [ "local-only" ];
            max-jobs = 2;
          };
          extraOptions = "!include /run/upstream-cache/nix.conf";
        };
        services = {
          forgejo = {
            enable = true;
            database.type = "sqlite3";
            settings = {
              server = {
                HTTP_ADDR = "127.0.0.1";
                HTTP_PORT = 3001;
                DOMAIN = "127.0.0.1";
                ROOT_URL = "http://127.0.0.1:3001/";
                START_SSH_SERVER = false;
              };
              service.DISABLE_REGISTRATION = true;
              webhook.ALLOWED_HOST_LIST = "loopback";
            };
          };
          hydra = {
            useSubstitutes = true;
            extraConfig = ''
              <webhooks>
                <gitea>
                  secret = fixture-webhook-hmac
                </gitea>
              </webhooks>
              <gitea_authorization>
                test = fixture-gitea-auth
              </gitea_authorization>
            '';
            queueRunner = {
              grpc.address = "0.0.0.0";
              settings.dispatchTriggerTimerInS = 5;
            };
          };
          hydra-builder = {
            queueRunnerAddr = lib.mkForce "http://192.168.1.1:${toString config.services.hydra.queueRunner.grpc.port}";
            settings = {
              systems = [ "x86_64-linux" ];
              supportedFeatures = [ "local-only" ];
              mandatoryFeatures = [ ];
              speedFactor = 1;
              pingInterval = 2;
            };
          };
        };
        environment.systemPackages = [
          config.services.forgejo.package
          pkgs.git
          hydraBridge
          hydraPutJobset
          seedUpstreamCache
        ];
      };

    builder = {
      imports = [ nixModule ];
      virtualisation.vlans = [ 1 ];
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = "192.168.1.2";
          prefixLength = 24;
        }
      ];
      nix.settings.extra-system-features = [
        "remote-only"
        "kvm"
      ];
      services.hydra-builder = {
        enable = true;
        queueRunnerAddr = "http://192.168.1.1:50051";
        settings = {
          systems = [ "x86_64-linux" ];
          supportedFeatures = [
            "remote-only"
            "kvm"
          ];
          mandatoryFeatures = [ ];
          speedFactor = 10;
          pingInterval = 2;
        };
      };
    };
  };

  testScript = ''
    import json
    import urllib.parse

    start_all()
    coordinator.wait_for_unit("multi-user.target")
    coordinator.wait_for_unit("postgresql.target")
    coordinator.wait_for_file("/run/postgresql/.s.PGSQL.5432")
    coordinator.wait_for_unit("hydra-init.service")
    coordinator.wait_for_unit("hydra-queue-runner.service")
    coordinator.wait_for_unit("hydra-evaluator.service")
    coordinator.wait_for_unit("hydra-server.service")
    coordinator.wait_for_open_port(3000)
    coordinator.wait_for_unit("forgejo.service")
    coordinator.wait_for_open_port(3001)
    builder.wait_for_unit("hydra-builder.service")
    coordinator.wait_for_unit("hydra-builder.service")

    for node in (coordinator, builder):
        version = node.succeed("nix --version")
        assert "${nixPkg.version}" in version, version

    # Confirm the host distributed-builds trap is configured on coordinator.
    assert "192.0.2.1" in coordinator.succeed("cat /etc/nix/machines")

    # Seed a signed upstream binary cache for sub-job before restarting daemons.
    coordinator.succeed("seed-upstream-cache ${flakeV1}")
    coordinator.succeed("systemctl restart nix-daemon.service")

    # hydra-init created the database. Restart PostgreSQL and require the same
    # socket and database to recover with no second DB provisioner.
    coordinator.succeed("systemctl restart postgresql.service")
    coordinator.wait_for_unit("postgresql.target")
    coordinator.wait_for_file("/run/postgresql/.s.PGSQL.5432")
    coordinator.wait_for_unit("hydra-init.service")
    coordinator.wait_for_unit("hydra-queue-runner.service")
    coordinator.wait_for_unit("hydra-evaluator.service")
    coordinator.wait_for_unit("hydra-server.service")
    coordinator.wait_for_open_port(3000)
    assert coordinator.succeed("runuser -u postgres -- psql -d hydra -tAc 'SELECT 1'").strip() == "1"

    def wait_machines(count):
        coordinator.wait_until_succeeds(
            f'curl -fsSL -H "Accept: application/json" http://localhost:3000/machines | jq -e "length == {count}"'
        )

    def wait_eval_id(jobset):
        coordinator.wait_until_succeeds(
            f'curl -fsS -H "Accept: application/json" http://localhost:3000/jobset/ci/{jobset}/evals | jq -e ".evals | length >= 1"'
        )
        return coordinator.succeed(
            f'curl -fsS -H "Accept: application/json" http://localhost:3000/jobset/ci/{jobset}/evals | jq -r ".evals[0].id"'
        ).strip()

    def wait_finished(eval_id, job, expected_status):
        coordinator.wait_until_succeeds(
            'curl -fsSL -H "Accept: application/json" '
            f'http://localhost:3000/eval/{eval_id}/job/{job} | jq -e ".finished == 1"'
        )
        raw = coordinator.succeed(
            'curl -fsSL -H "Accept: application/json" '
            f'http://localhost:3000/eval/{eval_id}/job/{job}'
        )
        build = json.loads(raw)
        assert build["buildstatus"] == expected_status, (
            f"eval {eval_id}/{job}: expected buildstatus {expected_status}, got {build['buildstatus']}"
        )
        return build

    def psql(query):
        return coordinator.succeed(
            f'runuser -u postgres -- psql -d hydra -tAc "{query}"'
        ).strip()

    def count_builder_executions(drv_suffix):
        total = 0
        for node in (coordinator, builder):
            logs = node.succeed("journalctl -u hydra-builder.service -o cat --no-pager")
            total += sum(
                1 for line in logs.splitlines() if "Building " in line and drv_suffix in line
            )
        return total

    coordinator.succeed("hydra-create-user admin --role admin --password admin")
    wait_machines(2)

    # --- Phase 2.1 + 2.2 Wave 1: local, remote, KVM, substitution, shared dep, failure isolation ---
    coordinator.succeed("hydra-put-jobset v1 path:${flakeV1}")
    eval_v1 = wait_eval_id("v1")

    local_b = wait_finished(eval_v1, "local-job", 0)
    remote_b = wait_finished(eval_v1, "remote-job", 0)
    kvm_b = wait_finished(eval_v1, "kvm-job", 0)
    sub_b = wait_finished(eval_v1, "sub-job", 0)
    cons_a = wait_finished(eval_v1, "consumer-a", 0)
    cons_b = wait_finished(eval_v1, "consumer-b", 0)
    wait_finished(eval_v1, "broken-dep", 1)
    wait_finished(eval_v1, "dependent-on-broken", 2)
    indep_b = wait_finished(eval_v1, "independent-ok", 0)

    assert coordinator.succeed(f"cat {local_b['buildoutputs']['out']['path']}").strip() == "local"
    assert coordinator.succeed(f"cat {remote_b['buildoutputs']['out']['path']}").strip() == "remote"
    assert coordinator.succeed(f"cat {kvm_b['buildoutputs']['out']['path']}").strip() == "kvm-ok"
    assert coordinator.succeed(f"cat {sub_b['buildoutputs']['out']['path']}").strip() == "from-trusted-upstream-cache"
    assert coordinator.succeed(f"cat {cons_a['buildoutputs']['out']['path']}").strip() == "consumer-a:shared-v1"
    assert coordinator.succeed(f"cat {cons_b['buildoutputs']['out']['path']}").strip() == "consumer-b:shared-v1"
    assert coordinator.succeed(f"cat {indep_b['buildoutputs']['out']['path']}").strip() == "independent"

    assert "coordinator" in psql(
        f"SELECT machine FROM buildsteps WHERE drvpath = '{local_b['drvpath']}' AND type = 0 AND status = 0 LIMIT 1"
    )
    assert "builder" in psql(
        f"SELECT machine FROM buildsteps WHERE drvpath = '{remote_b['drvpath']}' AND type = 0 AND status = 0 LIMIT 1"
    )
    assert "builder" in psql(
        f"SELECT machine FROM buildsteps WHERE drvpath = '{kvm_b['drvpath']}' AND type = 0 AND status = 0 LIMIT 1"
    )

    # sub-job must have been substituted (type=1), never executed on a builder.
    assert int(psql(
        f"SELECT count(*) FROM buildsteps WHERE drvpath = '{sub_b['drvpath']}' AND type = 1 AND status = 0"
    )) >= 1
    assert int(psql(
        f"SELECT count(*) FROM buildsteps WHERE drvpath = '{sub_b['drvpath']}' AND type = 0"
    )) == 0
    assert count_builder_executions("-hydra-ci-sub.drv") == 0

    # shared-dep must execute exactly once across both consumers.
    assert count_builder_executions("-hydra-ci-shared-dep.drv") == 1
    assert count_builder_executions("-hydra-ci-consumer-a.drv") == 1

    # --- Replay: identical shared-dep & consumer-a must not execute a second time ---
    coordinator.succeed("hydra-put-jobset replay path:${flakeReplay}")
    eval_replay = wait_eval_id("replay")
    cons_c = wait_finished(eval_replay, "consumer-c", 0)
    replay_cons_a = wait_finished(eval_replay, "consumer-a", 0)
    assert replay_cons_a["drvpath"] == cons_a["drvpath"]
    assert coordinator.succeed(f"cat {cons_c['buildoutputs']['out']['path']}").strip() == "consumer-c:shared-v1"
    assert count_builder_executions("-hydra-ci-shared-dep.drv") == 1
    assert count_builder_executions("-hydra-ci-consumer-a.drv") == 1
    assert count_builder_executions("-hydra-ci-consumer-c.drv") == 1

    # --- Builder disconnection, local progress without remote builder, and recovery ---
    builder.succeed("systemctl stop hydra-builder.service")
    wait_machines(1)

    coordinator.succeed("hydra-put-jobset offline path:${flakeOffline}")
    eval_offline = wait_eval_id("offline")
    off_local = wait_finished(eval_offline, "offline-local-progress", 0)
    assert coordinator.succeed(f"cat {off_local['buildoutputs']['out']['path']}").strip() == "offline-local"
    assert "coordinator" in psql(
        f"SELECT machine FROM buildsteps WHERE drvpath = '{off_local['drvpath']}' AND type = 0 AND status = 0 LIMIT 1"
    )

    # KVM job must still be queued (not failed/finished) while builder is down.
    queued_kvm = json.loads(
        coordinator.succeed(
            f'curl -fsSL -H "Accept: application/json" http://localhost:3000/eval/{eval_offline}/job/offline-kvm-queued'
        )
    )
    assert queued_kvm["finished"] == 0, f"expected offline-kvm-queued to wait, got {queued_kvm}"

    # Recover remote builder and verify held KVM job executes on builder.
    builder.succeed("systemctl start hydra-builder.service")
    wait_machines(2)
    off_kvm = wait_finished(eval_offline, "offline-kvm-queued", 0)
    assert coordinator.succeed(f"cat {off_kvm['buildoutputs']['out']['path']}").strip() == "offline-kvm"
    assert "builder" in psql(
        f"SELECT machine FROM buildsteps WHERE drvpath = '{off_kvm['drvpath']}' AND type = 0 AND status = 0 LIMIT 1"
    )

    # --- Phase 2.3: Real Forgejo repo, signed Gitea webhooks, Hydra API rev attribution & status ---
    coordinator.succeed(
        "su -l forgejo -c 'GITEA_WORK_DIR=/var/lib/forgejo forgejo admin user create --admin "
        "--username test --password totallysafe --email test@localhost --must-change-password=false'"
    )
    api_token = coordinator.succeed(
        "curl -fsS -X POST http://test:totallysafe@127.0.0.1:3001/api/v1/users/test/tokens "
        "-H 'Accept: application/json' -H 'Content-Type: application/json' "
        "-d '{\"name\":\"hydra-test\",\"scopes\":[\"all\"]}' | jq -r '.sha1'"
    ).strip()
    coordinator.succeed(
        "curl -fsS -X POST http://127.0.0.1:3001/api/v1/user/repos "
        "-H 'Accept: application/json' -H 'Content-Type: application/json' "
        f"-H 'Authorization: token {api_token}' "
        "-d '{\"name\":\"demo\",\"private\":false,\"auto_init\":false}'"
    )
    coordinator.succeed(
        "curl -fsS -X POST http://127.0.0.1:3001/api/v1/repos/test/demo/hooks "
        "-H 'Accept: application/json' -H 'Content-Type: application/json' "
        f"-H 'Authorization: token {api_token}' "
        "-d '{\"type\":\"gitea\",\"active\":true,\"events\":[\"push\"],"
        "\"config\":{\"url\":\"http://127.0.0.1:3000/api/push-gitea\","
        "\"content_type\":\"json\",\"secret\":\"fixture-webhook-hmac\"}}'"
    )

    # Polling disabled (checkinterval=0): only signed Gitea webhooks + explicit manual triggers can trigger evals.
    coordinator.succeed("printf 'admin\n' > /run/hydra-admin-pw")
    coordinator.succeed(
        "hydra-bridge sync-jobsets --hydra-url http://127.0.0.1:3000 "
        "--password-file /run/hydra-admin-pw --project ci "
        "--repo-url http://127.0.0.1:3001/test/demo "
        "--keep-nr 3 --check-interval 0 --branches main,develop"
    )
    # Unsupported manual ref must be rejected (branches-only contract).
    coordinator.fail(
        "hydra-bridge trigger --hydra-url http://127.0.0.1:3000 "
        "--password-file /run/hydra-admin-pw --project ci --branch feature/nope"
    )

    # Unsigned and wrongly-signed webhook deliveries must be rejected with 401.
    code_missing = coordinator.succeed(
        "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3000/api/push-gitea "
        "-H 'Content-Type: application/json' "
        "-d '{\"repository\":{\"clone_url\":\"http://127.0.0.1:3001/test/demo.git\"}}'"
    ).strip()
    assert code_missing == "401", f"missing signature returned HTTP {code_missing}"
    code_bad = coordinator.succeed(
        "curl -s -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:3000/api/push-gitea "
        "-H 'Content-Type: application/json' -H 'X-Gitea-Signature: deadbeef' "
        "-d '{\"repository\":{\"clone_url\":\"http://127.0.0.1:3001/test/demo.git\"}}'"
    ).strip()
    assert code_bad == "401", f"invalid signature returned HTTP {code_bad}"

    def eval_flake_rev(eval_obj):
        qs = urllib.parse.parse_qs(urllib.parse.urlparse(eval_obj["flake"]).query)
        return qs["rev"][0]

    # Push Commit 1 (sha1) to Forgejo; real signed webhook triggers eval 1.
    coordinator.succeed(
        "mkdir -p /tmp/demo-git && git -C /tmp/demo-git init -b develop && "
        "git -C /tmp/demo-git config user.name Test && "
        "git -C /tmp/demo-git config user.email test@localhost && "
        "cp ${demoFlakeNix} /tmp/demo-git/flake.nix && "
        "cp ${demoFlakeLock} /tmp/demo-git/flake.lock && "
        "git -C /tmp/demo-git add flake.nix flake.lock && "
        "git -C /tmp/demo-git commit -m 'commit 1' && "
        "git -C /tmp/demo-git remote add origin http://test:totallysafe@127.0.0.1:3001/test/demo.git && "
        "git -C /tmp/demo-git push -u origin develop"
    )
    sha1 = coordinator.succeed("git -C /tmp/demo-git rev-parse HEAD").strip()

    eval_d1_id = wait_eval_id("develop")
    eval_d1 = json.loads(
        coordinator.succeed(
            f'curl -fsS -H "Accept: application/json" http://localhost:3000/eval/{eval_d1_id}'
        )
    )
    assert eval_flake_rev(eval_d1) == sha1, f"eval_d1 flake={eval_d1['flake']!r}, expected {sha1}"
    d1_same = wait_finished(eval_d1_id, "always-same", 0)
    d1_rev = wait_finished(eval_d1_id, "changes-with-rev", 0)
    assert coordinator.succeed(f"cat {d1_rev['buildoutputs']['out']['path']}").strip() == sha1

    # Confirm Hydra's built-in GiteaStatus plugin does NOT post for flake jobsets.
    d1_statuses = json.loads(
        coordinator.succeed(
            f"curl -fsS -H 'Authorization: token {api_token}' "
            f"http://127.0.0.1:3001/api/v1/repos/test/demo/commits/{sha1}/statuses"
        )
    )
    assert d1_statuses == [], f"unexpected GiteaStatus posts for flake jobset: {d1_statuses}"
    notify_logs = coordinator.succeed("journalctl -u hydra-notify.service -o cat --no-pager")
    assert "GiteaStatus POSTing" not in notify_logs

    # Push Commit 2 (sha2): changes-with-rev rebuilds, always-same is reused via eval membership.
    coordinator.succeed(
        "echo note > /tmp/demo-git/README && git -C /tmp/demo-git add README && "
        "git -C /tmp/demo-git commit -m 'commit 2' && "
        "git -C /tmp/demo-git push origin develop"
    )
    sha2 = coordinator.succeed("git -C /tmp/demo-git rev-parse HEAD").strip()
    assert sha2 != sha1

    coordinator.wait_until_succeeds(
        'curl -fsS -H "Accept: application/json" http://localhost:3000/jobset/ci/develop/evals '
        '| jq -e ".evals | length >= 2"'
    )
    eval_d2_id = coordinator.succeed(
        'curl -fsS -H "Accept: application/json" http://localhost:3000/jobset/ci/develop/evals '
        '| jq -r ".evals[0].id"'
    ).strip()
    assert eval_d2_id != eval_d1_id
    eval_d2 = json.loads(
        coordinator.succeed(
            f'curl -fsS -H "Accept: application/json" http://localhost:3000/eval/{eval_d2_id}'
        )
    )
    assert eval_flake_rev(eval_d2) == sha2, f"eval_d2 flake={eval_d2['flake']!r}, expected {sha2}"
    d2_rev = wait_finished(eval_d2_id, "changes-with-rev", 0)
    assert d2_rev["id"] != d1_rev["id"]
    assert coordinator.succeed(f"cat {d2_rev['buildoutputs']['out']['path']}").strip() == sha2

    eval_d2_builds = {
        b["job"]: b
        for b in json.loads(
            coordinator.succeed(
                f'curl -fsS -H "Accept: application/json" http://localhost:3000/eval/{eval_d2_id}/builds'
            )
        )
    }
    assert set(eval_d2_builds.keys()) == {"always-same", "changes-with-rev"}
    assert eval_d2_builds["always-same"]["id"] == d1_same["id"]
    assert eval_d2_builds["always-same"]["drvpath"] == d1_same["drvpath"]
    assert eval_d2_builds["always-same"]["buildoutputs"]["out"]["path"] == d1_same["buildoutputs"]["out"]["path"]
    assert eval_d2_builds["always-same"]["finished"] == 1
    assert eval_d2_builds["always-same"]["buildstatus"] == 0
    assert count_builder_executions("-hydra-ci-git-same.drv") == 1
    assert count_builder_executions("-hydra-ci-git-rev.drv") == 2

    # Report aggregate status for sha2 to Forgejo via hydra-bridge, comparing
    # against a clean checkout eval (exact drvPath/outPath parity) and proving
    # missing jobs block green, duplicate/reordered deliveries stay idempotent,
    # and two quick pushes produce accurate per-SHA statuses.
    coordinator.succeed(f"printf '%s' '{api_token}' > /run/forgejo-token")

    clean_sha2 = json.loads(
        coordinator.succeed(
            "nix eval --json 'git+file:///tmp/demo-git#hydraJobs' --apply "
            "'jobs: builtins.mapAttrs (_: j: { drvPath = j.drvPath; outputs = { out = j.outPath; }; }) jobs'"
        )
    )
    coordinator.succeed(
        f"cat > /tmp/expected-sha2.json <<'EOF'\n{json.dumps(clean_sha2)}\nEOF"
    )

    # Missing expected job prevents green CI status.
    missing_expected = dict(clean_sha2)
    missing_expected["deploy-missing"] = {"drvPath": "/nix/store/00000000000000000000000000000000-missing.drv"}
    coordinator.succeed(
        f"cat > /tmp/expected-missing.json <<'EOF'\n{json.dumps(missing_expected)}\nEOF"
    )
    missing_res = json.loads(
        coordinator.succeed(
            f"hydra-bridge report --hydra-url http://127.0.0.1:3000 "
            f"--forgejo-url http://127.0.0.1:3001 --token-file /run/forgejo-token "
            f"--project ci --jobset develop --repo test/demo --rev {sha2} "
            f"--expected-jobs /tmp/expected-missing.json --dry-run"
        )
    )
    assert missing_res[0]["state"] == "failure" and missing_res[0]["missing"] == ["deploy-missing"]

    # Report sha2 with clean-checkout parity (exact match -> success).
    rep2 = json.loads(
        coordinator.succeed(
            f"hydra-bridge report --hydra-url http://127.0.0.1:3000 "
            f"--forgejo-url http://127.0.0.1:3001 --token-file /run/forgejo-token "
            f"--project ci --jobset develop --repo test/demo --rev {sha2} "
            f"--expected-jobs /tmp/expected-sha2.json"
        )
    )
    assert rep2[0]["state"] == "success", rep2

    # Reordered delivery (sha1 reported after sha2) + duplicate delivery (sha2 again).
    rep1 = json.loads(
        coordinator.succeed(
            f"hydra-bridge report --hydra-url http://127.0.0.1:3000 "
            f"--forgejo-url http://127.0.0.1:3001 --token-file /run/forgejo-token "
            f"--project ci --jobset develop --repo test/demo --rev {sha1}"
        )
    )
    rep2_dup = json.loads(
        coordinator.succeed(
            f"hydra-bridge report --hydra-url http://127.0.0.1:3000 "
            f"--forgejo-url http://127.0.0.1:3001 --token-file /run/forgejo-token "
            f"--project ci --jobset develop --repo test/demo --rev {sha2} "
            f"--expected-jobs /tmp/expected-sha2.json"
        )
    )
    assert rep1[0]["state"] == "success" and rep1[0]["rev"] == sha1
    assert rep2_dup == rep2

    # Two quick pushes back-to-back (sha3 then sha4): final tip sha4 must be
    # evaluated and reported cleanly without corrupting prior sha statuses.
    coordinator.succeed(
        "echo push3 > /tmp/demo-git/p3 && git -C /tmp/demo-git add p3 && "
        "git -C /tmp/demo-git commit -m 'quick push 3' && "
        "git -C /tmp/demo-git push origin develop && "
        "echo push4 > /tmp/demo-git/p4 && git -C /tmp/demo-git add p4 && "
        "git -C /tmp/demo-git commit -m 'quick push 4' && "
        "git -C /tmp/demo-git push origin develop"
    )
    sha4 = coordinator.succeed("git -C /tmp/demo-git rev-parse HEAD").strip()
    coordinator.wait_until_succeeds(
        f'curl -fsS -H "Accept: application/json" http://localhost:3000/jobset/ci/develop/evals '
        f'| jq -e --arg rev "rev={sha4}" ".evals | any(.flake | contains(\\$rev))"'
    )
    eval_d4_id = coordinator.succeed(
        f'curl -fsS -H "Accept: application/json" http://localhost:3000/jobset/ci/develop/evals '
        f'| jq -r --arg rev "rev={sha4}" ".evals[] | select(.flake | contains(\\$rev)) | .id" | head -n1'
    ).strip()
    wait_finished(eval_d4_id, "changes-with-rev", 0)
    rep4 = json.loads(
        coordinator.succeed(
            f"hydra-bridge report --hydra-url http://127.0.0.1:3000 "
            f"--forgejo-url http://127.0.0.1:3001 --token-file /run/forgejo-token "
            f"--project ci --jobset develop --repo test/demo --rev {sha4}"
        )
    )
    assert rep4[0]["state"] == "success" and rep4[0]["rev"] == sha4

    for want_sha in (sha1, sha2, sha4):
        combined = json.loads(
            coordinator.succeed(
                f"curl -fsS -H 'Authorization: token {api_token}' "
                f"http://127.0.0.1:3001/api/v1/repos/test/demo/commits/{want_sha}/status"
            )
        )
        assert combined["state"] == "success", combined
        assert combined["sha"] == want_sha, combined
        assert combined["statuses"][0]["context"] == "ci/hydra", combined

    # Manual branch trigger succeeds via hydra-bridge trigger.
    coordinator.succeed(
        "hydra-bridge trigger --hydra-url http://127.0.0.1:3000 "
        "--password-file /run/hydra-admin-pw --project ci --branch develop"
    )

    # Verify zero recursive offloading attempts to the coordinator's host buildMachines trap.
    daemon_logs = coordinator.succeed("journalctl -u nix-daemon.service -o cat --no-pager")
    assert "192.0.2.1" not in daemon_logs, f"unexpected recursive offload attempt:\n{daemon_logs}"
  '';
}
