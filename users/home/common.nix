{
  pkgs,
  lib,
  config,
  inputs,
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

    # accept-flake-config = false still prompts per top-level nixConfig entry;
    # only saved (name, value) verdicts skip the prompt. Pre-deny every pinned
    # input's nixConfig, which `nix run <input>#…` hits via nix.registry.
    # A regular file, not a store link: Nix saves a new verdict by writing
    # through this path and aborts on a read-only target.
    activation.denyPinnedFlakeConfig =
      let
        # Must match Nix's own rendering or the saved verdict never matches.
        render =
          v:
          if lib.isBool v then
            lib.boolToString v
          else if lib.isList v then
            lib.concatStringsSep " " v
          else
            toString v;
        trustedSettings = pkgs.writeText "trusted-settings.json" (
          builtins.toJSON (
            lib.zipAttrsWith (_: lib.mergeAttrsList) (
              map (
                src:
                lib.mapAttrs (_: v: { ${render v} = false; }) (
                  lib.optionalAttrs (builtins.pathExists "${src}/flake.nix") (
                    (import "${src}/flake.nix").nixConfig or { }
                  )
                )
              ) (lib.attrValues (removeAttrs inputs [ "self" ]))
            )
          )
        );
      in
      lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        run install -D -m 0644 ${trustedSettings} "${config.xdg.dataHome}/nix/trusted-settings.json"
      '';
  };
}
