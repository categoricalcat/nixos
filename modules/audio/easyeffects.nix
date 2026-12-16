_:
let
  scarlettMic = "scarlett_in1";
in
{
  # Mono mic source for calls: Scarlett input 1 is AUX0 on the 6-channel
  # pro-audio capture node, which maps onto only the left channel of stereo
  # pipelines. Internal stream class hides the plumbing leg from app mixers,
  # BT HFP autoswitch, and EasyEffects; dont-fallback + linger waits for the
  # Scarlett across boot/unplug instead of falling back to another mic.
  services.pipewire.extraConfig.pipewire."20-scarlett-in1-mic"."context.modules" = [
    {
      name = "libpipewire-module-loopback";
      args = {
        "node.description" = "Scarlett 4i4 In 1 (mic)";
        "capture.props" = {
          "node.name" = "${scarlettMic}.capture";
          "media.class" = "Stream/Input/Audio/Internal";
          "target.object" = "alsa_input.usb-Focusrite_Scarlett_4i4_4th_Gen_S4H6KK24207C9A-00.pro-input-0";
          "audio.position" = [ "AUX0" ];
          "stream.dont-remix" = true;
          "node.passive" = true;
          "node.dont-fallback" = true;
          "node.linger" = true;
        };
        "playback.props" = {
          "node.name" = scarlettMic;
          "media.class" = "Audio/Source";
          "audio.position" = [ "MONO" ];
        };
      };
    }
  ];

  # Daemonized EasyEffects (input chain tuned via GUI), pinned to the mono
  # loopback source above; useDefaultInputDevice defaults to true in EE 8 and
  # would otherwise overwrite inputDevice with the 6-ch pro-audio default source.
  home-manager.users.yi.services.easyeffects = {
    enable = true;
    settings.StreamInputs = {
      useDefaultInputDevice = false;
      inputDevice = scarlettMic;
    };
  };
}
