{
  lib,
  config,
  pkgs,
  inputs,
  ...
}:

{
  imports = [
    inputs.umbriel.nixosModules.default
  ];

  config = lib.mkIf (config.desktop.environment == "umbriel") {
    programs.umbriel = {
      enable = true;
      # Umbriel has no native hover-focus delay (only hover_raise_delay_ms); patch adds a 500 ms hover-focus delay.
      package = inputs.umbriel.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ../../packages/umbriel-focus-delay.patch ];
      });
    };

    home-manager.users.yi.imports = [
      ../../users/programs/umbriel.nix
    ];
  };
}
