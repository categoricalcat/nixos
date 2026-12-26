{ lib, ... }:

let
  schema = import ./schema.nix { inherit lib; };
  shellCommands = import ./shell-commands.nix { inherit lib; };
  scrolling = import ./scrolling.nix {
    inherit lib;
    inherit (schema) bindings;
  };
  umbriel = import ./umbriel.nix {
    inherit lib;
    inherit shellCommands scrolling;
  };
  gnome = import ./gnome.nix { inherit lib; };
in
{
  inherit (schema) bindings;
  inherit (umbriel) getUmbrielBinds;
  inherit (gnome) toGnomeKey;
  inherit shellCommands;
}
