{ pkgs, lib, ... }:
let
  sources = pkgs.callPackage ../../nix/sources/generated.nix { };
  libraries = {
    chords.src = sources.free-midi-chords.src;
    drums-groove = {
      inherit (sources.drums-groove) src;
      root = "groove";
    };
    piano-maestro = {
      inherit (sources.piano-maestro) src;
      root = "maestro-v${sources.piano-maestro.version}";
    };
    songs-lakh-clean = {
      inherit (sources.songs-lakh-clean) src;
      root = "clean_midi";
    };
  };

  unpack =
    name:
    {
      src,
      root ? "",
    }:
    pkgs.runCommandLocal "midi-${name}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
      mkdir tree
      (cd tree && unpackFile ${src})
      mv "tree/${root}" "$out"
    '';
in
{
  # Writable directories in $HOME for user plugins, NAM models and MIDI packs;
  # d= replaces stale symlinks (e.g. ~/.vst3 -> /run/current-system/sw/lib/vst3).
  systemd.user.tmpfiles.rules = map (dir: "d= %h/${dir} 0755 - - - -") [
    ".vst"
    ".vst3"
    ".lv2"
    ".clap"
    ".ladspa"
    "Audio/nam"
    "Audio/ir"
    "Audio/reaper-fxchains"
    "Audio/tapf"
    "Audio/sfz"
    "Music/midi-library/_user"
  ];

  home.file = {
    # REAPER scans only its resource dir for extensions; link the Nix-built
    # ReaPack .so (keep ReaPack self-update off so it never replaces the link)
    ".config/REAPER/UserPlugins/reaper_reapack-x86_64.so".source =
      "${pkgs.reaper-reapack-extension}/UserPlugins/reaper_reapack-x86_64.so";
    "Audio/sfz/virtuosity-drums".source = sources.virtuosity-drums.src;
  }
  // lib.mapAttrs' (
    name: entry: lib.nameValuePair "Music/midi-library/${name}" { source = unpack name entry; }
  ) libraries;
}
