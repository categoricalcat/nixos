{ self, lib, ... }:
let
  addresses = import ../../../modules/addresses.nix;
  parseIdentity =
    (import ../../../modules/virtualisation/container-identity.nix { inherit lib; }).parse;
  aiModels = import ../../../modules/services/ai/models.nix { inherit lib; };
  inherit
    (
      (import ../../../nix/sources.nix {
        callPackage = _: _: { };
        inherit lib;
      })
    )
    ociRef
    ;
  generatedSources = builtins.fromJSON (builtins.readFile ../../../nix/sources/generated.json);
  opencodeYifuwuqi = aiModels.opencodeModelsForHost "yifuwuqi";
  opencodeYitaishi = aiModels.opencodeModelsForHost "yitaishi";
  opencode =
    self.nixosConfigurations.yifuwuqi.config.home-manager.users.yi.programs.opencode.settings;
  opencodeAgents = opencode.agents;
  expectedLocal = "local/qwen3.5-9b";

  nixUnitFailures = lib.debug.runTests (
    {
      testContainerUserPair = {
        expr = parseIdentity { user = "330:331"; };
        expected = {
          uid = 330;
          gid = 331;
          rootReason = null;
        };
      };
      testContainerUidOnly = {
        expr = parseIdentity { user = "330"; };
        expected = {
          uid = 330;
          gid = null;
          rootReason = null;
        };
      };
      testContainerEnvIds = {
        expr = parseIdentity {
          environment = {
            PUID = "330";
            PGID = "331";
          };
        };
        expected = {
          uid = 330;
          gid = 331;
          rootReason = null;
        };
      };
      testContainerRootReason = {
        expr = parseIdentity { rootReason = "host net"; };
        expected = {
          uid = null;
          gid = null;
          rootReason = "host net";
        };
      };
      testAddressDomain = {
        expr = addresses.baseDomain;
        expected = "aset.love";
      };
      testYifuwuqiLanHost = {
        expr = addresses.hosts.yifuwuqi.network.lan.ipv4.host;
        expected = "10.42.0.2";
      };
      testOpencodeReasoningOutput = {
        expr = opencodeYifuwuqi."qwen3.5-9b".limit.output;
        expected = 32768;
      };
      testOpencodeTextOutput = {
        expr = opencodeYifuwuqi."starry-ocean-12b-uncensored".limit.output;
        expected = 8192;
      };
      testOpencodeYitaishiContext = {
        expr = opencodeYitaishi."qwen4-35b-a3b".limit;
        expected = {
          context = 98304;
          output = 32768;
        };
      };
      testOpencodeQwen4Efforts = {
        expr = opencode.providers.yitaishi.models."qwen4-35b-a3b".capabilities.reasoning.effort;
        expected = [
          "off"
          "low"
          "high"
          "xhigh"
        ];
      };
      testOpencodeMuseContext = {
        expr = opencodeYitaishi."muse-glimmer-1.5".limit;
        expected = {
          context = 65536;
          output = 32768;
        };
      };
      testOpencodeMuseEfforts = {
        expr = opencode.providers.yitaishi.models."muse-glimmer-1.5".capabilities.reasoning.effort;
        expected = [
          "low"
          "medium"
          "high"
          "xhigh"
        ];
      };
      testImageWidth = {
        expr = (aiModels.imageModelsForHost "yitaishi").noobai.width;
        expected = 832;
      };
      testOpencodeOffloadAgents = {
        expr = {
          inherit (opencode) model;
          build = opencodeAgents.build.model;
          plan = opencodeAgents.plan.model;
          title = opencodeAgents.title.model;
          summary = opencodeAgents.summary.model;
          explore = {
            inherit (opencodeAgents.explore) model steps;
          };
          light = {
            inherit (opencodeAgents.light) mode model steps;
          };
          heavy = {
            inherit (opencodeAgents.heavy) mode model;
          };
          research = opencodeAgents.research.model;
          hasCompactionOverride = opencodeAgents ? compaction;
        };
        expected = {
          model = expectedLocal;
          build = expectedLocal;
          plan = expectedLocal;
          title = "${expectedLocal}#fast";
          summary = "${expectedLocal}#fast";
          explore = {
            model = expectedLocal;
            steps = 4;
          };
          light = {
            mode = "subagent";
            model = expectedLocal;
            steps = 4;
          };
          heavy = {
            mode = "subagent";
            model = "yitaishi/qwen4-35b-a3b";
          };
          research = "${expectedLocal}#research";
          hasCompactionOverride = false;
        };
      };
      # A direct-listed MCP server inlines every tool schema into every
      # request; Railway alone measured ~65k tokens and left the 96k Qwen4
      # window ~3k of headroom after compaction. Only Firecrawl stays direct
      # (four small tools, and `research` allows them by name).
      testOpencodeMcpCodemode = {
        expr = builtins.mapAttrs (_: s: s.codemode or true) opencode.mcp.servers;
        expected = {
          firecrawl = false;
          railway = true;
          figma = true;
          jira = true;
        };
      };
      # `keep.tokens` must fit inside the smallest window's compaction trigger
      # (starry-ocean: 32k - 16k floor = 16,768) or compaction cannot fit a
      # summary plus the kept tail.
      testOpencodeCompactionKeep = {
        expr = {
          inherit (opencode.compaction) auto background;
          keep = opencode.compaction.keep.tokens;
        };
        expected = {
          auto = true;
          background = true;
          keep = 8000;
        };
      };
      testOciRefCanonicalization =
        let
          digest = "sha256:test-digest";
          ref =
            imageName:
            ociRef {
              inherit imageName;
              imageDigest = digest;
            };
        in
        {
          expr = {
            ghcr = ref "ghcr.io/firecrawl/firecrawl";
            lscr = ref "lscr.io/linuxserver/qbittorrent";
            localhost = ref "localhost/my-app";
            portRegistry = ref "registry:5000/org/app";
            dockerOrg = ref "cloudflare/cloudflared";
            dockerLibrary = ref "library/redis";
            bareOfficial = ref "redis";
            singleDotted = ref "my.image";
          };
          expected = {
            ghcr = "ghcr.io/firecrawl/firecrawl@${digest}";
            lscr = "lscr.io/linuxserver/qbittorrent@${digest}";
            localhost = "localhost/my-app@${digest}";
            portRegistry = "registry:5000/org/app@${digest}";
            dockerOrg = "docker.io/cloudflare/cloudflared@${digest}";
            dockerLibrary = "docker.io/library/redis@${digest}";
            bareOfficial = "docker.io/library/redis@${digest}";
            singleDotted = "docker.io/library/my.image@${digest}";
          };
        };

      testGeneratedNoFetchTarball = {
        expr = !(lib.hasInfix "fetchTarball" (builtins.readFile ../../../nix/sources/generated.nix));
        expected = true;
      };
      testGeneratedMatchesNvfetcherToml = {
        expr =
          lib.attrNames (fromTOML (builtins.readFile ../../../nix/nvfetcher.toml))
          == lib.attrNames generatedSources;
        expected = true;
      };
      testRustortionVersionsMatch = {
        expr = generatedSources.rustortion-standalone.version == generatedSources.rustortion-plugin.version;
        expected = true;
      };
      testUnmanagedHashesIgnoresManaged =
        let
          ruleLines = lib.splitString "\n" (
            builtins.readFile ../../../nix/ast-grep/rules/no-unmanaged-hashes.yml
          );
          ignoredPaths =
            (lib.foldl'
              (
                acc: line:
                if line == "ignores:" then
                  acc // { inIgnores = true; }
                else if acc.inIgnores then
                  let
                    m = builtins.match "  - (.*)" line;
                  in
                  if m != null then
                    acc // { paths = acc.paths ++ [ (builtins.head m) ]; }
                  else
                    acc // { inIgnores = false; }
                else
                  acc
              )
              {
                inIgnores = false;
                paths = [ ];
              }
              ruleLines
            ).paths;
          updatePkgsEntries =
            lib.concatMap
              (
                part:
                if builtins.isList part then
                  let
                    name = builtins.elemAt part 0;
                    rel = builtins.elemAt part 1;
                  in
                  lib.optional (name != null) {
                    inherit name;
                    file = if lib.hasSuffix ".nix" rel then rel else "${rel}/default.nix";
                  }
                else
                  [ ]
              )
              (
                builtins.split "([a-z0-9-]+)[[:space:]]*=[[:space:]]*pkgs[.]callPackage[[:space:]]*[.][.]/([^[:space:]]+)[[:space:]]*[{][[:space:]]*[}][[:space:]]*;" (
                  builtins.readFile ../../../nix/update-pkgs.nix
                )
              );
          scriptTargetLines = lib.concatMap (
            line:
            let
              m = builtins.match "nix_update_targets=\\(([^)]+)\\)" line;
            in
            lib.optional (m != null) (builtins.head m)
          ) (lib.splitString "\n" (builtins.readFile ../../../packages/update-hashes/update-hashes.sh));
          scriptTargets =
            if lib.length scriptTargetLines == 1 then
              lib.splitString " " (builtins.head scriptTargetLines)
            else
              [ ];
        in
        {
          expr =
            ignoredPaths != [ ]
            && lib.elem "nix/sources/generated.nix" ignoredPaths
            && lib.all (p: builtins.pathExists (../../.. + "/${p}")) ignoredPaths
            &&
              lib.sort lib.lessThan (lib.remove "nix/sources/generated.nix" ignoredPaths)
              == lib.sort lib.lessThan (map (e: e.file) updatePkgsEntries)
            && lib.sort lib.lessThan scriptTargets == lib.sort lib.lessThan (map (e: e.name) updatePkgsEntries);
          expected = true;
        };
      testImageModelHfLfsHashes =
        let
          hfLfs = builtins.fromJSON (builtins.readFile ../../../nix/hf-lfs.json);
          modelKeys = lib.sort lib.lessThan (
            lib.concatMap (m: lib.mapAttrsToList (_: f: "${f.hfRepo}/${f.file}") m.files) (
              lib.attrValues aiModels.imageModels
            )
          );
        in
        {
          expr =
            lib.attrNames hfLfs == modelKeys
            && lib.all (h: builtins.match "[0-9a-f]{64}" h != null) (lib.attrValues hfLfs);
          expected = true;
        };

      testHydraJobsDeployWrappers =
        let
          deployNames = lib.sort lib.lessThan (lib.attrNames self.deploy.nodes);
          deployJobNames = lib.sort lib.lessThan (
            lib.filter (lib.hasPrefix "deploy-") (lib.attrNames self.hydraJobs)
          );
          syntheticJobs =
            (import ../../../nix/ci.nix {
              self = {
                checks.x86_64-linux = { };
                nixosConfigurations.yichuang.config.system.build.toplevel = "sys-yichuang";
                deploy.nodes = lib.genAttrs deployNames (h: {
                  profiles.system.path = "wrapper-${h}";
                });
                devShells.x86_64-linux = { };
              };
              inherit lib;
            }).flake.hydraJobs;
        in
        {
          expr =
            deployNames == [
              "yifuwuqi"
              "yirukou"
              "yitaishi"
              "yixiaoqing"
            ]
            && deployJobNames == map (h: "deploy-${h}") deployNames
            && !(self.hydraJobs ? deploy-yichuang)
            && lib.all (h: syntheticJobs."deploy-${h}" == "wrapper-${h}") deployNames
            && !(syntheticJobs ? deploy-yichuang)
            && syntheticJobs.nixos-yichuang == "sys-yichuang";
          expected = true;
        };

      testHydraJobsCollisionRejected =
        let
          collidingSelf = {
            checks.x86_64-linux."deploy-yifuwuqi" = "clash";
            nixosConfigurations = { };
            deploy.nodes.yifuwuqi.profiles.system.path = "wrapper";
            devShells.x86_64-linux = { };
          };
          evalResult =
            builtins.tryEval
              (import ../../../nix/ci.nix {
                self = collidingSelf;
                inherit lib;
              }).flake.hydraJobs;
        in
        {
          expr = evalResult.success;
          expected = false;
        };
    }
    // import ./desktop.nix { inherit self lib; }
  );
