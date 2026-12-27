# Disposable VM qualification test for the isolated signed Harmonia CI cache:
# - Fresh client store with builds disabled (`max-jobs = 0`, `builders = ""`)
#   and ONLY `http://192.168.1.1:5000` enabled fetches full signed system,
#   wrapper, package, and shell closures plus `.drv` closures before and after
#   `nix-collect-garbage`.
# - Verifies rollback retention (`keep-per-branch = 3`: rev2..rev4 kept, rev1
#   reclaimed from isolated DB (404) and host `/nix/store`), plus preservation
#   of the latest all-green run on `develop` even after 3 consecutive failures.
# - Verifies I1 cache isolation: PR events and non-allowed branches are refused;
#   unrelated local/bot host store paths return 404; wrong signing key and
#   missing transitive reference fail closed.
{ ciBridge }:
{ pkgs, lib, ... }:
let
  inherit (import ./ci-common.nix { inherit pkgs lib; })
    flakeLock
    nixModule
    lanModule
    cacheCoordinator
    ;

  mkRevFlake =
    revTag: breakCheck:
    pkgs.runCommand "ci-cache-flake-${revTag}" { } ''
      mkdir "$out"
      cat > "$out/flake.nix" <<'EOF'
      {
        description = "Cache qualification fixture (${revTag})";
        outputs = { self }:
          let
            mkDrv = name: cmd: derivation {
              inherit name;
              system = "x86_64-linux";
              builder = "/bin/sh";
              args = [ "-c" cmd ];
            };
            libDep = mkDrv "cache-lib-${revTag}" "echo lib-${revTag} > ''$out";
            pkg = mkDrv "cache-pkg-${revTag}" "echo pkg-${revTag} ''${libDep} > ''$out";
            sys = mkDrv "cache-system-${revTag}" "echo system-${revTag} ''${pkg} > ''$out";
            wrapper = mkDrv "cache-wrapper-${revTag}" "echo wrapper-${revTag} ''${sys} > ''$out";
            shell = mkDrv "cache-shell-${revTag}" "echo shell-${revTag} ''${pkg} > ''$out";
            check = mkDrv "cache-check-${revTag}" ${
              if breakCheck then ''"echo broken >&2; exit 1"'' else ''"echo ok-${revTag} > ''$out"''
            };
          in {
            hydraJobs = {
              contracts = check;
              package-demo = pkg;
              nixos-demo = sys;
              deploy-demo = wrapper;
              shell-demo = shell;
            };
          };
      }
      EOF
      cp ${flakeLock} "$out/flake.lock"
    '';

  rev1 = mkRevFlake "rev1" false;
  rev2 = mkRevFlake "rev2" false;
  rev3 = mkRevFlake "rev3" false;
  rev4 = mkRevFlake "rev4" false;
  devGreen = mkRevFlake "dev0" false;
  devBad1 = mkRevFlake "devbad1" true;
  devBad2 = mkRevFlake "devbad2" true;
  devBad3 = mkRevFlake "devbad3" true;
