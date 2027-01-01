{ lib, pkgs, ... }:
let
  audioPkgs = lib.packagesFromDirectoryRecursive {
    inherit (pkgs) callPackage;
    directory = ./packages;
  };

  sources = pkgs.callPackage ../../nix/sources/generated.nix { };

  # 2.5.10 hosts VST3 through JUCE 7.0.1, whose Linux event loop segfaults with
  # yabridge plugins. main dropped JUCE for its own VST3 host.
  # Return to pkgs.carla's source once nixpkgs ships 2.6.
  carla = pkgs.carla.overrideAttrs (old: {
    version = "unstable-${sources.carla.date}";
    inherit (sources.carla) src;
    # Carla defaults to JACK only if this path exists, else to PulseAudio
    postPatch = (old.postPatch or "") + ''
      substituteInPlace source/frontend/carla_shared.py \
        --replace-fail /usr/bin/pw-jack ${lib.getExe' pkgs.pipewire.jack "pw-jack"}

      # Native yabridge wrappers detect each plugin's prefix only when WINEPREFIX
      # is unset. Drop this once Carla limits its fallback to Wine helpers.
      substituteInPlace source/backend/utils/PluginDiscovery.cpp \
        --replace-fail 'sev2("WINEPREFIX", winePrefix.toRawUTF8())' \
                       'sev2("WINEPREFIX", helperTool.isNotEmpty() ? winePrefix.toRawUTF8() : std::getenv("WINEPREFIX"))'

      # Odin2 aborts if Carla queries can_resize before GUI creation. Drop these
      # substitutions once upstream defers both queries to the editor path.
      substituteInPlace source/discovery/carla-discovery.cpp \
        --replace-fail $'if (gui->can_resize(plugin))\n                        hints |= PLUGIN_HAS_CUSTOM_RESIZABLE_UI;' ""
      substituteInPlace source/backend/plugin/CarlaPluginCLAP.cpp \
        --replace-fail $'if (guiExt->can_resize(fPlugin))\n                    pData->hints |= PLUGIN_HAS_CUSTOM_RESIZABLE_UI;' ""
    '';
    # Upstream's Makefile still links this removed file; noBrokenSymlinks rejects it
    postInstall =
      lib.optionalString (old ? postInstall && old.postInstall != "") "${old.postInstall}\n"
      + "rm $out/share/carla/resources/ui_carla_about.py";
    # jackbridge dlopen()s a bare libjack.so.0; without this it gets jack2, which has no server
    qtWrapperArgs = (old.qtWrapperArgs or [ ]) ++ [
      "--prefix LD_LIBRARY_PATH : ${pkgs.pipewire.jack}/lib"
    ];
  });
in
{
  home-manager.users.yi = {
    imports = [
      ./amplitube.nix
      ./home.nix
      ./toontrack.nix
      ./yabridge.nix
    ];

    # Audio Assault default data folders; recursive keeps the folders writable
    home.file = {
      "Audio Assault/PluginData/Audio Assault/AmpLockerData" = {
        source = "${audioPkgs.amp-locker}/share/amp-locker/AmpLockerData";
        recursive = true;
      };
      "Audio Assault/PluginData/Audio Assault/DrumLockerData" = {
        source = "${audioPkgs.drum-locker}/share/drum-locker/DrumLockerData";
        recursive = true;
      };
    };
  };

  environment.systemPackages = [
    # DAWs & Audio Editors
    pkgs.reaper
    # Loaded via the UserPlugins symlink (ReaLearn/Helgobox delivery)
    pkgs.reaper-reapack-extension
    # pkgs.ardour
    # pkgs.bitwig-studio
    pkgs.tenacity

    # Amp & cabinet simulators
    pkgs.guitarix
    pkgs.gxplugins-lv2
    pkgs.tonelib-gfx
    pkgs.tonelib-metal
    pkgs.neural-amp-modeler-lv2
    # pkgs.ir-lv2 # retired gtk2 dependencies
    # Carla can create the editor without a display. Remove this override once
    # ChowCentaur bundles JUCE with the null check before reading userArea.
    # https://github.com/lv2-porting-project/JUCE/commit/84db4b186fabe71533634a333ce3e6420f4b0010
    (pkgs.chow-centaur.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace modules/JUCE/modules/juce_gui_basics/layout/juce_ComponentBoundsConstrainer.cpp \
          --replace-fail 'auto screenBounds = Desktop::getInstance().getDisplays().getDisplayForPoint (targetBounds.getCentre())->userArea;' \
                         'if (auto* display = Desktop::getInstance().getDisplays().getDisplayForPoint (targetBounds.getCentre()))' \
          --replace-fail 'limits = component->getLocalArea (nullptr, screenBounds)' \
                         '    limits = component->getLocalArea (nullptr, display->userArea)'
      '';
    }))
    audioPkgs.amp-locker
    audioPkgs.rustortion

    # Tape / saturation
    pkgs.chow-tape-model # the star — real tape
    pkgs.airwindows-lv2 # ToTape + friends
    pkgs.calf # tape sim + saturator
    pkgs.zam-plugins # ZamTube
    pkgs.caps # AmpVTS
    pkgs.tap-plugins # TubeWarmth

    # Effects (LV2/VST/LADSPA)
    pkgs.lsp-plugins
    pkgs.kapitonov-plugins-pack
    pkgs.dragonfly-reverb
    pkgs.x42-plugins
    pkgs.rkrlv2
    pkgs.mod-distortion
    pkgs.swh_lv2
    pkgs.mda_lv2
    pkgs.infamousplugins
    pkgs.fomp
    pkgs.fil-plugins
    pkgs.fverb
    pkgs.wolf-shaper
    pkgs.noise-repellent

    # Modular & FM Synths / Sequencers / Instruments
    pkgs.cardinal
    pkgs.dexed
    pkgs.stochas
    pkgs.vmpk
    pkgs.fluidsynth
    pkgs.soundfont-fluid
    pkgs.surge-xt
    pkgs.vital
    pkgs.helm
    pkgs.odin2
    pkgs.sfizz-ui
    pkgs.samplv1
    pkgs.synthv1
    pkgs.padthv1
    pkgs.setbfree
    pkgs.x42-gmsynth
    pkgs.yoshimi
    pkgs.bespokesynth
    pkgs.adlplug
    pkgs.opnplug

    # MIDI compose / sequence
    pkgs.lmms
    pkgs.giada
    pkgs.seq66
    pkgs.qmidiarp
    pkgs.helio-workstation
    pkgs.midivisualizer
    pkgs.tuxguitar

    # Live looping
    pkgs.sooperlooper

    # Drums
    audioPkgs.mt-power-drum-kit
    audioPkgs.drum-locker
    pkgs.drumgizmo
    pkgs.x42-avldrums
    pkgs.hydrogen
    pkgs.geonkick
    pkgs.drumkv1

    # Plugin hosts (standalone + plugin)
    carla
    pkgs.jalv

    # Routing, Monitoring & DSP (easyeffects installed via HM services.easyeffects in easyeffects.nix)
    pkgs.qpwgraph
    pkgs.coppwr
    pkgs.pavucontrol
    pkgs.alsa-scarlett-gui

    # MIDI tools: aconnect/amidi/aplaymidi (port verification, Launchkey bootloader
    # firmware flash fallback) + show-midi GUI monitor
    pkgs.alsa-utils
    pkgs.show-midi
  ];
}
