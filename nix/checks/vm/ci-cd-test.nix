# Disposable multi-VM CD integration test:
# Exercises the real `ci/deploy.sh` (matching `.forgejo/workflows/cd.yml` steps:
# gate -> dry-activate -> diff -> switch/boot) against `ci-bridge`, standalone
# isolated signed Harmonia cache + ledger.json, `deploy-rs` (`deploy` +
# `activate-rs` + `magicRollback`), and OpenSSH:
# - Per-host failure isolation (`yixiaoqing` fails `deploy-yixiaoqing` and is
#   blocked at gate while `yitaishi` and `yifuwuqi` proceed).
# - Ordering invariant: `yifuwuqi` always runs LAST even when passed first.
# - Dry activation, closure diff, live `switch`, `.drv` transfer to remote host,
#   `boot` staging (without altering `/run/current-system`), and rollback.
# - Stale or corrupt per-run state fails closed without ledger, else re-resolves.
# - Zero new Nix builds during deployment on both runner and remote target.
{ ciBridge }:
{ pkgs, lib, ... }:
let
  inherit (import ./ci-common.nix { inherit pkgs lib; })
    flakeLock
    nixModule
    lanModule
    cacheCoordinator
    ;

  # Synthetic registry for the VM test matching the address registry's shape.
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
  # `ci/deploy.sh`, `deploy-rs`, and `ci-bridge`.
  mkCdFlakeNix =
    tag:
    pkgs.writeText "cd-flake-${tag}.nix" ''
      {
        description = "CI CD VM fixture (${tag})";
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
            ciBridgePkg = derivation {
              name = "ci-bridge-${tag}";
              system = "x86_64-linux";
              PATH = "/sandbox-bin";
              builder = "/bin/sh";
              args = [
                "-c"
                (lines [
                  "mkdir -p $out/bin"
                  "ln -s /run/booted-system/sw/bin/ci-bridge $out/bin/ci-bridge"
                  # Without a trailing builtin (matching mkSystem/mkWrapper),
                  # nix-2.35.6+1 intermittently kills this sandboxed builder with SIGKILL.
                  "echo built $out"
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
            packages.x86_64-linux.ci-bridge = ciBridgePkg;
            hydraJobs = {
              contracts = contractsCheck;
              package-ci-bridge = ciBridgePkg;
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

  cdFlakeRev1 = mkCdFlakeNix "rev1";
  cdFlakeRev2 = mkCdFlakeNix "rev2";

  ciScripts = lib.fileset.toSource {
    root = ../../../ci;
    fileset = lib.fileset.unions [
      ../../../ci/deploy.sh
      ../../../ci/lib.sh
    ];
  };
in
{
  name = "ci-cd";
  nodes = {
    yifuwuqi = {
      imports = [
        nixModule
        (lanModule "192.168.1.1")
        cacheCoordinator
      ];
      virtualisation.memorySize = 2048;
      # Expose coreutils inside the real Nix sandbox for zero-input fixture
      # derivations without disabling sandboxing; CD runs with max-jobs = 0.
      nix.settings.extra-sandbox-paths = [ "/sandbox-bin=${pkgs.coreutils}/bin" ];
      networking = {
        hostName = "yifuwuqi";
        firewall.allowedTCPPorts = [ 2222 ];
      };
      services.openssh = {
        enable = true;
        ports = [ 2222 ];
        settings.PermitRootLogin = "prohibit-password";
      };
      environment.systemPackages = [
        pkgs.curl
        pkgs.deploy-rs
        pkgs.dix
        pkgs.git
        pkgs.jq
        pkgs.nix-eval-jobs
        pkgs.openssh
        ciBridge
      ];
    };

    yitaishi = {
      imports = [
        nixModule
        (lanModule "192.168.1.2")
      ];
      networking = {
        hostName = "yitaishi";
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
    yifuwuqi.wait_for_unit("sshd.service")
    yifuwuqi.wait_for_unit("harmonia.socket")
    yifuwuqi.wait_for_open_port(2222)
    yitaishi.wait_for_unit("multi-user.target")
    yitaishi.wait_for_unit("sshd.service")
    yitaishi.wait_for_open_port(2222)

    # Signing keypair + empty isolated Harmonia DB.
    yifuwuqi.succeed(
        "nix key generate-secret --key-name nix-cache-cd-1 > /run/cache-keys/secret && "
        "chmod 0400 /run/cache-keys/secret && "
        "nix key convert-secret-to-public < /run/cache-keys/secret > /run/cache-keys/pub && "
        "runuser -u nix-builder -- ci-bridge init-cache --cache-db /var/lib/nix-cache/db.sqlite"
    )
    pub_key = yifuwuqi.succeed("cat /run/cache-keys/pub").strip()
    yitaishi.succeed(
        "mkdir -p /run/cache-keys && "
        f"printf 'extra-substituters = http://192.168.1.1:5000\\nextra-trusted-public-keys = {pub_key}\\n' > /run/cache-keys/client-nix.conf && "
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
        f"printf '%s\\n' '{deploy_pub}' >> /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys"
    )

    def run_ci_and_publish(run_key):
        rev = yifuwuqi.succeed("git -C /tmp/cd-repo rev-parse HEAD").strip()
        ev = json.loads(
            yifuwuqi.succeed(
                f"runuser -u nix-builder -- ci-bridge eval "
                f"--flake 'git+file:///tmp/cd-repo#hydraJobs' --workers 2 --max-memory-size 1024 "
                f"--repo yi/nixos --rev {rev} --branch develop --event push --run-key {run_key}"
            )
        )
        matrix_jobs = {item["job"]: item for item in ev["matrix"]}
        for host in ("yifuwuqi", "yitaishi", "yixiaoqing"):
            assert f"deploy-{host}" not in matrix_jobs, matrix_jobs
            assert matrix_jobs[f"nixos-{host}"]["after"]["job"] == f"deploy-{host}", matrix_jobs[f"nixos-{host}"]
        for item in ev["matrix"]:
            steps = [item, item["after"]] if "after" in item else [item]
            for step in steps:
                cmd = (
                    f"runuser -u nix-builder -- ci-bridge build "
                    f"--run-key {run_key} --job '{step['job']}' --drv '{step['drvPath']}' --local-slots 2"
                )
                if step["job"] == "deploy-yixiaoqing":
                    yifuwuqi.fail(cmd)
                    break
                else:
                    yifuwuqi.succeed(cmd)
        pub = json.loads(
            yifuwuqi.succeed(
                f"runuser -u nix-builder -- ci-bridge publish "
                f"--run-key {run_key} --allowed-branches main,develop --keep-per-branch 3"
            )
        )
        assert pub["allChecksGreen"] is True, pub
        assert pub["failedJobs"] == 1, pub

    def count_daemon_builds(node):
        logs = node.succeed("journalctl -u nix-daemon.service -o cat --no-pager")
        return sum(1 for line in logs.splitlines() if "building '/nix/store/" in line)

    def cd_env(state_file, gh_out):
        return (
            f"DEPLOY_REGISTRY_FILE=${testAddresses} "
            f"DEPLOY_REPO=yi/nixos "
            f"NIX_CACHE_INTERNAL_URL=http://192.168.1.1:5000 "
            f"NIX_CACHE_LEDGER=/var/lib/nix-cache/ledger.json "
            f"NIX_CACHE_PUBKEY_FILE=/run/cache-keys/pub "
            f"SSH_KEY=/run/cd-ssh/id_deploy "
            f"DEPLOY_STATE_FILE={state_file} GITHUB_OUTPUT={gh_out}"
        )

    # --- Commit rev1: copy real ci/{deploy,lib}.sh into checkout & run CI ---
    yifuwuqi.succeed(
        "mkdir -p /tmp/cd-repo/ci && git -C /tmp/cd-repo init -b develop && "
        "git -C /tmp/cd-repo config user.name Yi && git -C /tmp/cd-repo config user.email yi@localhost && "
        "cp ${ciScripts}/deploy.sh /tmp/cd-repo/ci/deploy.sh && chmod +x /tmp/cd-repo/ci/deploy.sh && "
        "cp ${ciScripts}/lib.sh /tmp/cd-repo/ci/lib.sh && "
        "cp ${cdFlakeRev1} /tmp/cd-repo/flake.nix && cp ${flakeLock} /tmp/cd-repo/flake.lock && "
        "git -C /tmp/cd-repo add ci/deploy.sh ci/lib.sh flake.nix flake.lock && "
        "git -C /tmp/cd-repo commit -m 'rev1' && "
        "chown -R nix-builder:nix-builder /tmp/cd-repo && "
        "git config --global --add safe.directory /tmp/cd-repo"
    )
    run_ci_and_publish("run-1")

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
        "chown -R nix-builder:nix-builder /tmp/cd-repo"
    )
    run_ci_and_publish("run-2")

    yifuwuqi_builds_before_2 = count_daemon_builds(yifuwuqi)
    yitaishi_builds_before_2 = count_daemon_builds(yitaishi)

    # A stale (rev1) or corrupt state file is not trusted: without a valid ledger
    # the gate fails closed, with the real ledger it re-resolves.
    yifuwuqi.succeed("cp /run/cd-state-1.json /run/cd-state-2.json && echo '{' > /run/cd-state-3.json")
    for state in ("/run/cd-state-2.json", "/run/cd-state-3.json"):
        env = f"cd /tmp/cd-repo && {cd_env(state, '/run/cd-out-2.txt')}"
        gate = "./ci/deploy.sh gate yitaishi yifuwuqi"
        yifuwuqi.fail(f"{env} NIX_CACHE_LEDGER=/run/missing-ledger.json {gate}")
        yifuwuqi.succeed(f"{env} {gate}")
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
