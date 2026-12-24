{ config, lib, ... }:
let
  io = config.yi.audio.io;
  enabled = io != { };
in
{
  # Daemonized EasyEffects (input chain tuned via GUI), pinned to the mono
  # loopback source; useDefaultInputDevice defaults to true in EE 8 and
  # would otherwise overwrite inputDevice with the 6-ch pro-audio default source.
  # Playback is pinned to the Scarlett pro-output so EasyEffects does not follow
  # a later app-default sink change.
  home-manager.users.yi.services.easyeffects = {
    enable = true;
    settings = lib.mkIf enabled {
      StreamInputs = {
        useDefaultInputDevice = false;
        inputDevice = io.app.scarlettIn1.name;
      };
      StreamOutputs = {
        useDefaultOutputDevice = false;
        outputDevice = io.raw.scarlett.sink.nodeName;
      };
    };
  };
}