in
{
  perSystem =
    { pkgs, ... }:
    let
      yifuwuqiCfg = self.nixosConfigurations.yifuwuqi.config;
      slskdYaml = pkgs.writeText "yifuwuqi-slskd.yml" yifuwuqiCfg.sops.templates."slskd.yml".content;
      soularrIni = pkgs.writeText "yifuwuqi-soularr.ini" yifuwuqiCfg.sops.templates."soularr.ini".content;
      gluetunAuthMount = lib.findFirst (lib.hasSuffix ":/gluetun/auth/config.toml:ro") null (
        yifuwuqiCfg.virtualisation.oci-containers.containers.gluetun.volumes or [ ]
      );
      gluetunAuthFile =
        if gluetunAuthMount != null then
          lib.head (lib.splitString ":" gluetunAuthMount)
        else
          throw "arr-config-syntax: missing gluetun /gluetun/auth/config.toml:ro mount";
      recyclarrYaml =
        (pkgs.formats.yaml { }).generate "yifuwuqi-recyclarr.yml"
          yifuwuqiCfg.services.recyclarr.configuration;
      recyclarrPreStart = yifuwuqiCfg.systemd.services.recyclarr.preStart;
      recyclarrPreStartFile = pkgs.writeText "yifuwuqi-recyclarr-prestart.sh" recyclarrPreStart;
      recyclarrSettingsMatch = builtins.match ".*(/nix/store/[^[:space:]]+-recyclarr-settings\\.yml).*" recyclarrPreStart;
      recyclarrSettingsFile =
        if recyclarrSettingsMatch != null then
          builtins.head recyclarrSettingsMatch
        else
          throw "arr-config-syntax: missing recyclarr-settings.yml in recyclarr.preStart";
      ptBrMatch = builtins.match ".*(/nix/store/[^[:space:]]+-ptbr-dubbed-dual-audio\\.json).*" recyclarrPreStart;
      ptBrFile =
        if ptBrMatch != null then
          builtins.head ptBrMatch
        else
          throw "arr-config-syntax: missing ptbr-dubbed-dual-audio.json in recyclarr.preStart";
      pyCheck = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);
      yifuwuqiNoReadarrCfg =
        (self.nixosConfigurations.yifuwuqi.extendModules {
          modules = [
            {
              # Override the host priority-100 readarr.enable definition in an isolated check.
              yi.services.arr.services.readarr.enable = lib.mkForce false;
            }
          ];
        }).config;
      diskUsageTestCfg =
        (self.nixosConfigurations.yifuwuqi.extendModules {
          modules = [
            {
              # Override host /persist disk-usage paths so the unit script can run in the sandbox.
              services.disk-usage.paths = lib.mkForce {
                "/tmp/du-test/data" = "data";
                "/tmp/du-test/system" = "system";
                "/tmp/du-test/missing" = "data";
              };
            }
          ];
        }).config;
      diskUsageScript = pkgs.writeShellApplication {
        name = "disk-usage-under-test";
        runtimeInputs = [ pkgs.coreutils ];
        text = diskUsageTestCfg.systemd.services.disk-usage.script;
      };
      bitmagnetTestCfg =
        (self.nixosConfigurations.yifuwuqi.extendModules {
          modules = [
            {
              # Override host containerVolumesDir so bitmagnet-prune stat target lives in sandbox /tmp.
              yi.services.arr.containerVolumesDir = lib.mkForce "/tmp/bm-test";
            }
          ];
        }).config;
      noReadarrTargets = builtins.head yifuwuqiNoReadarrCfg.systemd.services.arr-reconcile.restartTriggers;
    in
    {
      checks = {
        # mk-passwd's target lookup against stubs; a lookup regression (shfmt
        # once rewrote the loop into a one-element array) breaks here first.
        mk-passwd = import ./mk-passwd.nix { inherit pkgs lib; };

        nix-unit-tests =
          if nixUnitFailures != [ ] then
            throw "nix-unit-tests failed: ${builtins.toJSON nixUnitFailures}"
          else
            pkgs.runCommand "check-nix-unit-tests" { } ''
              touch "$out"
            '';

        # Parse and schema-check rendered slskd.yml, soularr.ini,
        # gluetun-auth.toml, and Recyclarr YAML/CF/language-override artifacts.
        arr-config-syntax =
          pkgs.runCommand "check-arr-config-syntax"
            {
              # Preserve store references extracted via builtins.match (which drops context).
              RECYCLARR_PRESTART = recyclarrPreStartFile;
            }
            ''
              ${lib.getExe pyCheck} - \
                ${slskdYaml} \
                ${soularrIni} \
                ${gluetunAuthFile} \
                ${recyclarrYaml} \
                ${recyclarrSettingsFile} \
                ${ptBrFile} \
                ${lib.getExe pkgs.jq} <<'PY'
              import configparser, json, re, subprocess, sys, tomllib, yaml

              (
                  slskd_path,
                  soularr_path,
                  gluetun_path,
                  recyclarr_path,
                  recyclarr_settings_path,
                  ptbr_path,
                  jq_bin,
              ) = sys.argv[1:8]

              with open(slskd_path, "r", encoding="utf-8") as f:
                  slskd = yaml.safe_load(f)
              assert isinstance(slskd, dict), "slskd.yml must parse to a mapping"
              assert "integration" not in slskd, "obsolete singular 'integration' key"
              assert slskd["remote_file_management"] is True
              assert slskd["flags"]["no_version_check"] is True

              dirs = slskd["directories"]
              assert dirs["downloads"] == "/downloads"
              assert dirs["incomplete"].startswith(dirs["downloads"] + "/"), (
                  f"incomplete {dirs['incomplete']} must live under {dirs['downloads']}"
              )

              shares = slskd["shares"]
              assert shares["directories"] == ["[Music]/music"]
              assert len(shares["filters"]) > 0
              for pattern in shares["filters"]:
                  re.compile(pattern)
              assert any(re.search(pattern, "album.nfo", re.IGNORECASE) for pattern in shares["filters"])
              assert shares["cache"]["storage_mode"] in ("memory", "disk")
              assert shares["cache"]["retention"] >= 60

              ret = slskd["retention"]
              assert ret["search"] >= 5
              assert ret["logs"] >= 2
              assert ret["files"]["incomplete"] >= 30
              assert "complete" not in ret["files"]
              for direction in ("download", "upload"):
                  for key in ("succeeded", "errored", "cancelled"):
                      assert ret["transfers"][direction][key] >= 5

              assert slskd["web"]["https"]["disabled"] is True
              vpn = slskd["integrations"]["vpn"]
              assert vpn["enabled"] is True
              assert vpn["port_forwarding"] is True
              assert vpn["polling_interval"] >= 500
              assert vpn["gluetun"]["url"] == "http://127.0.0.1:8000"
              assert 500 <= vpn["gluetun"]["timeout"] <= 10000

              # Match soularr.py's EnvInterpolation(ExtendedInterpolation).
              parser = configparser.ConfigParser(interpolation=configparser.ExtendedInterpolation())
              with open(soularr_path, "r", encoding="utf-8") as f:
                  parser.read_file(f)
              assert parser["Lidarr"]["download_dir"] == parser["Slskd"]["download_dir"]
              assert parser.getint("Slskd", "request_timeout") > 0
              assert parser.getboolean("Search Settings", "album_prepend_artist") is True
              assert parser.getfloat("Search Settings", "search_retry_wait_hours") > 0
              assert parser.getboolean("Search Settings", "ignore_failed_users") is True
              assert parser.getfloat("Search Settings", "failed_user_ignore_hours") > 0

              with open(gluetun_path, "rb") as f:
                  gluetun = tomllib.load(f)
              roles = gluetun.get("roles", [])
              assert len(roles) == 1, f"expected single least-privilege role, got {roles}"
              assert roles[0]["auth"] == "none"
              assert roles[0]["routes"] == ["GET /v1/publicip/ip", "GET /v1/portforward"]

              with open(recyclarr_path, "r", encoding="utf-8") as f:
                  recyclarr = yaml.safe_load(f)
              with open(recyclarr_settings_path, "r", encoding="utf-8") as f:
                  recyclarr_settings = yaml.safe_load(f)
              with open(ptbr_path, "r", encoding="utf-8") as f:
                  ptbr = json.load(f)

              ptbr_id = ptbr["trash_id"]
              assert ptbr["trash_scores"]["default"] == 50
              specs = ptbr["specifications"]
              assert len(specs) == 1 and specs[0]["implementation"] == "ReleaseTitleSpecification"
              pattern = re.compile(specs[0]["fields"]["value"])
              for match_title in (
                  "Matrix (1999) 1080p Dublado",
                  "Movie Dual-Áudio 2160p",
                  "Show.DUALÁUDIO.1080p",
                  "Film_DUBLADO_WEB",
                  "Series PT-BR 1080p",
                  "Series pt_br WEB-DL",
              ):
                  assert pattern.search(match_title), f"pt-BR regex missed {match_title!r}"
              for skip_title in ("DualPixel.1080p", "Dubstep.Mix", "DualCore.2020", "Adapter.720p"):
                  assert not pattern.search(skip_title), f"pt-BR regex false-matched {skip_title!r}"

              providers = {p["name"]: p for p in recyclarr_settings["resource_providers"]}
              assert providers["ptbr-radarr"]["type"] == "custom-formats"
              assert providers["ptbr-sonarr"]["type"] == "custom-formats"
              assert providers["radarr-any-language"]["type"] == "trash-guides"

              for section, inst_key in (("radarr", "radarr-main"), ("sonarr", "sonarr-main")):
                  inst = recyclarr[section][inst_key]
                  assert inst["base_url"].startswith("http://127.0.0.1:")
                  assert inst["api_key"]["_secret"].startswith("/run/secrets/arr/")
                  assert inst["delete_old_custom_formats"] is True
                  assert inst["media_management"]["propers_and_repacks"] == "do_not_prefer"
                  cf_ids = [tid for cf in inst["custom_formats"] for tid in cf.get("trash_ids", [])]
                  assert ptbr_id in cf_ids, f"{section} missing {ptbr_id}"

              sample_profile = json.dumps({
                  "trash_id": "sample-id",
                  "name": "UHD Bluray + WEB",
                  "language": "Original",
                  "items": [{"name": "Bluray-2160p", "allowed": True}],
              })
              rewritten = json.loads(
                  subprocess.check_output([jq_bin, '.language = "Any"'], input=sample_profile, text=True)
              )
              assert rewritten["language"] == "Any"
              assert rewritten["trash_id"] == "sample-id"
              assert rewritten["items"] == [{"name": "Bluray-2160p", "allowed": True}]
              PY
              touch "$out"
            '';

        arr-readarr-disabled =
          assert !yifuwuqiNoReadarrCfg.services.readarr.enable;
          assert !(yifuwuqiNoReadarrCfg.sops.secrets ? "arr/readarr_api_key");
          assert lib.any (l: l.name == "Books") yifuwuqiNoReadarrCfg.yi.services.jellyfin.libraries;
          pkgs.runCommand "check-arr-readarr-disabled" { } ''
            ${lib.getExe pyCheck} - \
              ${noReadarrTargets} \
              ${yifuwuqiNoReadarrCfg.yi.services.arr.cliPackage}/bin/media-audit <<'PY'
            import json, pathlib, re, sys

            targets = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
            assert sorted(targets["apps"]) == ["lidarr", "radarr", "sonarr"], targets["apps"]

            wrapper = pathlib.Path(sys.argv[2]).read_text(encoding="utf-8")
            matched = re.search(r"/nix/store/[^'\"\s]+-arr-media-cli-config\.json", wrapper)
            assert matched is not None, wrapper
            cli_cfg = json.loads(pathlib.Path(matched.group(0)).read_text(encoding="utf-8"))
            assert sorted(cli_cfg["apps"]) == ["lidarr", "radarr", "sonarr"], cli_cfg["apps"]
            books = next((l for l in cli_cfg["libraries"] if l["name"] == "books"), None)
            assert books is not None and "app" not in books, books
            PY
            touch "$out"
          '';

        arr-disk-usage = pkgs.runCommand "check-arr-disk-usage" { } ''
          trap 'chmod -R u+rwx /tmp/du-test 2>/dev/null || true' EXIT
          mkdir -p /tmp/du-test/data /tmp/du-test/system
          textdir=$(mktemp -d)
          ${lib.getExe pyCheck} -c '
          import pathlib
          pathlib.Path("/tmp/du-test/data/shared.bin").write_bytes(b"A" * 1048576)
          '
          ln /tmp/du-test/data/shared.bin /tmp/du-test/system/shared.bin
          truncate -s 10485760 /tmp/du-test/data/sparse.bin

          # 1. Missing configured directory sets node_disk_scan_success 0 while keeping valid metrics.
          ${lib.getExe diskUsageScript} "$textdir"
          grep -q '^node_disk_scan_success 0$' "$textdir/disk-usage.prom"
          grep -q 'node_disk_path_bytes{path="/tmp/du-test/data",kind="data"}' "$textdir/disk-usage.prom"
          grep -q 'node_disk_path_bytes{path="/tmp/du-test/system",kind="system"}' "$textdir/disk-usage.prom"

          # 2. All dirs present: sparse 10M counts physical blocks (<10M), cross-dir hardlink counts in both.
          mkdir -p /tmp/du-test/missing
          ${lib.getExe diskUsageScript} "$textdir"
          grep -q '^node_disk_scan_success 1$' "$textdir/disk-usage.prom"
          ${lib.getExe pyCheck} - "$textdir/disk-usage.prom" <<'PY'
          import pathlib, re, sys
          prom = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
          def metric(path, kind):
              m = re.search(rf'node_disk_path_bytes\{{path="{path}",kind="{kind}"\}} (\d+)', prom)
              assert m is not None, prom
              return int(m.group(1))
          data_bytes = metric("/tmp/du-test/data", "data")
          sys_bytes = metric("/tmp/du-test/system", "system")
          assert 1048576 <= data_bytes < 10485760, data_bytes
          assert sys_bytes >= 1048576, sys_bytes
          PY

          # 3. Unreadable subdir causes du to exit 1 and fail scan closed.
          mkdir -p /tmp/du-test/system/locked
          chmod 000 /tmp/du-test/system/locked
          ${lib.getExe diskUsageScript} "$textdir"
          grep -q '^node_disk_scan_success 0$' "$textdir/disk-usage.prom"
          chmod 755 /tmp/du-test/system/locked
          touch "$out"
        '';

        arr-bitmagnet-prune =
          pkgs.runCommand "check-arr-bitmagnet-prune"
            {
              nativeBuildInputs = [
                pkgs.postgresql_18
                pkgs.stdenv.cc
              ];
            }
            ''
              prune_bin=${bitmagnetTestCfg.systemd.services.bitmagnet-prune.serviceConfig.ExecStart}
              work=$(mktemp -d)
              sockdir="$work/sock"
              pgdata="$work/pgdata"
              state="$work/state"
              mkdir -p /tmp/bm-test/bitmagnet/pgdata "$sockdir" "$state" "$pgdata"

              cat >"$work/lowspace.c" <<'C'
              #define _GNU_SOURCE
              #include <dlfcn.h>
              #include <string.h>
              #include <sys/statfs.h>
              #include <sys/statvfs.h>

              static int matches(const char *path) {
                return path != NULL && strstr(path, "/tmp/bm-test/bitmagnet/pgdata") != NULL;
              }

              int statfs(const char *path, struct statfs *buf) {
                int (*real_fn)(const char *, struct statfs *) = dlsym(RTLD_NEXT, "statfs");
                int rc = real_fn(path, buf);
                if (rc == 0 && matches(path)) {
                  buf->f_bavail = 1;
                  buf->f_bfree = 1;
                  buf->f_bsize = 4096;
                }
                return rc;
              }

              int statfs64(const char *path, struct statfs64 *buf) {
                int (*real_fn)(const char *, struct statfs64 *) = dlsym(RTLD_NEXT, "statfs64");
                int rc = real_fn(path, buf);
                if (rc == 0 && matches(path)) {
                  buf->f_bavail = 1;
                  buf->f_bfree = 1;
                  buf->f_bsize = 4096;
                }
                return rc;
              }

              int statvfs(const char *path, struct statvfs *buf) {
                int (*real_fn)(const char *, struct statvfs *) = dlsym(RTLD_NEXT, "statvfs");
                int rc = real_fn(path, buf);
                if (rc == 0 && matches(path)) {
                  buf->f_bavail = 1;
                  buf->f_bfree = 1;
                  buf->f_bsize = 4096;
                  buf->f_frsize = 4096;
                }
                return rc;
              }

              int statvfs64(const char *path, struct statvfs64 *buf) {
                int (*real_fn)(const char *, struct statvfs64 *) = dlsym(RTLD_NEXT, "statvfs64");
                int rc = real_fn(path, buf);
                if (rc == 0 && matches(path)) {
                  buf->f_bavail = 1;
                  buf->f_bfree = 1;
                  buf->f_bsize = 4096;
                  buf->f_frsize = 4096;
                }
                return rc;
              }
              C
              cc -shared -fPIC -O2 "$work/lowspace.c" -o "$work/lowspace.so" -ldl

              # 1. Missing socket exits non-zero.
              if BITMAGNET_PG_SOCKET="$work/absent" STATE_DIRECTORY="$state" "$prune_bin" 2>"$work/err1"; then
                echo "expected missing-socket failure" >&2
                exit 1
              fi
              grep -q 'Database unavailable' "$work/err1"

              # Start real ephemeral PostgreSQL 18 for SQL/lock/space/metric checks.
              initdb -D "$pgdata" -U postgres --auth=trust >/dev/null
              pg_ctl -D "$pgdata" -o "-k $sockdir -c listen_addresses=" -w start >/dev/null
              trap 'pg_ctl -D "$pgdata" -m immediate stop >/dev/null 2>&1 || true' EXIT
              createdb -h "$sockdir" -U postgres bitmagnet

              psql -h "$sockdir" -U postgres -d bitmagnet -v ON_ERROR_STOP=1 <<'SQL'
              CREATE TABLE queue_jobs (status text, created_at timestamptz);
              CREATE TABLE torrents (info_hash text PRIMARY KEY, created_at timestamptz);
              CREATE TABLE torrent_contents (info_hash text, content_type text);
              INSERT INTO queue_jobs VALUES
                ('processed', now() - interval '2 days'),
                ('pending', now() - interval '2 days');
              INSERT INTO torrents VALUES
                ('t1', now() - interval '30 days'),
                ('t2', now() - interval '29 days'),
                ('t3', now() - interval '28 days'),
                ('t4', now() - interval '27 days'),
                ('orphan', now() - interval '20 days');
              INSERT INTO torrent_contents VALUES
                ('t1', 'video'),
                ('t2', 'video'),
                ('t3', 'video'),
                ('t4', 'video');
              SQL

              # 2. Low free space aborts before any SQL deletion or state write.
              if LD_PRELOAD="$work/lowspace.so" BITMAGNET_PG_SOCKET="$sockdir" STATE_DIRECTORY="$state" "$prune_bin" 2>"$work/err2"; then
                echo "expected low-space failure" >&2
                exit 1
              fi
              grep -q 'Insufficient free space for safe compaction' "$work/err2"
              test "$(psql -h "$sockdir" -U postgres -d bitmagnet -tAc 'SELECT count(*) FROM torrents')" = "5"
              test ! -e "$state/size"

              # 3. Lock contention hits lock_timeout and exits non-zero cleanly.
              psql -h "$sockdir" -U postgres -d bitmagnet -c "BEGIN; LOCK TABLE torrents IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(7);" >/dev/null &
              locker_pid=$!
              sleep 1
              if BITMAGNET_PG_SOCKET="$sockdir" BITMAGNET_MAX_DB_BYTES=1 STATE_DIRECTORY="$state" "$prune_bin" 2>"$work/err3"; then
                wait "$locker_pid" || true
                echo "expected lock-timeout failure" >&2
                exit 1
              fi
              wait "$locker_pid"

              # 4. Persistent excess runs 3 eviction rounds without emptying torrents, records size, exits 1.
              if BITMAGNET_PG_SOCKET="$sockdir" BITMAGNET_MAX_DB_BYTES=1 STATE_DIRECTORY="$state" "$prune_bin" 2>"$work/err4"; then
                echo "expected persistent-excess exit 1" >&2
                exit 1
              fi
              grep -q 'Maintenance target still exceeded' "$work/err4"
              grep -qE '^arr_bitmagnet_database_bytes [0-9]+$' "$state/size"
              remaining=$(psql -h "$sockdir" -U postgres -d bitmagnet -tAc 'SELECT count(*) FROM torrents')
              test "$remaining" -ge 1

              # 5. Healthy run below cap succeeds with exit 0 and updates metric.
              BITMAGNET_PG_SOCKET="$sockdir" BITMAGNET_MAX_DB_BYTES=1000000000 STATE_DIRECTORY="$state" "$prune_bin"
              grep -qE '^arr_bitmagnet_database_bytes [0-9]+$' "$state/size"
              touch "$out"
            '';

        prometheus-workload-rules =
          pkgs.runCommand "check-prometheus-workload-rules"
            {
              nativeBuildInputs = [ pkgs.prometheus.cli ];
            }
            ''
              promtool check rules ${../../../modules/services/observe/monitoring/rules/workloads.yml}
              work=$(mktemp -d)
              cp ${../../../modules/services/observe/monitoring/rules/workloads.yml} "$work/workloads.yml"
              cat >"$work/test.yml" <<'YAML'
              rule_files:
                - workloads.yml
              evaluation_interval: 5m
              tests:
                - interval: 5m
                  input_series:
                    - series: 'node_disk_scan_success{host="yifuwuqi"}'
                      values: '0x12'
                    - series: 'node_disk_scan_timestamp_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_audit_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_drift_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_catalog_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_drift_changes{host="yifuwuqi"}'
                      values: '1x12'
                    - series: 'node_systemd_unit_state{host="yifuwuqi",name="arr-reconcile.service",state="failed"}'
                      values: '1x3'
                  alert_rule_test:
                    - eval_time: 10m
                      alertname: ArrMaintenanceFailed
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            name: arr-reconcile.service
                            severity: warning
                            state: failed
                          exp_annotations:
                            summary: 'arr-reconcile.service failed on yifuwuqi'
                    - eval_time: 35m
                      alertname: ArrInventoryIncomplete
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            severity: warning
                          exp_annotations:
                            summary: 'Arr inventory or maintenance data is incomplete or stale'
                    - eval_time: 50m
                      alertname: ArrPersistentDrift
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            severity: warning
                          exp_annotations:
                            summary: 'Arr health or configuration needs review on yifuwuqi'
                - interval: 5m
                  input_series:
                    - series: 'node_disk_scan_success{host="yifuwuqi"}'
                      values: '1x12'
                    - series: 'node_disk_scan_timestamp_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_audit_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_drift_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_catalog_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                  alert_rule_test:
                    - eval_time: 35m
                      alertname: ArrInventoryIncomplete
                      exp_alerts: []
                - interval: 5m
                  input_series:
                    - series: 'node_disk_scan_success{host="yifuwuqi"}'
                      values: '1x12'
                    - series: 'node_disk_scan_timestamp_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_audit_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                    - series: 'arr_drift_last_success_seconds{host="yifuwuqi"}'
                      values: '0+300x12'
                  alert_rule_test:
                    - eval_time: 35m
                      alertname: ArrInventoryIncomplete
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            severity: warning
                          exp_annotations:
                            summary: 'Arr inventory or maintenance data is incomplete or stale'
              YAML
              promtool test rules "$work/test.yml"
              touch "$out"
            '';

        prometheus-ai-rules =
          let
            aiRuleFile = import ../../../modules/services/observe/monitoring/rules/ai.nix {
              inherit lib pkgs;
              inherit (addresses.monitoring) aiUnits;
            };
          in
          assert lib.elem aiRuleFile yifuwuqiCfg.services.prometheus.ruleFiles;
          pkgs.runCommand "check-prometheus-ai-rules"
            {
              nativeBuildInputs = [ pkgs.prometheus.cli ];
            }
            ''
              promtool check rules ${aiRuleFile}
              work=$(mktemp -d)
              cp ${aiRuleFile} "$work/ai.yml"
              cat >"$work/test.yml" <<'YAML'
              rule_files:
                - ai.yml
              evaluation_interval: 1m
              tests:
                - interval: 1m
                  input_series:
                    - series: 'node_systemd_unit_state{host="yifuwuqi",name="llama-cpp.service",state="failed"}'
                      values: '1x10'
                    - series: 'node_systemd_unit_state{host="yitaishi",name="sd-cpp.service",state="failed"}'
                      values: '1x10'
                    - series: 'systemd_service_restart_total{host="yifuwuqi",name="sillytavern.service"}'
                      values: '0 0 1 1 2 2 2 2 2 2'
                    - series: 'llamacpp:requests_deferred{job="llama-cpp",host="yifuwuqi",model="qwen3.5-9b"}'
                      values: '1x20'
                  alert_rule_test:
                    - eval_time: 4m
                      alertname: AiUnitFailed
                      exp_alerts: []
                    - eval_time: 6m
                      alertname: AiUnitFailed
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            name: llama-cpp.service
                            severity: warning
                            state: failed
                          exp_annotations:
                            summary: 'llama-cpp.service failed on yifuwuqi'
                        - exp_labels:
                            host: yitaishi
                            name: sd-cpp.service
                            severity: warning
                            state: failed
                          exp_annotations:
                            summary: 'sd-cpp.service failed on yitaishi'
                    - eval_time: 6m
                      alertname: AiServiceRestartLoop
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            name: sillytavern.service
                            severity: warning
                          exp_annotations:
                            summary: 'sillytavern.service is restarting repeatedly on yifuwuqi'
                    - eval_time: 14m
                      alertname: LlamaQueueBacklog
                      exp_alerts: []
                    - eval_time: 16m
                      alertname: LlamaQueueBacklog
                      exp_alerts:
                        - exp_labels:
                            host: yifuwuqi
                            job: llama-cpp
                            model: qwen3.5-9b
                            severity: warning
                          exp_annotations:
                            summary: 'Requests queued in loaded model qwen3.5-9b on yifuwuqi'
                - interval: 1m
                  input_series:
                    - series: 'node_systemd_unit_state{host="yifuwuqi",name="llama-cpp.service",state="failed"}'
                      values: '0x20'
                    - series: 'node_systemd_unit_state{host="yifuwuqi",name="unrelated.service",state="failed"}'
                      values: '1x20'
                    - series: 'node_systemd_unit_state{host="yifuwuqi",name="sd-cpp.service",state="failed"}'
                      values: '1x20'
                    - series: 'node_systemd_unit_state{host="yitaishi",name="sillytavern.service",state="failed"}'
                      values: '1x20'
                    - series: 'node_systemd_unit_state{host="yitaishi",name="llama-cpp.service",state="failed"}'
                      values: '0 0 0 _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _'
                    - series: 'up{host="yitaishi",job="node-workstation"}'
                      values: '1 1 1 0x17'
                    - series: 'up{host="yifuwuqi",job="llama-cpp",model="starry-ocean-12b-uncensored"}'
                      values: '0x20'
                    - series: 'up{host="yitaishi",job="llama-cpp",model="qwen4-35b-a3b"}'
                      values: '0x20'
                    - series: 'systemd_service_restart_total{host="yifuwuqi",name="opencode.service"}'
                      values: '0 0 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1'
                    - series: 'systemd_service_restart_total{host="yifuwuqi",name="unrelated.service"}'
                      values: '0 1 2 3 3 3 3 3 3 3 3 3 3 3 3 3 3 3 3 3'
                    - series: 'systemd_service_restart_total{host="yitaishi",name="llama-cpp.service"}'
                      values: '0 1 2 3 3 3 3 3 3 3 3 3 3 3 3 3 3 3 3 3'
                    - series: 'llamacpp:requests_deferred{job="llama-cpp",host="yifuwuqi",model="qwen3.5-9b"}'
                      values: '0x20'
                  alert_rule_test:
                    - eval_time: 16m
                      alertname: AiUnitFailed
                      exp_alerts: []
                    - eval_time: 16m
                      alertname: AiServiceRestartLoop
                      exp_alerts: []
                    - eval_time: 16m
                      alertname: LlamaQueueBacklog
                      exp_alerts: []
              YAML
              promtool test rules "$work/test.yml"
              touch "$out"
            '';
      };
    };
}
