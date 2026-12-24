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

    # accept-flake-config = false still prompts per unset (name, value);
    # only saved verdicts skip the prompt. n then n does not persist: Nix
    # writes trusted-settings.json only if the second answer is y.
    # Pre-deny pinned inputs and unpinned `nix run github:…` wrapper flakes.
    # A regular file, not a store link: Nix saves a new verdict by writing
    # through this path and aborts on a read-only target.
    # Merge so a later saved deny is not wiped on the next activation.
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
        denyNixConfig = cfg: lib.mapAttrs (_: v: { ${render v} = false; }) cfg;
        pinnedNixConfigs = map (
          src:
          lib.optionalAttrs (builtins.pathExists "${src}/flake.nix") (
            (import "${src}/flake.nix").nixConfig or { }
          )
        ) (lib.attrValues (lib.filterAttrs (_: v: v ? outputs) (removeAttrs inputs [ "self" ])));
        # The nxd-agent wrapper runs this flake; it is not a flake input.
        # Other wrapper flakes currently have no nixConfig.
        unpinnedWrapperNixConfigs = [
          {
            # github:numtide/llm-agents.nix (nxd-agent)
            allow-import-from-derivation = false;
            extra-substituters = [ "https://cache.numtide.com" ];
            extra-trusted-public-keys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
          }
        ];
        trustedSettings = pkgs.writeText "trusted-settings.json" (
          builtins.toJSON (
            lib.zipAttrsWith (_: lib.mergeAttrsList) (
              map denyNixConfig (pinnedNixConfigs ++ unpinnedWrapperNixConfigs)
            )
          )
        );
        dest = "${config.xdg.dataHome}/nix/trusted-settings.json";
      in
      lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        run ${
          pkgs.writeShellApplication {
            name = "deny-flake-config";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.jq
            ];
            text = ''
              dest=${lib.escapeShellArg dest}
              generated=${trustedSettings}
              mkdir -p "$(dirname "$dest")"
              if [[ -f "$dest" && ! -L "$dest" ]]; then
                tmp="$(mktemp)"
                jq -s '.[0] * .[1]' "$dest" "$generated" >"$tmp"
                install -m 0644 "$tmp" "$dest"
                rm -f "$tmp"
              else
                install -D -m 0644 "$generated" "$dest"
              fi
            '';
          }
        }/bin/deny-flake-config
      '';
  };
}
