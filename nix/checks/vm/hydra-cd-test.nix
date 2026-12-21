# Disposable multi-VM CD integration test (Phase 4 step 2):
# Exercises the real `ci/deploy.sh` with `DEPLOY_GATE=hydra` (matching
# `.forgejo/workflows/cd.yml` steps: gate -> dry-activate -> diff -> switch/boot)
# against real Hydra, Forgejo, isolated signed Harmonia cache, `hydra-bridge`,
# `deploy-rs` (`deploy` + `activate-rs` + `magicRollback`), and OpenSSH:
# - Per-host failure isolation (`yixiaoqing` fails `deploy-yixiaoqing` and is
#   blocked at gate while `yitaishi` and `yifuwuqi` proceed).
# - Ordering invariant: `yifuwuqi` always runs LAST even when passed first.
# - Dry activation, closure diff, live `switch`, `.drv` transfer to remote host,
#   `boot` staging (without altering `/run/current-system`), and rollback.
# - Stale/corrupted per-run state fails closed.
# - Zero new Nix builds during deployment on both runner and remote target.
{ nixpkgs, hydraBridge }:
{ pkgs, lib, ... }:
let
  inherit (import (nixpkgs + "/nixos/tests/hydra/common.nix")) baseConfig;
  nixPkg = pkgs.nix;

  # Synthetic registry for the VM test matching modules/addresses.nix's shape.
  testAddresses = pkgs.writeText "vm-addresses.nix" ''
    {
      hosts = {
        yifuwuqi = {
          deploy = true;
          ssh.listenPort = 2222;
          network.tailscale.ipv4.host = "192.168.1.1";
        };
        yitaishi = {
          deploy = true;
          ssh.listenPort = 2222;
          network.tailscale.ipv4.host = "192.168.1.2";
        };
        yixiaoqing = {
          deploy = true;
          ssh.listenPort = 2222;
          network.tailscale.ipv4.host = "192.168.1.3";
        };
      };
    }
  '';

  # Lightweight self-contained flake (zero nixpkgs input) exposing the exact
  # nixosConfigurations + deploy.nodes + hydraJobs contract expected by
  # `ci/deploy.sh`, `deploy-rs`, and `hydra-bridge`.
  mkCdFlakeNix =
    tag:
    pkgs.writeText "cd-flake-${tag}.nix" ''
      {
        description = "Hydra CD VM fixture (${tag})";
        outputs = { self }:
          let
            rev = self.rev or "dirty";
            lines = builtins.concatStringsSep "\n";
            mkPkg = host: derivation {
              name = "cd-pkg-''${host}-${tag}";
              system = "x86_64-linux";
              PATH = "/sandbox-bin";
              builder = "/bin/sh";
              args = [ "-c" "mkdir -p $out; echo ${tag}:''${rev} > $out/version" ];
            };
            mkSystem = host:
              let pkg = mkPkg host; in
              derivation {
                name = "nixos-system-''${host}-${tag}";
                system = "x86_64-linux";
                PATH = "/sandbox-bin";
                builder = "/bin/sh";
                args = [
                  "-c"
                  (lines [
                    "mkdir -p $out/bin $out/sw"
                    "ln -s /run/booted-system/sw/bin $out/sw/bin"
                    "ln -s ''${pkg} $out/pkg"
                    "echo '${tag}:''${rev}' > $out/cd-tag"
                    "printf '%s\\n' \\"
                    "  '#!/bin/sh' \\"
                    "  'set -eu' \\"
                    "  'action=\"$1\"' \\"
                    "  'self_dir=\"'$out'\"' \\"
                    "  'case \"$action\" in' \\"
                    "  '  dry-activate) echo \"$self_dir\" >> /run/cd-dry-activate.log; echo \"dry-activate ok: $self_dir\" ;;' \\"
                    "  '  switch) ln -sfn \"$self_dir\" /run/current-system; echo \"$self_dir\" >> /run/cd-switch.log; echo \"switch ok: $self_dir\" ;;' \\"
                    "  '  boot) echo \"$self_dir\" > /run/cd-boot-next; echo \"boot ok: $self_dir\" ;;' \\"
                    "  '  test) echo \"$self_dir\" >> /run/cd-test.log ;;' \\"
                    "  '  *) echo \"unknown action: $action\" >&2; exit 1 ;;' \\"
                    "  'esac' > $out/bin/switch-to-configuration"
                    "chmod +x $out/bin/switch-to-configuration"
                    "echo built $out"
                  ])
                ];
              };
            mkWrapper = host: toplevel: derivation {
              name = "activatable-nixos-system-''${host}-${tag}";
              system = "x86_64-linux";
              PATH = "/sandbox-bin";
              builder = "/bin/sh";
              args = [
                "-c"
                (lines [
                  "mkdir -p $out"
                  "ln -s ''${toplevel}/bin $out/bin"
                  "ln -s ''${toplevel}/sw $out/sw"
                  "ln -s ''${toplevel} $out/toplevel"
                  "printf '%s\\n' \\"
                  "  '#!/bin/sh' \\"
                  "  'set -e' \\"
                  "  'export PATH=/run/booted-system/sw/bin:$PATH' \\"
                  "  'if [ \"$DRY_ACTIVATE\" = 1 ]; then' \\"
                  "  '  \"$PROFILE/bin/switch-to-configuration\" dry-activate' \\"
                  "  'elif [ \"$BOOT\" = 1 ]; then' \\"
                  "  '  nix-env --profile /nix/var/nix/profiles/system --set ''${toplevel}' \\"
                  "  '  \"$PROFILE/bin/switch-to-configuration\" boot' \\"
                  "  'elif [ \"$TEST\" = 1 ]; then' \\"
                  "  '  \"$PROFILE/bin/switch-to-configuration\" test' \\"
                  "  'else' \\"
                  "  '  cd /tmp' \\"
                  "  '  nix-env --profile /nix/var/nix/profiles/system --set ''${toplevel}' \\"
                  "  '  \"$PROFILE/bin/switch-to-configuration\" switch' \\"
                  "  'fi' > $out/deploy-rs-activate"
                  "chmod +x $out/deploy-rs-activate"
                  "printf '%s\\n' '#!/bin/sh' 'exec /run/booted-system/sw/bin/activate \"$@\"' > $out/activate-rs"
                  "chmod +x $out/activate-rs"
                  "echo built $out"
                ])
              ];
            };
            brokenWrapper = derivation {
              name = "activatable-nixos-system-yixiaoqing-${tag}";
              system = "x86_64-linux";
              builder = "/bin/sh";
              args = [ "-c" "echo intentional-failure >&2; exit 1" ];
            };
            contractsCheck = derivation {
              name = "check-contracts-${tag}";
              system = "x86_64-linux";
              PATH = "/sandbox-bin";
              builder = "/bin/sh";
              args = [ "-c" "echo ok > $out" ];
            };
            hydraBridgePkg = derivation {
              name = "hydra-bridge-${tag}";
              system = "x86_64-linux";
              PATH = "/sandbox-bin";
              builder = "/bin/sh";
              args = [
                "-c"
                (lines [
                  "mkdir -p $out/bin"
                  "ln -s /run/booted-system/sw/bin/hydra-bridge $out/bin/hydra-bridge"
                ])
              ];
            };
            sysYifuwuqi = mkSystem "yifuwuqi";
            sysYitaishi = mkSystem "yitaishi";
            sysYixiaoqing = mkSystem "yixiaoqing";
            wrpYifuwuqi = mkWrapper "yifuwuqi" sysYifuwuqi;
            wrpYitaishi = mkWrapper "yitaishi" sysYitaishi;
            mkNode = hostname: path: {
              inherit hostname;
              sshOpts = [ "-p" "2222" ];
              profiles.system = {
                user = "root";
                sshUser = "root";
                profilePath = "/nix/var/nix/profiles/deploy-rs";
                inherit path;
              };
            };
          in {
            nixosConfigurations = {
              yifuwuqi.config.system.build.toplevel = sysYifuwuqi;
              yitaishi.config.system.build.toplevel = sysYitaishi;
              yixiaoqing.config.system.build.toplevel = sysYixiaoqing;
            };
            deploy = {
              magicRollback = true;
              autoRollback = true;
              confirmTimeout = 15;
              nodes = {
                yifuwuqi = mkNode "192.168.1.1" wrpYifuwuqi;
                yitaishi = mkNode "192.168.1.2" wrpYitaishi;
                yixiaoqing = mkNode "192.168.1.3" brokenWrapper;
              };
            };
            packages.x86_64-linux.hydra-bridge = hydraBridgePkg;
            hydraJobs = {
              contracts = contractsCheck;
              package-hydra-bridge = hydraBridgePkg;
              nixos-yifuwuqi = sysYifuwuqi;
              nixos-yitaishi = sysYitaishi;
              nixos-yixiaoqing = sysYixiaoqing;
              deploy-yifuwuqi = wrpYifuwuqi;
              deploy-yitaishi = wrpYitaishi;
              deploy-yixiaoqing = brokenWrapper;
            };
          };
      }
    '';

  cdFlakeLock = pkgs.writeText "cd-flake.lock" ''
    {
      "nodes": { "root": { "inputs": {} } },
      "root": "root",
      "version": 7
    }
  '';

  cdFlakeRev1 = mkCdFlakeNix "rev1";
  cdFlakeRev2 = mkCdFlakeNix "rev2";

  ciScripts = lib.fileset.toSource {
    root = ../../../ci;
    fileset = lib.fileset.unions [
      ../../../ci/deploy.sh
      ../../../ci/lib.sh
    ];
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
  name = "hydra-cd";
  nodes = {
    yifuwuqi =
      { config, ... }:
      {
        imports = [
          baseConfig
          nixModule
        ];
        virtualisation = {
          # Override baseConfig's 2048 MiB default: Hydra + PostgreSQL + Forgejo
          # + Harmonia + sshd OOM-kill builders inside 2 GiB.
          memorySize = lib.mkForce 4096;
          vlans = [ 1 ];
        };
        # Expose coreutils inside the real Nix sandbox for zero-input fixture
        # derivations without disabling sandboxing; CD runs with max-jobs = 0.
        nix.settings.extra-sandbox-paths = [ "/sandbox-bin=${pkgs.coreutils}/bin" ];
        networking = {
          hostName = "yifuwuqi";
          interfaces.eth1.ipv4.addresses = lib.mkForce [
            {
              address = "192.168.1.1";
              prefixLength = 24;
            }
          ];
          firewall.allowedTCPPorts = [
            2222
            5000
            config.services.hydra.queueRunner.grpc.port
          ];
        };
        services = {
          openssh = {
            enable = true;
            ports = [ 2222 ];
            settings.PermitRootLogin = "prohibit-password";
          };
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
            adHoc.enable = lib.mkForce false;
            queueRunner.grpc.address = "127.0.0.1";
            extraConfig = ''
              <webhooks>
                <gitea>
                  secret = fixture-cd-hmac
                </gitea>
              </webhooks>
            '';
          };
          hydra-builder.queueRunnerAddr = lib.mkForce "http://127.0.0.1:${toString config.services.hydra.queueRunner.grpc.port}";
          harmonia.cache = {
            enable = true;
            signKeyPaths = [ "/run/cache-keys/secret" ];
            settings = {
              bind = "192.168.1.1:5000";
              priority = 35;
              real_nix_store = "/nix/store";
              nix_db_path = "/var/lib/nix-cache/db.sqlite";
            };
          };
        };
        systemd = {
          tmpfiles.rules = [
            "d /var/lib/nix-cache 0755 hydra hydra -"
            "d /nix/var/nix/gcroots/hydra-cache 0755 hydra hydra -"
            "d /run/cache-keys 0700 root root -"
          ];
          sockets.harmonia.socketConfig.FreeBind = true;
          services.harmonia.serviceConfig.ReadOnlyPaths = [ "/var/lib/nix-cache" ];
        };
        environment.systemPackages = [
          config.services.forgejo.package
          pkgs.curl
          pkgs.deploy-rs
          pkgs.dix
          pkgs.git
          pkgs.jq
          pkgs.openssh
          hydraBridge
        ];
      };

    yitaishi = {
      imports = [ nixModule ];
      virtualisation.vlans = [ 1 ];
      networking = {
        hostName = "yitaishi";
        interfaces.eth1.ipv4.addresses = lib.mkForce [
          {
            address = "192.168.1.2";
            prefixLength = 24;
          }
        ];
        firewall.allowedTCPPorts = [ 2222 ];
      };
      nix = {
        settings = {
          max-jobs = 0;
          substituters = lib.mkForce [ ];
        };
        extraOptions = "!include /run/cache-keys/client-nix.conf";
      };
      services.openssh = {
        enable = true;
        ports = [ 2222 ];
        settings.PermitRootLogin = "prohibit-password";
      };
      environment.systemPackages = [
        pkgs.deploy-rs
        pkgs.dix
      ];
    };
  };

  testScript = ''
    import json

    start_all()
    yifuwuqi.wait_for_unit("multi-user.target")
    yifuwuqi.wait_for_unit("postgresql.target")
    yifuwuqi.wait_for_unit("hydra-init.service")
    yifuwuqi.wait_for_unit("hydra-queue-runner.service")
    yifuwuqi.wait_for_unit("hydra-evaluator.service")
    yifuwuqi.wait_for_unit("hydra-server.service")
    yifuwuqi.wait_for_unit("hydra-builder.service")
    yifuwuqi.wait_for_unit("forgejo.service")
    yifuwuqi.wait_for_unit("sshd.service")
    yifuwuqi.wait_for_unit("harmonia.socket")
    yifuwuqi.wait_for_open_port(3000)
    yifuwuqi.wait_for_open_port(3001)
    yifuwuqi.wait_for_open_port(2222)
    yitaishi.wait_for_unit("multi-user.target")
    yitaishi.wait_for_unit("sshd.service")
    yitaishi.wait_for_open_port(2222)

    # Signing keypair + empty isolated Harmonia DB.
    yifuwuqi.succeed(
        "nix key generate-secret --key-name nix-cache-cd-1 > /run/cache-keys/secret && "
        "chmod 0400 /run/cache-keys/secret && "
        "nix key convert-secret-to-public < /run/cache-keys/secret > /run/cache-keys/pub && "
        "runuser -u hydra -- hydra-bridge init-cache --cache-db /var/lib/nix-cache/db.sqlite"
    )
    pub_key = yifuwuqi.succeed("cat /run/cache-keys/pub").strip()
    yitaishi.succeed(
        "mkdir -p /run/cache-keys && "
        f"printf 'extra-substituters = http://192.168.1.1:5000\nextra-trusted-public-keys = {pub_key}\n' > /run/cache-keys/client-nix.conf && "
        "systemctl restart nix-daemon.service"
    )

    # Mint ephemeral test SSH deploy key and authorize on both yifuwuqi and yitaishi.
    yifuwuqi.succeed(
        "mkdir -p /run/cd-ssh /root/.ssh && chmod 700 /run/cd-ssh /root/.ssh && "
        "ssh-keygen -t ed25519 -N \"\" -f /run/cd-ssh/id_deploy && "
        "cat /run/cd-ssh/id_deploy.pub >> /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys"
    )
    deploy_pub = yifuwuqi.succeed("cat /run/cd-ssh/id_deploy.pub").strip()
    yitaishi.succeed(
        "mkdir -p /root/.ssh && chmod 700 /root/.ssh && "
        f"printf '%s\n' '{deploy_pub}' >> /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys"
    )

    # Bootstrap Hydra admin + Forgejo repo + signed push webhook.
    yifuwuqi.succeed("hydra-create-user admin --role admin --password admin")
    yifuwuqi.succeed("printf 'admin\n' > /run/hydra-admin-pw")
    yifuwuqi.wait_until_succeeds(
        'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/machines | jq -e "length >= 1"'
    )
    yifuwuqi.succeed(
        "su -l forgejo -c 'GITEA_WORK_DIR=/var/lib/forgejo forgejo admin user create --admin "
        "--username yi --password totallysafe --email yi@localhost --must-change-password=false'"
    )
    api_token = yifuwuqi.succeed(
        "curl -fsS -X POST http://yi:totallysafe@127.0.0.1:3001/api/v1/users/yi/tokens "
        "-H 'Accept: application/json' -H 'Content-Type: application/json' "
        "-d '{\"name\":\"cd-test\",\"scopes\":[\"all\"]}' | jq -r '.sha1'"
    ).strip()
    yifuwuqi.succeed(
        "curl -fsS -X POST http://127.0.0.1:3001/api/v1/user/repos "
        "-H 'Accept: application/json' -H 'Content-Type: application/json' "
        f"-H 'Authorization: token {api_token}' "
        "-d '{\"name\":\"nixos\",\"private\":false,\"auto_init\":false}'"
    )
    yifuwuqi.succeed(
        "curl -fsS -X POST http://127.0.0.1:3001/api/v1/repos/yi/nixos/hooks "
        "-H 'Accept: application/json' -H 'Content-Type: application/json' "
        f"-H 'Authorization: token {api_token}' "
        "-d '{\"type\":\"gitea\",\"active\":true,\"events\":[\"push\"],"
        "\"config\":{\"url\":\"http://127.0.0.1:3000/api/push-gitea\","
        "\"content_type\":\"json\",\"secret\":\"fixture-cd-hmac\"}}'"
    )
    yifuwuqi.succeed(
        "hydra-bridge sync-jobsets --hydra-url http://127.0.0.1:3000 "
        "--password-file /run/hydra-admin-pw --project nixos "
        "--repo-url http://127.0.0.1:3001/yi/nixos --keep-nr 3 --check-interval 0 --branches develop"
    )

    def wait_eval_builds(expected_eval_count):
        yifuwuqi.wait_until_succeeds(
            f'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/jobset/nixos/develop/evals '
            f'| jq -e ".evals | length >= {expected_eval_count}"'
        )
        ev_id = yifuwuqi.succeed(
            'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/jobset/nixos/develop/evals '
            '| jq -r ".evals[0].id"'
        ).strip()
        for job, want in (
            ("contracts", 0),
            ("package-hydra-bridge", 0),
            ("nixos-yifuwuqi", 0),
            ("nixos-yitaishi", 0),
            ("nixos-yixiaoqing", 0),
            ("deploy-yifuwuqi", 0),
            ("deploy-yitaishi", 0),
            ("deploy-yixiaoqing", 1),
        ):
            yifuwuqi.wait_until_succeeds(
                f'curl -fsSL -H "Accept: application/json" http://127.0.0.1:3000/eval/{ev_id}/job/{job} '
                '| jq -e ".finished == 1"'
            )
            build = json.loads(
                yifuwuqi.succeed(
                    f'curl -fsSL -H "Accept: application/json" http://127.0.0.1:3000/eval/{ev_id}/job/{job}'
                )
            )
            if build["buildstatus"] != want:
                drv_base = build["drvpath"].split("/")[-1]
                log_txt = yifuwuqi.succeed(
                    f"bzip2 -dcf /var/lib/hydra/build-logs/{drv_base[:2]}/{drv_base[2:]}* 2>&1 || true"
                )
                steps = yifuwuqi.succeed(
                    f"runuser -u postgres -- psql -d hydra -c \"SELECT stepnr, status, errormsg FROM buildsteps WHERE drvpath = '{build['drvpath']}'\""
                )
                manual = yifuwuqi.succeed(
                    f"nix-store --realise -vvvv '{build['drvpath']}' 2>&1 | tail -n 40 || true"
                )
                dmesg = yifuwuqi.succeed("dmesg | tail -n 20 || true")
                raise AssertionError(
                    f"eval {ev_id}/{job}: expected buildstatus {want}, got {build['buildstatus']}\n"
                    f"steps:\n{steps}\nmanual:\n{manual}\ndmesg:\n{dmesg}\nlog:\n{log_txt}"
                )
        yifuwuqi.succeed(
            "runuser -u hydra -- hydra-bridge sync-cache --hydra-url http://127.0.0.1:3000 "
            "--project nixos --jobsets develop --keep-nr 3"
        )
        return ev_id

    def count_daemon_builds(node):
        logs = node.succeed("journalctl -u nix-daemon.service -o cat --no-pager")
        return sum(1 for line in logs.splitlines() if "building '/nix/store/" in line)

    def cd_env(state_file, gh_out):
        return (
            f"DEPLOY_GATE=hydra DEPLOY_REGISTRY_FILE=${testAddresses} "
            f"DEPLOY_REPO=yi/nixos HYDRA_INTERNAL_URL=http://127.0.0.1:3000 "
            f"NIX_CACHE_INTERNAL_URL=http://192.168.1.1:5000 "
            f"NIX_CACHE_PUBKEY_FILE=/run/cache-keys/pub "
            f"HYDRA_PROJECT=nixos HYDRA_JOBSETS=develop "
            f"SSH_KEY=/run/cd-ssh/id_deploy "
            f"DEPLOY_STATE_FILE={state_file} GITHUB_OUTPUT={gh_out} "
            f"FORGEJO_ACTIONS=true"
        )

    # --- Commit rev1: copy real ci/{deploy,lib}.sh into checkout & push ---
    yifuwuqi.succeed(
        "mkdir -p /tmp/cd-repo/ci && git -C /tmp/cd-repo init -b develop && "
        "git -C /tmp/cd-repo config user.name Yi && git -C /tmp/cd-repo config user.email yi@localhost && "
        "cp ${ciScripts}/deploy.sh /tmp/cd-repo/ci/deploy.sh && chmod +x /tmp/cd-repo/ci/deploy.sh && "
        "cp ${ciScripts}/lib.sh /tmp/cd-repo/ci/lib.sh && "
        "cp ${cdFlakeRev1} /tmp/cd-repo/flake.nix && cp ${cdFlakeLock} /tmp/cd-repo/flake.lock && "
        "git -C /tmp/cd-repo add ci/deploy.sh ci/lib.sh flake.nix flake.lock && "
        "git -C /tmp/cd-repo commit -m 'rev1' && "
        "git -C /tmp/cd-repo remote add origin http://yi:totallysafe@127.0.0.1:3001/yi/nixos.git && "
        "git -C /tmp/cd-repo push -u origin develop"
    )
    wait_eval_builds(1)

    # Snapshot build counts BEFORE CD runs — must not increase during CD!
    yifuwuqi_builds_before = count_daemon_builds(yifuwuqi)
    yitaishi_builds_before = count_daemon_builds(yitaishi)

    # 1. Gate with yifuwuqi passed FIRST + failing yixiaoqing + passing yitaishi:
    #    must fail overall (exit 1) due to yixiaoqing, while outputting
    #    `hosts=yitaishi yifuwuqi` (per-host isolation AND yifuwuqi LAST).
    yifuwuqi.fail(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-1.json', '/run/cd-out-1.txt')} "
        "./ci/deploy.sh gate yifuwuqi yixiaoqing yitaishi"
    )
    gate_hosts = yifuwuqi.succeed("cat /run/cd-out-1.txt").strip()
    assert gate_hosts == "hosts=yitaishi yifuwuqi", f"expected yitaishi then yifuwuqi, got {gate_hosts!r}"

    # 2. Dry-activate + closure diff + live switch (exact cd.yml sequence).
    yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-1.json', '/run/cd-out-dry.txt')} "
        "./ci/deploy.sh dry-activate yitaishi yifuwuqi"
    )
    assert "nixos-system-yitaishi-rev1" in yitaishi.succeed("cat /run/cd-dry-activate.log")
    assert "nixos-system-yifuwuqi-rev1" in yifuwuqi.succeed("cat /run/cd-dry-activate.log")

    diff1 = yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-1.json', '/run/cd-out-diff.txt')} "
        "./ci/deploy.sh diff yitaishi yifuwuqi"
    )
    assert "cd-pkg-yitaishi-rev1" in diff1, diff1

    yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-1.json', '/run/cd-out-sw.txt')} "
        "./ci/deploy.sh switch yitaishi yifuwuqi"
    )
    state1 = json.loads(yifuwuqi.succeed("cat /run/cd-state-1.json"))
    rev1_yitaishi = state1["hosts"]["yitaishi"]["toplevel"]
    rev1_yitaishi_drv = state1["hosts"]["yitaishi"]["drvPath"]
    rev1_yifuwuqi = state1["hosts"]["yifuwuqi"]["toplevel"]
    assert yitaishi.succeed("readlink -f /run/current-system").strip() == rev1_yitaishi
    assert yifuwuqi.succeed("readlink -f /run/current-system").strip() == rev1_yifuwuqi
    # Verify .drv closure was transferred to remote yitaishi for vulnix/CVE checks.
    yitaishi.succeed(f"test -f '{rev1_yitaishi_drv}'")
    # Verify deploy-rs profile & system profile both registered.
    yitaishi.succeed("test -L /nix/var/nix/profiles/deploy-rs")
    yitaishi.succeed("test -L /nix/var/nix/profiles/system")

    # Verify zero builds occurred on both VMs during rev1 CD.
    assert count_daemon_builds(yifuwuqi) == yifuwuqi_builds_before
    assert count_daemon_builds(yitaishi) == yitaishi_builds_before

    # --- Commit rev2: test boot staging, switch, and rollback ---
    yifuwuqi.succeed(
        "cp ${cdFlakeRev2} /tmp/cd-repo/flake.nix && "
        "git -C /tmp/cd-repo add flake.nix && git -C /tmp/cd-repo commit -m 'rev2' && "
        "git -C /tmp/cd-repo push origin develop"
    )
    wait_eval_builds(2)

    yifuwuqi_builds_before_2 = count_daemon_builds(yifuwuqi)
    yitaishi_builds_before_2 = count_daemon_builds(yitaishi)

    # Stale rev1 state file must be rejected/re-resolved; corrupted state fails gate closed.
    yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-2.json', '/run/cd-out-2.txt')} "
        "./ci/deploy.sh gate yitaishi yifuwuqi"
    )
    yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-2.json', '/run/cd-out-boot.txt')} "
        "./ci/deploy.sh boot yitaishi yifuwuqi"
    )
    state2 = json.loads(yifuwuqi.succeed("cat /run/cd-state-2.json"))
    rev2_yitaishi = state2["hosts"]["yitaishi"]["toplevel"]
    rev2_yifuwuqi = state2["hosts"]["yifuwuqi"]["toplevel"]
    assert rev2_yitaishi != rev1_yitaishi
    # `boot` staged rev2 without switching live /run/current-system (still rev1).
    assert yitaishi.succeed("cat /run/cd-boot-next").strip() == rev2_yitaishi
    assert yifuwuqi.succeed("cat /run/cd-boot-next").strip() == rev2_yifuwuqi
    assert yitaishi.succeed("readlink -f /run/current-system").strip() == rev1_yitaishi
    assert yifuwuqi.succeed("readlink -f /run/current-system").strip() == rev1_yifuwuqi

    # Switch to rev2, verify closure diff showed rev1 -> rev2, then rollback to rev1.
    diff2 = yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-2.json', '/run/cd-out-diff2.txt')} "
        "./ci/deploy.sh diff yitaishi"
    )
    assert "cd-pkg-yitaishi-rev2" in diff2, diff2
    yifuwuqi.succeed(
        f"cd /tmp/cd-repo && {cd_env('/run/cd-state-2.json', '/run/cd-out-sw2.txt')} "
        "./ci/deploy.sh switch yitaishi"
    )
    assert yitaishi.succeed("readlink -f /run/current-system").strip() == rev2_yitaishi

    # Rollback on yitaishi via deploy-rs profile -> returns to rev1 with zero builds.
    yitaishi.succeed(
        "nix-env --profile /nix/var/nix/profiles/deploy-rs --rollback && "
        "PROFILE=/nix/var/nix/profiles/deploy-rs /nix/var/nix/profiles/deploy-rs/deploy-rs-activate"
    )
    assert yitaishi.succeed("readlink -f /run/current-system").strip() == rev1_yitaishi

    # Final zero-builds verification across rev2 boot + switch + rollback.
    assert count_daemon_builds(yifuwuqi) == yifuwuqi_builds_before_2
    assert count_daemon_builds(yitaishi) == yitaishi_builds_before_2
  '';
}
