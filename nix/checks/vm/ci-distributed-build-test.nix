# Disposable VM test for Forgejo Actions matrix CI + ssh-ng distributed builds:
# - Native `ssh-ng://nix-builder@builder` with `Match User nix-builder Host builder`
#   preceding `Host *` (`ConnectTimeout 3`, `ServerAliveInterval 15`, `RequestTTY no`,
#   `BatchMode yes`) without leaking into interactive SSH (`ConnectTimeout 10`).
# - `ci-bridge eval` with `nix-eval-jobs`, upstream pre-substitution (`sub-job`
#   never executes on any builder), local DB filtering, and per-run GC root pinning.
# - `ci-bridge build` remote offload (`remote-job`, `kvm-job` on `builder`),
#   local-feature fallback (`local-job` on `runner`), shared dependency dedup,
#   failure isolation + `nix log` printing for shared-dep failure, and fast
#   offline fallback to bounded 2-slot local build when `builder` sshd stops.
# - Replay: identical `consumer-a` is skipped from the matrix on subsequent eval.
{ ciBridge }:
{ pkgs, lib, ... }:
let
  inherit (import ./ci-common.nix { inherit pkgs lib; })
    flakeLock
    nixModule
    lanModule
    ;
  nixPkg = pkgs.nix;

  mkLockedFlake =
    name: jobsNix:
    pkgs.runCommand name { } ''
      mkdir "$out"
      cat > "$out/flake.nix" <<'EOF'
      {
        description = "Locked ci-distributed-build fixture.";
        outputs = { self }:
          let
            mkDrv = name: cmd: extra: derivation ({
              inherit name;
              system = "x86_64-linux";
              builder = "/bin/sh";
              args = [ "-c" cmd ];
            } // extra);
            sharedDep = mkDrv "ci-dist-shared-dep" "echo shared-v1 > ''$out" { };
            brokenDep = mkDrv "ci-dist-broken-dep" "echo broken-dep-sentinel >&2; exit 1" { };
          in {
            hydraJobs = {
      ${jobsNix}
            };
          };
      }
      EOF
      cp ${flakeLock} "$out/flake.lock"
    '';

  flakeV1 = mkLockedFlake "ci-dist-flake-v1" ''
    local-job = mkDrv "ci-dist-local" "echo local > ''$out" {
      requiredSystemFeatures = [ "local-only" ];
    };
    remote-job = mkDrv "ci-dist-remote" "echo remote > ''$out" {
      requiredSystemFeatures = [ "remote-only" ];
    };
    kvm-job = mkDrv "ci-dist-kvm" "echo kvm-ok > ''$out" {
      requiredSystemFeatures = [ "kvm" ];
    };
    sub-job = mkDrv "ci-dist-sub" "echo MUST_NOT_BUILD >&2; exit 1" { };
    consumer-a = mkDrv "ci-dist-consumer-a" "read -r v < ''${sharedDep}; echo consumer-a:''$v > ''$out" { };
    consumer-b = mkDrv "ci-dist-consumer-b" "read -r v < ''${sharedDep}; echo consumer-b:''$v > ''$out" { };
    broken-dep = brokenDep;
    dependent-on-broken = mkDrv "ci-dist-dep-broken" "read -r v < ''${brokenDep}; echo ''$v > ''$out" { };
    independent-ok = mkDrv "ci-dist-independent-ok" "echo independent > ''$out" { };
  '';

  flakeReplay = mkLockedFlake "ci-dist-flake-replay" ''
    consumer-a = mkDrv "ci-dist-consumer-a" "read -r v < ''${sharedDep}; echo consumer-a:''$v > ''$out" { };
    consumer-c = mkDrv "ci-dist-consumer-c" "read -r v < ''${sharedDep}; echo consumer-c:''$v > ''$out" { };
  '';

  flakeOffline = mkLockedFlake "ci-dist-flake-offline" ''
    offline-local-progress = mkDrv "ci-dist-offline-local" "echo offline-local > ''$out" { };
  '';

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
in
{
  name = "ci-distributed-build";
  nodes = {
    runner = {
      imports = [
        nixModule
        (lanModule "192.168.1.1")
      ];
      virtualisation.memorySize = 2048;
      users = {
        groups.nix-builder = { };
        users.nix-builder = {
          isSystemUser = true;
          group = "nix-builder";
          home = "/var/lib/nix-builder";
          createHome = true;
          shell = pkgs.bash;
        };
      };
      systemd.tmpfiles.rules = [
        "d /nix/var/nix/gcroots/ci-runs 0755 nix-builder nix-builder 1d"
        "d /var/lib/nix-builder/ci-runs 0755 nix-builder nix-builder 1d"
        "d /var/lib/nix-builder/locks 0755 nix-builder nix-builder -"
      ];
      nix = {
        distributedBuilds = true;
        buildMachines = [
          {
            hostName = "builder";
            sshUser = "nix-builder";
            sshKey = "/run/builder-ssh/id_host";
            protocol = "ssh-ng";
            systems = [ "x86_64-linux" ];
            maxJobs = 4;
            speedFactor = 360;
            supportedFeatures = [
              "remote-only"
              "kvm"
            ];
          }
        ];
        settings = {
          extra-system-features = [ "local-only" ];
          max-jobs = 2;
          builders-use-substitutes = true;
          fallback = true;
          trusted-users = [
            "root"
            "nix-builder"
          ];
        };
        extraOptions = "!include /run/upstream-cache/nix.conf";
      };
      programs.ssh.extraConfig = ''
        Match User nix-builder Host builder
          HostName 192.168.1.2
          Port 2222
          IdentityFile /run/builder-ssh/id_host
          IdentitiesOnly yes
          StrictHostKeyChecking yes
          UserKnownHostsFile /run/builder-ssh/known_hosts
          BatchMode yes
          RequestTTY no
          ConnectTimeout 3
          ConnectionAttempts 1
          ServerAliveInterval 15
          ServerAliveCountMax 2

        Host builder
          HostName 192.168.1.2
          Port 2222

        Host *
          ConnectTimeout 10
          RequestTTY yes
          ServerAliveInterval 60
          ServerAliveCountMax 5
      '';
      environment.systemPackages = [
        pkgs.jq
        pkgs.nix-eval-jobs
        pkgs.openssh
        ciBridge
        seedUpstreamCache
      ];
    };

    builder = {
      imports = [
        nixModule
        (lanModule "192.168.1.2")
      ];
      networking.firewall.allowedTCPPorts = [ 2222 ];
      users = {
        groups.nix-builder = { };
        users.nix-builder = {
          isSystemUser = true;
          group = "nix-builder";
          home = "/var/lib/nix-builder";
          createHome = true;
          shell = pkgs.bash;
        };
      };
      nix.settings = {
        extra-system-features = [
          "remote-only"
          "kvm"
        ];
        trusted-users = [
          "root"
          "nix-builder"
        ];
      };
      services.openssh = {
        enable = true;
        ports = [ 2222 ];
        extraConfig = ''
          Match User nix-builder
            AuthenticationMethods publickey
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            X11Forwarding no
            AllowTcpForwarding no
            AllowAgentForwarding no
            AllowStreamLocalForwarding no
            PermitTTY no
            PermitOpen none
            ForceCommand nix-daemon --stdio
        '';
      };
    };
  };

  testScript = ''
    import json

    start_all()
    runner.wait_for_unit("multi-user.target")
    builder.wait_for_unit("multi-user.target")
    builder.wait_for_unit("sshd.service")
    builder.wait_for_open_port(2222)

    # Wire pinned SSH key + known_hosts between runner and builder.
    runner.succeed(
        "mkdir -p /run/builder-ssh && chmod 700 /run/builder-ssh && "
        "ssh-keygen -t ed25519 -N \"\" -f /run/builder-ssh/id_host"
    )
    host_pub = runner.succeed("cat /run/builder-ssh/id_host.pub").strip()
    builder_host_pub = builder.succeed("cat /etc/ssh/ssh_host_ed25519_key.pub").strip()
    runner.succeed(
        f"printf '[192.168.1.2]:2222 %s\\n' '{builder_host_pub}' > /run/builder-ssh/known_hosts && "
        "chmod 644 /run/builder-ssh/known_hosts"
    )
    builder.succeed(
        "mkdir -p /var/lib/nix-builder/.ssh && "
        f"printf '%s\\n' '{host_pub}' > /var/lib/nix-builder/.ssh/authorized_keys && "
        "chown -R nix-builder:nix-builder /var/lib/nix-builder/.ssh && "
        "chmod 700 /var/lib/nix-builder/.ssh && chmod 600 /var/lib/nix-builder/.ssh/authorized_keys"
    )

    # Verify ssh -G ordering: nix-builder gets ConnectTimeout 3 / RequestTTY false;
    # ordinary interactive user retains ConnectTimeout 10 / RequestTTY true.
    nb_ssh = runner.succeed("ssh -G -l nix-builder builder")
    assert "connecttimeout 3\n" in nb_ssh, nb_ssh
    assert "serveraliveinterval 15\n" in nb_ssh, nb_ssh
    assert "requesttty false\n" in nb_ssh, nb_ssh
    assert "batchmode yes\n" in nb_ssh, nb_ssh
    root_ssh = runner.succeed("ssh -G root@builder")
    assert "connecttimeout 10\n" in root_ssh, root_ssh
    assert "requesttty true\n" in root_ssh, root_ssh

    # Seed signed upstream binary cache for sub-job.
    runner.succeed("seed-upstream-cache ${flakeV1}")
    runner.succeed("systemctl restart nix-daemon.service")

    sha1 = "1" * 40
    # 1. Eval wave 1: sub-job pre-substituted -> excluded from matrix.
    eval1 = json.loads(
        runner.succeed(
            f"runuser -u nix-builder -- ci-bridge eval "
            f"--flake 'path:${flakeV1}#hydraJobs' --workers 2 --max-memory-size 1024 "
            f"--repo yi/nixos --rev {sha1} --branch develop --event push --run-key run-1"
        )
    )
    matrix1 = {item["job"]: item["drvPath"] for item in eval1["matrix"]}
    assert "sub-job" not in matrix1, f"sub-job should be pre-substituted: {matrix1}"
    assert eval1["manifest"]["jobs"]["sub-job"]["cached"] is True
    sub_out = eval1["manifest"]["jobs"]["sub-job"]["outputs"]["out"]
    assert runner.succeed(f"cat '{sub_out}'").strip() == "from-trusted-upstream-cache"
    runner.succeed("test -d /nix/var/nix/gcroots/ci-runs/run-1")

    # 2. Build matrix jobs with builder online.
    build_logs = {}
    for job in ("local-job", "remote-job", "kvm-job", "consumer-a", "consumer-b", "independent-ok"):
        build_logs[job] = runner.succeed(
            f"runuser -u nix-builder -- ci-bridge build --run-key run-1 "
            f"--job '{job}' --drv '{matrix1[job]}' --remote-probe 192.168.1.2:2222 --local-slots 2 2>&1"
        )

    local_out = eval1["manifest"]["jobs"]["local-job"]["outputs"]["out"]
    remote_out = eval1["manifest"]["jobs"]["remote-job"]["outputs"]["out"]
    kvm_out = eval1["manifest"]["jobs"]["kvm-job"]["outputs"]["out"]
    assert runner.succeed(f"cat '{local_out}'").strip() == "local"
    assert runner.succeed(f"cat '{remote_out}'").strip() == "remote"
    assert runner.succeed(f"cat '{kvm_out}'").strip() == "kvm-ok"
    assert runner.succeed(f"cat '{eval1['manifest']['jobs']['consumer-a']['outputs']['out']}'").strip() == "consumer-a:shared-v1"
    assert runner.succeed(f"cat '{eval1['manifest']['jobs']['consumer-b']['outputs']['out']}'").strip() == "consumer-b:shared-v1"
    assert runner.succeed(f"cat '{eval1['manifest']['jobs']['independent-ok']['outputs']['out']}'").strip() == "independent"

    # Confirm remote-job & kvm-job offloaded to builder over ssh-ng (outputs exist on builder),
    # while local-job and pre-substituted sub-job never built on builder.
    assert "on 'ssh-ng://nix-builder@builder'" in build_logs["remote-job"], build_logs["remote-job"]
    assert "on 'ssh-ng://nix-builder@builder'" in build_logs["kvm-job"], build_logs["kvm-job"]
    builder.succeed(f"test -e '{remote_out}'")
    builder.succeed(f"test -e '{kvm_out}'")
    builder.fail(f"test -e '{local_out}'")
    builder.fail(f"test -e '{sub_out}'")

    # 3. Failing dep + dependent: both fail, and dependent prints shared-dep nix log.
    runner.fail(
        f"runuser -u nix-builder -- ci-bridge build --run-key run-1 "
        f"--job broken-dep --drv '{matrix1['broken-dep']}' --remote-probe 192.168.1.2:2222 --local-slots 2"
    )
    dep_out = runner.succeed(
        f"runuser -u nix-builder -- ci-bridge build --run-key run-1 "
        f"--job dependent-on-broken --drv '{matrix1['dependent-on-broken']}' "
        f"--remote-probe 192.168.1.2:2222 --local-slots 2 2>&1 || true"
    )
    assert "broken-dep-sentinel" in dep_out, f"missing shared-dep log:\n{dep_out}"

    # 4. Replay: consumer-a already locally valid -> excluded from matrix; only consumer-c builds.
    eval_replay = json.loads(
        runner.succeed(
            f"runuser -u nix-builder -- ci-bridge eval "
            f"--flake 'path:${flakeReplay}#hydraJobs' --workers 2 --max-memory-size 1024 "
            f"--repo yi/nixos --rev {sha1} --branch develop --event push --run-key run-replay"
        )
    )
    replay_jobs = [item["job"] for item in eval_replay["matrix"]]
    assert replay_jobs == ["consumer-c"], f"expected only consumer-c, got {replay_jobs}"

    # 5. Offline fallback: stop builder sshd -> probe detects offline and builds locally with slot lock.
    builder.succeed("systemctl stop sshd.service")
    eval_off = json.loads(
        runner.succeed(
            f"runuser -u nix-builder -- ci-bridge eval "
            f"--flake 'path:${flakeOffline}#hydraJobs' --workers 2 --max-memory-size 1024 "
            f"--repo yi/nixos --rev {sha1} --branch develop --event push --run-key run-offline"
        )
    )
    off_drv = eval_off["matrix"][0]["drvPath"]
    off_log = runner.succeed(
        f"runuser -u nix-builder -- ci-bridge build --run-key run-offline "
        f"--job offline-local-progress --drv '{off_drv}' "
        f"--remote-probe 192.168.1.2:2222 --probe-ttl-seconds 0 --local-slots 2"
    )
    assert "(local," in off_log, f"expected local fallback mode, got:\n{off_log}"
    assert runner.succeed(f"cat '{eval_off['manifest']['jobs']['offline-local-progress']['outputs']['out']}'").strip() == "offline-local"
  '';
}
