# RTK rewrites agent shell commands into token-compact `rtk …` forms. Each
# agent's hook and awareness text mirror what `rtk init -g` writes, sourced
# from the packaged release so they track `pkgs.rtk`. OpenCode's plugin lives
# in users/programs/opencode.nix next to the deny list it has to respect.
{ pkgs, ... }:
let
  json = pkgs.formats.json { };
  awareness = "${pkgs.rtk.src}/hooks/rtk-awareness.md";
in
{
  home = {
    packages = [ pkgs.rtk ];

    file = {
      ".claude/RTK.md".source = awareness;

      ".cursor/hooks.json".source = json.generate "cursor-hooks.json" {
        version = 1;
        hooks.preToolUse = [
          {
            command = "rtk hook cursor";
            matcher = "Shell";
          }
        ];
      };

      ".gemini/config/plugins/rtk/plugin.json".source = json.generate "antigravity-rtk-plugin.json" {
        name = "rtk";
        version = "1.0.0";
        description = "Antigravity plugin for transparent command rewriting and token optimization using rtk";
      };
      ".gemini/config/plugins/rtk/hooks.json".source = json.generate "antigravity-rtk-hooks.json" {
        rtk-rewrite = {
          enabled = true;
          PreToolUse = [
            {
              matcher = "run_command";
              hooks = [
                {
                  type = "command";
                  command = "rtk hook antigravity";
                  timeout = 10;
                }
              ];
            }
          ];
        };
      };
      ".gemini/config/plugins/rtk/rules/AGENTS.md".source = awareness;
    };
  };

  programs.claude-code = {
    enable = true;
    package = null;
    context = "@RTK.md\n";
    settings.hooks.PreToolUse = [
      {
        matcher = "Bash";
        hooks = [
          {
            type = "command";
            command = "rtk hook claude";
          }
        ];
      }
    ];
  };
}
