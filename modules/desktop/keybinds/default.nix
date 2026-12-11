{ lib, ... }:

let
  schema = import ./schema.nix { inherit lib; };
  shellCommands = import ./shell-commands.nix { inherit lib; };
  scrolling = import ./scrolling.nix {
    inherit lib;
    inherit (schema) bindings;
  };
  mango = import ./mango.nix {
    inherit lib;
    inherit (schema) bindings;
    inherit shellCommands;
  };
  niri = import ./niri.nix {
    inherit lib;
    inherit shellCommands scrolling;
  };
  umbriel = import ./umbriel.nix {
    inherit lib;
    inherit shellCommands scrolling;
  };
  gnome = import ./gnome.nix { inherit lib; };
in
{
  inherit (schema) bindings;
  inherit (mango) generateMangoConfig;
  inherit (scrolling) toNiriKey;
  inherit (niri) getNiriBinds generateDmsBindsKdl;
  inherit (umbriel) getUmbrielBinds;
  inherit (gnome) toGnomeKey;
  inherit shellCommands;
}
