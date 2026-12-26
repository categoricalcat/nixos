# RTK rewrites agent shell commands into token-compact `rtk …` forms. Each
# agent's hook and awareness text mirror what `rtk init -g` writes, sourced
# from the packaged release so they track `pkgs.rtk`. OpenCode's plugin lives
# next to the deny list it has to respect.
{ lib, pkgs, ... }:
let
  json = pkgs.formats.json { };
  awareness = "${pkgs.rtk.src}/hooks/rtk-awareness.md";

  # Grok, Claude Code and Codex take the same PreToolUse matcher group.
  bashHook = hook: [
    {
      matcher = "Bash";
      hooks = [ ({ type = "command"; } // hook) ];
    }
  ];
in
{
  home = {
    packages = [ pkgs.rtk ];

    file = {
      ".claude/RTK.md".source = awareness;
      ".codex/RTK.md".source = awareness;
      ".grok/RTK.md".source = awareness;

      # Grok reads matcher groups here. Cursor's own hooks.json entries stay
      # behind cursor_hook_entries and a non-symlink path.
      ".grok/hooks/rtk.json".source = json.generate "grok-rtk-hooks.json" {
        hooks.PreToolUse = bashHook {
          command = "rtk hook claude";
          timeout = 10;
        };
      };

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

    # Grok refuses a symlinked ~/.cursor/hooks.json, while Home Manager links it.
    activation.realizeCursorHooks = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      hook="$HOME/.cursor/hooks.json"
      if [ -L "$hook" ]; then
        src="$(readlink -f "$hook")"
        run rm -f "$hook"
        run install -m 0644 "$src" "$hook"
      fi
    '';
  };

  programs = {
    claude-code = {
      enable = true;
      package = null;
      context = "@RTK.md\n";
      settings.hooks.PreToolUse = bashHook { command = "rtk hook claude"; };
    };

    codex = {
      enable = true;
      mutableSettings = true;
      hooks.PreToolUse = bashHook { command = "rtk hook codex"; };
    };
  };
}
