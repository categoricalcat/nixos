{ pkgs, ... }:
let
  rates = [
    44100
    48000
    88200
    96000
    176400
    192000
  ];

  bitperfect = {
    "resample.disable" = true;
    "channelmix.disable" = true;
  };

  rule = matches: props: {
    inherit matches;
    actions.update-props = props;
  };
in
{
  imports = [
    ./easyeffects.nix
    ./plugins.nix
  ];

  musnix = {
    enable = true;
    rtcqs.enable = true;
    # PREEMPT_RT targets the deadline jitter that sets the xrun floor; rebuilds the kernel.
    kernel.realtime = true;
    rtirq = {
      enable = true;
      # USB first so the Scarlett's xhci_hcd IRQ thread (95..90) outranks
      # PipeWire/JACK RT threads (88); HDA lands at 90.
      nameList = "usb snd i8042";
      prioHigh = 95;
    };
  };

  # rtirq parses `chrt -p` output with awk '/priority/'; under a pt_BR locale the
  # parse yields an empty priority and the script re-prioritizes every IRQ thread.
  systemd.services.rtirq.environment.LC_ALL = "C";

  # Base PipeWire (alsa, pulse, rtkit) comes from modules/desktop.nix.
  # pw-jack wrapper from pipewire.jack replaces deprecated services.pipewire.jack.enable
  environment.systemPackages = [ pkgs.pipewire.jack ];

  services.pipewire = {
    extraConfig = {
      pipewire."10-low-latency" = {
        "context.properties" = {
          "default.clock.rate" = 48000;
          "default.clock.allowed-rates" = rates;
          # PipeWire scales the quantum with the graph rate, so latency in ms is
          # rate-invariant (128 @ 48k = 256 @ 96k = 2.67 ms). The xrun floor is
          # per-ms and CPU-load dependent: with the Scarlett 4i4 + REAPER project
          # (60 s xrun counts) 48k holds 128 (7), but 112 → 37, 96 → 37, 88 → 123;
          # 96k only held 448 (4.67 ms), 416 → 17, 256 → ~80. Re-measure after
          # changing the project. Keep non-power-of-two quanta unrounded.
          "default.clock.quantum" = 128;
          "default.clock.min-quantum" = 128;
          "default.clock.max-quantum" = 128;
          "clock.power-of-two-quantum" = false;
        };
      };

      # Bitperfect stream matching for dedicated Hi-Fi audio player. autoaudiosink never
      # picks pipewiresink (GST_RANK_NONE), so High Tide streams through pipewire-pulse.
      pipewire-pulse."99-high-tide-bitperfect-audio" = {
        "stream.rules" = [
          (rule [ { "application.name" = "~[Hh]igh[- ]?[Tt]ide.*"; } ] bitperfect)
        ];
      };
    };

    wireplumber.extraConfig = {
      # Scarlett 4i4: Pro Audio Profile & preferred default.
      # No priority overrides: WirePlumber's computed USB pro-audio priorities
      # (capture 2600 > playback 1600) keep the graph capture-driven. No api.alsa.headroom:
      # it raises the follower target and multiplies resyncs when the JACK client runs late.
      "10-scarlett-pro-audio" = {
        "device.profile.priority.rules" = [
          (rule [ { "device.name" = "~alsa_card.usb-Focusrite_Scarlett_4i4.*"; } ] {
            "priorities" = [ "pro-audio" ];
          })
        ];
      };

      # Feixiang DAC: Bitperfect output for Hi-Fi audio player; 1500 stays below the
      # Scarlett output (1600) so the Scarlett remains the default sink.
      "99-high-tide-dac-audio" = {
        "monitor.alsa.rules" = [
          (rule
            [
              {
                "node.name" = "~alsa_output.usb-Feixiang_USB_HIFI_Audio-01.*";
                "media.class" = "Audio/Sink";
              }
            ]
            (
              bitperfect
              // {
                "priority.session" = 1500;
                "priority.driver" = 1500;
                "audio.allowed-rates" = rates;
              }
            )
          )
        ];
      };

      # Disable suspend pops on all ALSA hardware
      "99-disable-suspend" = {
        "monitor.alsa.rules" = [
          (rule [
            { "node.name" = "~alsa_input.*"; }
            { "node.name" = "~alsa_output.*"; }
          ] { "session.suspend-timeout-seconds" = 0; })
        ];
      };
    };
  };

  # REAPER's built-in LV2 and CLAP search is /usr/lib and /usr/local/lib. It does
  # not read LV2_PATH, and a "~" typed into the path list is not expanded.
  systemd.tmpfiles.rules = [
    "d /usr/lib 0755 root root - -"
    "d /usr/local/lib 0755 root root - -"
    "L+ /usr/lib/lv2 - - - - /run/current-system/sw/lib/lv2"
    "L+ /usr/local/lib/lv2 - - - - /run/current-system/sw/lib/lv2"
    "L+ /usr/lib/clap - - - - /run/current-system/sw/lib/clap"
    "L+ /usr/local/lib/clap - - - - /run/current-system/sw/lib/clap"
  ];

  # musnix already grants @audio rtprio 99 and memlock unlimited; nice -11 is
  # PipeWire module-rt's default nice.level.
  security.pam.loginLimits = [
    {
      domain = "@audio";
      item = "nice";
      type = "-";
      value = "-11";
    }
  ];
}
