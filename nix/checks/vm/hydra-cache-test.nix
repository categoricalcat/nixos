# Disposable VM qualification test for the isolated signed Harmonia CI cache
# (Phase 3 step 3):
# - Fresh client store with builds disabled (`max-jobs = 0`, `builders = ""`)
#   and ONLY `http://192.168.1.1:5000` enabled fetches full signed system,
#   wrapper, package, and shell closures plus `.drv` closures before and after
#   `nix-collect-garbage`.
# - Verifies rollback retention (`keepnr = 3`: rev2..rev4 kept) and reclamation
#   of expired rev1 from both the isolated SQLite DB (404) and host `/nix/store`.
# - Negative checks: wrong signing key rejected, missing reference rejected,
#   and unrelated local/bot-only host `/nix/store` paths return 404 (never
#   signed or served).
{ nixpkgs, hydraBridge }:
{ pkgs, lib, ... }:
let
  inherit (import (nixpkgs + "/nixos/tests/hydra/common.nix")) baseConfig;
  inherit (import ./hydra-common.nix { inherit pkgs lib; })
    flakeLock
    nixModule
    lanModule
    cacheCoordinator
    hydraPutJobset
    ;

  mkRevFlake =
    revTag:
    pkgs.runCommand "hydra-cache-flake-${revTag}" { } ''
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
          in {
            hydraJobs = {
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

  rev1 = mkRevFlake "rev1";
  rev2 = mkRevFlake "rev2";
  rev3 = mkRevFlake "rev3";
  rev4 = mkRevFlake "rev4";
in
{
  name = "hydra-cache";
  nodes = {
    coordinator = {
      imports = [
        baseConfig
        nixModule
        (lanModule "192.168.1.1")
        cacheCoordinator
      ];
      environment.systemPackages = [
        hydraPutJobset
        hydraBridge
        pkgs.sqlite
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
    coordinator.wait_for_unit("postgresql.target")
    coordinator.wait_for_unit("hydra-init.service")
    coordinator.wait_for_unit("hydra-queue-runner.service")
    coordinator.wait_for_unit("hydra-evaluator.service")
    coordinator.wait_for_unit("hydra-server.service")
    coordinator.wait_for_unit("hydra-builder.service")
    coordinator.wait_for_open_port(3000)
    coordinator.wait_for_unit("harmonia.socket")
    client.wait_for_unit("multi-user.target")

    # Verify Hydra's keep-outputs / keep-derivations settings are active.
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
        "runuser -u hydra -- hydra-bridge init-cache --cache-db /var/lib/nix-cache/db.sqlite"
    )
    assert client.succeed(
        "curl -s -o /dev/null -w '%{http_code}' http://192.168.1.1:5000/nix-cache-info"
    ).strip() == "200"

    coordinator.succeed("hydra-create-user admin --role admin --password admin")
    coordinator.wait_until_succeeds(
        'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/machines | jq -e "length >= 1"'
    )

    # Build 4 sequential revisions (keepnr = 3 -> rev2..rev4 retained, rev1 expires).
    rev_builds = {}
    for idx, (tag, path) in enumerate([
        ("rev1", "${rev1}"),
        ("rev2", "${rev2}"),
        ("rev3", "${rev3}"),
        ("rev4", "${rev4}"),
    ], start=1):
        coordinator.succeed(f"hydra-put-jobset main path:{path} 0 3")
        coordinator.wait_until_succeeds(
            f'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/jobset/ci/main/evals '
            f'| jq -e ".evals | length >= {idx}"'
        )
        ev_id = coordinator.succeed(
            'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/jobset/ci/main/evals '
            '| jq -r ".evals[0].id"'
        ).strip()
        for job in ("package-demo", "nixos-demo", "deploy-demo", "shell-demo"):
            coordinator.wait_until_succeeds(
                f'curl -fsSL -H "Accept: application/json" http://127.0.0.1:3000/eval/{ev_id}/job/{job} '
                '| jq -e ".finished == 1 and .buildstatus == 0"'
            )
        builds = {
            b["job"]: b
            for b in json.loads(
                coordinator.succeed(
                    f'curl -fsS -H "Accept: application/json" http://127.0.0.1:3000/eval/{ev_id}/builds'
                )
            )
        }
        rev_builds[tag] = builds

    # Create unrelated local developer path and bot-only sandbox path in host /nix/store.
    local_dev = coordinator.succeed(
        "nix-build --no-out-link -E "
        "'derivation { name = \"local-only-dev\"; system = \"x86_64-linux\"; builder = \"/bin/sh\"; args = [\"-c\" \"echo local-dev > $out\"]; }'"
    ).strip()
    bot_only = coordinator.succeed(
        "nix-build --no-out-link -E "
        "'derivation { name = \"bot-only-sandbox\"; system = \"x86_64-linux\"; builder = \"/bin/sh\"; args = [\"-c\" \"echo bot-only > $out\"]; }'"
    ).strip()

    # Sync isolated Harmonia SQLite DB + GC roots (keepnr = 3).
    sync_stats = json.loads(
        coordinator.succeed(
            "hydra-bridge sync-cache --hydra-url http://127.0.0.1:3000 --project ci --jobsets main --keep-nr 3"
        )
    )
    assert sync_stats["roots"] > 0 and sync_stats["valid_paths"] > 0, sync_stats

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
            out_p = rev_builds[tag][job]["buildoutputs"]["out"]["path"]
            client.succeed(client_fetch("/tmp/fresh-pre-gc", out_p))
            assert tag in client.succeed(f"cat /tmp/fresh-pre-gc{out_p}")
        # Verify .drv availability for CD on deploy-demo wrapper.
        drv_p = rev_builds[tag]["deploy-demo"]["drvpath"]
        client.succeed(client_fetch("/tmp/fresh-pre-gc", drv_p, drv=True))
        client.succeed(f"test -f /tmp/fresh-pre-gc{drv_p}")

    # --- Negative checks: unrelated local/bot paths & expired rev1 return 404 ---
    for forbidden in (
        local_dev,
        bot_only,
        rev_builds["rev1"]["nixos-demo"]["buildoutputs"]["out"]["path"],
    ):
        hp = hash_part(forbidden)
        code = client.succeed(
            f"curl -s -o /dev/null -w '%{{http_code}}' http://192.168.1.1:5000/{hp}.narinfo"
        ).strip()
        assert code == "404", f"expected 404 for {forbidden}, got HTTP {code}"
        client.fail(client_fetch("/tmp/fresh-neg", forbidden))

    # --- Negative check: wrong signature key rejected ---
    rev4_sys = rev_builds["rev4"]["nixos-demo"]["buildoutputs"]["out"]["path"]
    client.fail(client_fetch("/tmp/fresh-wrong-sig", rev4_sys, key=wrong_pub))

    # --- Run Hydra GC roots cleanup + nix-collect-garbage on coordinator ---
    # hydra-update-gc-roots retains roots younger than 24h (ctime < now - 86400);
    # advance the VM clock past that grace window to exercise real reclamation.
    coordinator.succeed("date -s '+25 hours'")
    coordinator.succeed("runuser -u hydra -- hydra-update-gc-roots")
    coordinator.succeed(
        "hydra-bridge sync-cache --hydra-url http://127.0.0.1:3000 --project ci --jobsets main --keep-nr 3"
    )
    coordinator.succeed("nix-collect-garbage")

    # Expired rev1 output must be reclaimed from host /nix/store (no GC root left).
    rev1_sys = rev_builds["rev1"]["nixos-demo"]["buildoutputs"]["out"]["path"]
    coordinator.fail(f"test -e '{rev1_sys}'")

    # --- Post-GC client fetch into a SECOND fresh store: retained rev2..rev4 intact ---
    for tag in ("rev2", "rev3", "rev4"):
        for job in ("package-demo", "nixos-demo", "deploy-demo", "shell-demo"):
            out_p = rev_builds[tag][job]["buildoutputs"]["out"]["path"]
            client.succeed(client_fetch("/tmp/fresh-post-gc", out_p))
            assert tag in client.succeed(f"cat /tmp/fresh-post-gc{out_p}")
        drv_p = rev_builds[tag]["deploy-demo"]["drvpath"]
        client.succeed(client_fetch("/tmp/fresh-post-gc", drv_p, drv=True))
        client.succeed(f"test -f /tmp/fresh-post-gc{drv_p}")

    # --- Negative check: missing reference rejected ---
    # Remove rev4's transitive dependency (`cache-lib-rev4`) from isolated cache DB
    # while leaving `nixos-demo` intact -> client closure fetch must fail closed.
    rev4_pkg = rev_builds["rev4"]["package-demo"]["buildoutputs"]["out"]["path"]
    rev4_lib = coordinator.succeed(
        f"nix-store -q --references '{rev4_pkg}'"
    ).strip().splitlines()[0]
    coordinator.succeed(
        f"sqlite3 /var/lib/nix-cache/db.sqlite \"DELETE FROM ValidPaths WHERE path = '{rev4_lib}';\""
    )
    client.fail(client_fetch("/tmp/fresh-missing-ref", rev4_sys))
  '';
}
