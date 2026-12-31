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
      };
    };
}
