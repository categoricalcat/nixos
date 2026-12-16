{
  pkgs,
  lib,
  config,
  ...
}:
let
  inherit (config.host) vr;
in
{
  imports = [
    ./shell.nix
    ../../packages/ai-policies/home.nix
    ./mcp.nix
    ./rtk.nix
    ../programs/git.nix
    ../programs/neovim.nix
    ../programs/ssh
    ../programs/vscode-theme.nix
    ../programs/khal.nix
  ];

  home = {
    packages = with pkgs; [
      npm-check-updates
    ];

    file = lib.mkIf vr {
      ".config/openxr/1/active_runtime.json".text = ''
        {
          "file_format_version": "1.0.0",
          "runtime": {
            "VALVE_runtime_is_steamvr": true,
            "library_path": "${config.home.homeDirectory}/.local/share/Steam/steamapps/common/SteamVR/bin/linux64/vrclient.so",
            "name": "SteamVR"
          }
        }
      '';
    };

    activation.realizeSshConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      run install -d -m 0700 "$HOME/.ssh"
      if [ -L "$HOME/.ssh/config" ]; then
        src="$(readlink -f "$HOME/.ssh/config")"
        run rm -f "$HOME/.ssh/config"
        run install -m 0600 "$src" "$HOME/.ssh/config"
      fi
    '';
  };
}