in
{
  name = "ci-cache";
  nodes = {
    coordinator = {
      imports = [
        nixModule
        (lanModule "192.168.1.1")
        cacheCoordinator
      ];
      environment.systemPackages = [
        pkgs.jq
        pkgs.nix-eval-jobs
        pkgs.sqlite
        ciBridge
      ];
    };

    client = {
      imports = [
        nixModule
        (lanModule "192.168.1.2")
      ];
      nix.settings = {
        max-jobs = 0;
        substituters = lib.mkForce [ ];
      };
      environment.systemPackages = [ pkgs.curl ];
    };
  };

  testScript = ''
    import json
    import os

    start_all()
    coordinator.wait_for_unit("multi-user.target")
    coordinator.wait_for_unit("harmonia.socket")
    client.wait_for_unit("multi-user.target")

    # Verify standalone keep-outputs / keep-derivations settings are active.
    nix_cfg = coordinator.succeed("nix config show")
    assert "keep-outputs = true" in nix_cfg
    assert "keep-derivations = true" in nix_cfg

    # Generate signing keypair (and a wrong keypair for negative signature tests).
    coordinator.succeed(
        "nix key generate-secret --key-name nix-cache-test-1 > /run/cache-keys/secret && "
        "chmod 0400 /run/cache-keys/secret && "
        "nix key convert-secret-to-public < /run/cache-keys/secret > /run/cache-keys/pub && "
        "nix key generate-secret --key-name nix-cache-wrong-1 > /run/cache-keys/wrong-secret && "
        "nix key convert-secret-to-public < /run/cache-keys/wrong-secret > /run/cache-keys/wrong-pub"
    )
    pub_key = coordinator.succeed("cat /run/cache-keys/pub").strip()
    wrong_pub = coordinator.succeed("cat /run/cache-keys/wrong-pub").strip()

    # Verify init-cache creates a readable empty DB so harmonia starts cleanly on cold boot.
    coordinator.succeed(
        "runuser -u nix-builder -- ci-bridge init-cache --cache-db /var/lib/nix-cache/db.sqlite"
    )
    assert client.succeed(
        "curl -s -o /dev/null -w '%{http_code}' http://192.168.1.1:5000/nix-cache-info"
    ).strip() == "200"

    def run_ci_cycle(flake_path, branch, event, run_key, sha_char, allow_fail=False):
        sha = sha_char * 40
        ev = json.loads(
            coordinator.succeed(
                f"runuser -u nix-builder -- ci-bridge eval "
                f"--flake 'path:{flake_path}#hydraJobs' --workers 2 --max-memory-size 1024 "
                f"--repo yi/nixos --rev {sha} --branch {branch} --event {event} --run-key {run_key}"
            )
        )
        matrix_jobs = {item["job"]: item for item in ev["matrix"]}
        if "nixos-demo" in matrix_jobs:
            assert "deploy-demo" not in matrix_jobs, matrix_jobs
            assert matrix_jobs["nixos-demo"]["after"]["job"] == "deploy-demo", matrix_jobs["nixos-demo"]
        for item in ev["matrix"]:
            steps = [item, item["after"]] if "after" in item else [item]
            for step in steps:
                cmd = (
                    f"runuser -u nix-builder -- ci-bridge build "
                    f"--run-key {run_key} --job '{step['job']}' --drv '{step['drvPath']}' --local-slots 2"
                )
                if allow_fail:
                    rc, _ = coordinator.execute(cmd)
                    if rc != 0:
                        break
                else:
                    coordinator.succeed(cmd)
        return ev

    # I1 negative checks: pull_request and non-allowed branch refused before touching cache.
    run_ci_cycle("${rev1}", "develop", "pull_request", "pr-blocked", "a")
    coordinator.fail("runuser -u nix-builder -- ci-bridge publish --run-key pr-blocked --allowed-branches main,develop")
    coordinator.fail("test -e /var/lib/nix-cache/ledger.json")

    run_ci_cycle("${rev1}", "feature/nope", "push", "branch-blocked", "b")
    coordinator.fail("runuser -u nix-builder -- ci-bridge publish --run-key branch-blocked --allowed-branches main,develop")
    coordinator.fail("test -e /var/lib/nix-cache/ledger.json")

    # Clean up un-published test run gcroots so rev1 can be collected after expiry below.
    coordinator.succeed("rm -rf /nix/var/nix/gcroots/ci-runs/pr-blocked /nix/var/nix/gcroots/ci-runs/branch-blocked")

    # Build + publish 4 sequential revisions on main (keep-per-branch = 3 -> rev2..rev4 kept, rev1 expires).
    rev_manifests = {}
    for tag, path, ch in [
        ("rev1", "${rev1}", "1"),
        ("rev2", "${rev2}", "2"),
        ("rev3", "${rev3}", "3"),
        ("rev4", "${rev4}", "4"),
    ]:
        ev = run_ci_cycle(path, "main", "push", f"main-{tag}", ch)
        pub = json.loads(
            coordinator.succeed(
                f"runuser -u nix-builder -- ci-bridge publish --run-key main-{tag} "
                f"--allowed-branches main,develop --keep-per-branch 3"
            )
        )
        assert pub["allChecksGreen"] is True, pub
        rev_manifests[tag] = ev["manifest"]["jobs"]

    # Build + publish 1 green baseline on develop followed by 3 broken runs -> green baseline stays pinned!
    dev0_ev = run_ci_cycle("${devGreen}", "develop", "push", "dev-0", "5")
    coordinator.succeed(
        "runuser -u nix-builder -- ci-bridge publish --run-key dev-0 --allowed-branches main,develop --keep-per-branch 3"
    )
    for idx, (path, ch) in enumerate([("${devBad1}", "6"), ("${devBad2}", "7"), ("${devBad3}", "8")], start=1):
        run_ci_cycle(path, "develop", "push", f"dev-bad-{idx}", ch, allow_fail=True)
        pub = json.loads(
            coordinator.succeed(
                f"runuser -u nix-builder -- ci-bridge publish --run-key dev-bad-{idx} "
                f"--allowed-branches main,develop --keep-per-branch 3"
            )
        )
        assert pub["allChecksGreen"] is False, pub

    # Create unrelated local developer path and bot-only sandbox path in host /nix/store.
    local_dev = coordinator.succeed(
        "nix-build --no-out-link -E "
        "'derivation { name = \"local-only-dev\"; system = \"x86_64-linux\"; builder = \"/bin/sh\"; args = [\"-c\" \"echo local-dev > $out\"]; }'"
    ).strip()
    bot_only = coordinator.succeed(
        "nix-build --no-out-link -E "
        "'derivation { name = \"bot-only-sandbox\"; system = \"x86_64-linux\"; builder = \"/bin/sh\"; args = [\"-c\" \"echo bot-only > $out\"]; }'"
    ).strip()

    def hash_part(store_path):
        return os.path.basename(store_path).split("-", 1)[0]

    def client_fetch(store_root, target, key=pub_key, drv=False):
        flag = "--derivation" if drv else ""
        return (
            f"nix copy {flag} --from http://192.168.1.1:5000 --to 'local?root={store_root}' "
            f'--option max-jobs 0 --option builders "" --option require-sigs true '
            f"--option substituters 'http://192.168.1.1:5000' "
            f"--option trusted-public-keys '{key}' '{target}'"
        )

    # --- Pre-GC client fetch (fresh store, builds disabled, ONLY proposed cache) ---
    for tag in ("rev2", "rev3", "rev4"):
        for job in ("package-demo", "nixos-demo", "deploy-demo", "shell-demo"):
            out_p = rev_manifests[tag][job]["outputs"]["out"]
            client.succeed(client_fetch("/tmp/fresh-pre-gc", out_p))
            assert tag in client.succeed(f"cat /tmp/fresh-pre-gc{out_p}")
        drv_p = rev_manifests[tag]["deploy-demo"]["drvPath"]
        client.succeed(client_fetch("/tmp/fresh-pre-gc", drv_p, drv=True))
        client.succeed(f"test -f /tmp/fresh-pre-gc{drv_p}")

    # --- Negative checks: unrelated local/bot paths & expired rev1 return 404 ---
    for forbidden in (
        local_dev,
        bot_only,
        rev_manifests["rev1"]["nixos-demo"]["outputs"]["out"],
    ):
        hp = hash_part(forbidden)
        code = client.succeed(
            f"curl -s -o /dev/null -w '%{{http_code}}' http://192.168.1.1:5000/{hp}.narinfo"
        ).strip()
        assert code == "404", f"expected 404 for {forbidden}, got HTTP {code}"
        client.fail(client_fetch("/tmp/fresh-neg", forbidden))

    # --- Negative check: wrong signature key rejected ---
    rev4_sys = rev_manifests["rev4"]["nixos-demo"]["outputs"]["out"]
    client.fail(client_fetch("/tmp/fresh-wrong-sig", rev4_sys, key=wrong_pub))

    # --- Run nix-collect-garbage on coordinator ---
    coordinator.succeed("nix-collect-garbage")

    # Expired rev1 output must be reclaimed from host /nix/store (no GC root left).
    rev1_sys = rev_manifests["rev1"]["nixos-demo"]["outputs"]["out"]
    coordinator.fail(f"test -e '{rev1_sys}'")

    # --- Post-GC client fetch into a SECOND fresh store: retained rev2..rev4 & dev0 baseline intact ---
    for tag in ("rev2", "rev3", "rev4"):
        for job in ("package-demo", "nixos-demo", "deploy-demo", "shell-demo"):
            out_p = rev_manifests[tag][job]["outputs"]["out"]
            client.succeed(client_fetch("/tmp/fresh-post-gc", out_p))
            assert tag in client.succeed(f"cat /tmp/fresh-post-gc{out_p}")
        drv_p = rev_manifests[tag]["deploy-demo"]["drvPath"]
        client.succeed(client_fetch("/tmp/fresh-post-gc", drv_p, drv=True))
        client.succeed(f"test -f /tmp/fresh-post-gc{drv_p}")

    dev0_sys = dev0_ev["manifest"]["jobs"]["nixos-demo"]["outputs"]["out"]
    client.succeed(client_fetch("/tmp/fresh-post-gc", dev0_sys))
    assert "dev0" in client.succeed(f"cat /tmp/fresh-post-gc{dev0_sys}")

    # --- Negative check: missing reference rejected ---
    rev4_pkg = rev_manifests["rev4"]["package-demo"]["outputs"]["out"]
    rev4_lib = coordinator.succeed(
        f"nix-store -q --references '{rev4_pkg}'"
    ).strip().splitlines()[0]
    coordinator.succeed(
        f"sqlite3 /var/lib/nix-cache/db.sqlite \"DELETE FROM ValidPaths WHERE path = '{rev4_lib}';\""
    )
    client.fail(client_fetch("/tmp/fresh-missing-ref", rev4_sys))
  '';
}
