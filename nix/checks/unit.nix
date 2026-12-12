{ self, lib, ... }:
let
  addresses = import ../../modules/addresses.nix;
  parseIdentity = import ../../modules/virtualisation/container-identity.nix { inherit lib; };
  aiModels = import ../../modules/services/ai/models.nix { inherit lib; };
  generatedSources = builtins.fromJSON (builtins.readFile ../../nix/sources/generated.json);
  opencodeYifuwuqi = aiModels.opencodeModelsForHost "yifuwuqi";
  opencodeAgents =
    self.nixosConfigurations.yifuwuqi.config.home-manager.users.yi.programs.opencode.settings.agents;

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
        expr = opencodeYifuwuqi."ornith-1.5-9b-uncensored".limit.output;
        expected = 32768;
      };
      testOpencodeTextOutput = {
        expr = opencodeYifuwuqi."starry-ocean-12b-uncensored".limit.output;
        expected = 8192;
      };
      testImageWidth = {
        expr = (aiModels.imageModelsForHost "yitaishi").noobai.width;
        expected = 832;
      };
      testOpencodeOffloadAgents = {
        expr = {
          title = opencodeAgents.title.model;
          summary = opencodeAgents.summary.model;
          explore = {
            inherit (opencodeAgents.explore) model steps;
          };
          ornith = {
            inherit (opencodeAgents.ornith) mode model steps;
          };
          smaug = {
            inherit (opencodeAgents.smaug) mode model;
          };
          research = opencodeAgents.research.model;
          hasCompactionOverride = opencodeAgents ? compaction;
        };
        expected = {
          title = "local/ornith-1.5-9b-uncensored#fast";
          summary = "local/ornith-1.5-9b-uncensored#fast";
          explore = {
            model = "local/ornith-1.5-9b-uncensored";
            steps = 4;
          };
          ornith = {
            mode = "subagent";
            model = "local/ornith-1.5-9b-uncensored";
            steps = 4;
          };
          smaug = {
            mode = "subagent";
            model = "yitaishi/smaug-27b-uncensored";
          };
          research = "local/ornith-1.5-9b-uncensored#research";
          hasCompactionOverride = false;
        };
      };
      testGeneratedNoFetchTarball = {
        expr = !(lib.hasInfix "fetchTarball" (builtins.readFile ../../nix/sources/generated.nix));
        expected = true;
      };
      testGeneratedMatchesNvfetcherToml = {
        expr =
          lib.attrNames (fromTOML (builtins.readFile ../../nix/nvfetcher.toml))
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
            builtins.readFile ../../nix/ast-grep/rules/no-unmanaged-hashes.yml
          );
          ignoredPaths = lib.concatMap (
            line:
            let
              m = builtins.match "  - (.*)" line;
            in
            lib.optional (m != null) (builtins.head m)
          ) ruleLines;
          updatePkgsText = builtins.readFile ../../nix/update-pkgs.nix;
        in
        {
          expr =
            ignoredPaths != [ ]
            && lib.all (
              p:
              builtins.pathExists (../.. + "/${p}")
              && (
                p == "nix/sources/generated.nix" || lib.hasInfix (lib.removeSuffix "/default.nix" p) updatePkgsText
              )
            ) ignoredPaths;
          expected = true;
        };
      testImageModelHfLfsHashes =
        let
          hfLfs = builtins.fromJSON (builtins.readFile ../../nix/hf-lfs.json);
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
    }
    // import ./desktop.nix { inherit self lib; }
  );
in
{
  perSystem = { pkgs, ... }: {
    checks.nix-unit-tests =
      if nixUnitFailures != [ ] then
        throw "nix-unit-tests failed: ${builtins.toJSON nixUnitFailures}"
      else
        pkgs.runCommand "check-nix-unit-tests" { } ''
          touch "$out"
        '';
  };
}
