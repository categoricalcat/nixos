{
  pkgs,
  inputs,
  antigravityCli,
  antigravityHub,
  antigravityIde,
}:
let
  # Devshell PATH and flake packages. Launchers stay out: they re-enter `nxd`
  # and would shadow these inside the shell. Every `nxd-*` tool gets a launcher.
  tools = {
    lock-to-changelog = pkgs.writeShellScriptBin "lock-to-changelog" (
      builtins.readFile ../nix/scripts/lock-to-changelog.sh
    );

    # Antigravity packages come from inputs.antigravity (Hy4ri/antigravity-flake).
    nxd-agy = pkgs.writeShellScriptBin "nxd-agy" ''
      exec ${pkgs.lib.getExe antigravityCli} "$@"
    '';

    nxd-agent = pkgs.writeShellScriptBin "nxd-agent" ''
      exec nix run github:numtide/llm-agents.nix#grok -- "$@"
    '';

    nxd-opencode = pkgs.writeShellScriptBin "nxd-opencode" ''
      exec nix run github:anomalyco/opencode#opencode -- "$@"
    '';

    nxd-cursor = pkgs.writeShellScriptBin "nxd-cursor" ''
      exec nix run github:jacopone/code-cursor-nix#cursor -- "$@"
    '';

    nxd-antigravity = pkgs.writeShellScriptBin "nxd-antigravity" ''
      exec ${pkgs.lib.getExe antigravityIde} "$@"
    '';

    nxd-antigravity-app = pkgs.writeShellApplication {
      name = "nxd-antigravity-app";
      text = ''
        exec ${pkgs.lib.getExe antigravityHub} "$@"
      '';
    };

    nxd-commit-diff = pkgs.writeShellScriptBin "nxd-commit-diff" (
      builtins.readFile ../nix/scripts/nxd-commit-diff.sh
    );

    seenix = pkgs.callPackage ./seenix {
      site = inputs.seenix.packages.${pkgs.stdenv.hostPlatform.system}.site;
    };
  };
in
{
  inherit tools;

  # Host-only: `nix` is the host's Nix, so callers pass it in.
  launchers =
    { nix }:
    let
      nxd = pkgs.writeShellApplication {
        name = "nxd";
        text = ''
          if [[ $# -eq 0 || "''${1-}" == -* ]]; then
            if [[ -f flake.nix ]]; then
              set -- "." "$@"
            else
              set -- "github:categoricalcat/nixos/develop#nxd" "$@"
            fi
          fi

          exec ${pkgs.lib.escapeShellArg (pkgs.lib.getExe nix)} develop "$@"
        '';
      };

      # Re-enter `nxd` so these run the devshell binary of the same name.
      # NXD_INNER breaks the loop when that shell has no such binary.
      reenter =
        name:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [ nxd ];
          text = ''
            if [ -n "''${NXD_INNER:-}" ]; then
              echo "${name} is not in this nxd shell" >&2
              exit 1
            fi
            export NXD_INNER=1
            exec nxd -c ${name} "$@"
          '';
        };
    in
    {
      inherit nxd;
    }
    // pkgs.lib.mapAttrs (name: _: reenter name) (
      pkgs.lib.filterAttrs (name: _: pkgs.lib.hasPrefix "nxd-" name) tools
    );
}
