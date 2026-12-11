{
  lib,
  config,
  inputs,
  ...
}:

{
  imports = [
    inputs.umbriel.nixosModules.default
  ];

  config = lib.mkIf (config.desktop.environment == "umbriel") {
    programs.umbriel.enable = true;

    home-manager.users.yi.imports = [
      ../../users/programs/umbriel.nix
    ];
  };
}
