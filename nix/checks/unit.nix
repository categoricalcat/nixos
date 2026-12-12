{ self, lib, ... }:
let
  addresses = import ../../modules/addresses.nix;
  parseIdentity = import ../../modules/virtualisation/container-identity.nix { inherit lib; };
  aiModels = import ../../modules/services/ai/models.nix { inherit lib; };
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
