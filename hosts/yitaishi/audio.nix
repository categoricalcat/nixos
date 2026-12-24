# yitaishi I/O inventory. Serials, USB IDs and PCI cards are machine-specific;
# WirePlumber/PipeWire fragments are generated from this attrset.
{
  yi.audio.io = {
    raw = {
      scarlett = {
        usb = "1235:821a";
        serial = "S4H6KK24207C9A";
        cardMatch = "~alsa_card.usb-Focusrite_Scarlett_4i4.*";
        profile = "pro-audio";
        nick = "Scarlett 4i4";
        description = "Scarlett 4i4 4th Gen";
        sink = {
          nodeMatch = "~alsa_output.usb-Focusrite_Scarlett_4i4.*\\.pro-output-0";
          nodeName = "alsa_output.usb-Focusrite_Scarlett_4i4_4th_Gen_S4H6KK24207C9A-00.pro-output-0";
          nick = "scarlett-out";
          description = "Scarlett 4i4 Pro out";
          prioritySession = 1600;
          priorityDriver = 1600;
        };
        source = {
          nodeMatch = "~alsa_input.usb-Focusrite_Scarlett_4i4.*\\.pro-input-0";
          nodeName = "alsa_input.usb-Focusrite_Scarlett_4i4_4th_Gen_S4H6KK24207C9A-00.pro-input-0";
          nick = "scarlett-in";
          description = "Scarlett 4i4 Pro in";
          # Session below app sources so stereo apps do not land on the 6-ch node.
          # Driver stays at the USB pro-audio capture value so the graph remains capture-driven.
          prioritySession = 1400;
          priorityDriver = 2600;
        };
      };

      emeet = {
        usb = "328f:00d2";
        cardMatches = [
          { "device.name" = "~alsa_card.usb-.*EMEET.*"; }
          { "device.name" = "~alsa_card.usb-.*SmartCam.*"; }
          { "device.description" = "~EMEET SmartCam S600.*"; }
        ];
        nick = "EMEET S600";
        description = "EMEET SmartCam S600";
        source = {
          matches = [
            {
              "node.name" = "~alsa_input.usb-.*EMEET.*";
              "media.class" = "Audio/Source";
            }
            {
              "node.name" = "~alsa_input.usb-.*SmartCam_S600.*";
              "media.class" = "Audio/Source";
            }
            {
              "node.description" = "~EMEET SmartCam S600.*";
              "media.class" = "Audio/Source";
            }
          ];
          nick = "emeet-cam";
          description = "EMEET SmartCam S600";
          prioritySession = 800;
          priorityDriver = 800;
        };
      };

      naviHdmi = {
        cardMatches = [
          { "device.description" = "~Navi 31 HDMI/DP Audio.*"; }
        ];
        nick = "Navi 31 HDMI";
        description = "Navi 31 HDMI/DP Audio";
        # Live dump: card present, no sink/source. Keep Off so it cannot become an unknown default.
        profile = "off";
      };

      radeonHda = {
        cardMatches = [
          { "device.description" = "~Radeon High Definition Audio Controller.*"; }
        ];
        nick = "Radeon HDA";
        description = "Radeon High Definition Audio Controller";
        profile = "off";
      };

      ryzenHda = {
        cardMatches = [
          { "device.description" = "~Ryzen HD Audio Controller.*"; }
        ];
        nick = "Ryzen HD Audio";
        description = "Ryzen HD Audio Controller";
        profile = "off";
      };

      hifi = {
        usb = "262a:9123";
        cardMatches = [
          { "device.name" = "~alsa_card.usb-Feixiang_USB_HIFI_Audio.*"; }
          { "device.name" = "~alsa_card.usb-.*USB_HIFI_Audio.*"; }
          { "device.name" = "~alsa_card.usb-.*SAVITECH.*"; }
          { "device.description" = "~USB HIFI Audio.*"; }
        ];
        nick = "USB HIFI";
        description = "USB HIFI Audio";
        sink = {
          matches = [
            {
              "node.name" = "~alsa_output.usb-Feixiang_USB_HIFI_Audio-01.*";
              "media.class" = "Audio/Sink";
            }
            {
              "node.name" = "~alsa_output.usb-.*USB_HIFI_Audio.*";
              "media.class" = "Audio/Sink";
            }
            {
              "node.name" = "~alsa_output.usb-.*SAVITECH.*";
              "media.class" = "Audio/Sink";
            }
            {
              "node.description" = "~USB HIFI Audio.*";
              "media.class" = "Audio/Sink";
            }
          ];
          nick = "hifi-out";
          description = "USB HIFI Audio out";
          prioritySession = 1500;
          priorityDriver = 1500;
          bitperfect = true;
        };
        source = {
          matches = [
            {
              "node.name" = "~alsa_input.usb-Feixiang_USB_HIFI_Audio-01.*";
              "media.class" = "Audio/Source";
            }
            {
              "node.name" = "~alsa_input.usb-.*USB_HIFI_Audio.*";
              "media.class" = "Audio/Source";
            }
            {
              "node.name" = "~alsa_input.usb-.*SAVITECH.*";
              "media.class" = "Audio/Source";
            }
            {
              "node.description" = "~USB HIFI Audio.*";
              "media.class" = "Audio/Source";
            }
          ];
          nick = "hifi-in";
          description = "USB HIFI Audio in";
          prioritySession = 700;
          priorityDriver = 700;
        };
      };

      bluetoothDongle = {
        usb = "33fa:0001";
        description = "USB2.0-BT";
        audioNodes = false;
      };

      midi = {
        bridge = {
          nodeName = "Midi-Bridge";
          nick = "alsa-midi";
          description = "ALSA MIDI";
          disableLongname = false;
        };
        launchkey = {
          usb = "1235:0143";
          description = "Launchkey MK4 25";
          ports = {
            midi = {
              alsaName = "Launchkey MK4 25 MIDI In";
              nick = "launchkey-midi";
              role = "keys pads knobs";
            };
            daw = {
              alsaName = "Launchkey MK4 25 DAW In";
              nick = "launchkey-daw";
              role = "DAW-mode HUI";
            };
          };
        };
        # aplaymidi -l: client "Scarlett 4i4 4th Gen", port "Scarlett 4i4 4th Gen MIDI 1".
        # WirePlumber 0.5 cannot nick individual ALSA MIDI ports; apps keep the ALSA names.
        scarlett = {
          description = "Scarlett 4i4 4th Gen";
          ports = {
            midi = {
              alsaName = "Scarlett 4i4 4th Gen MIDI 1";
            };
          };
        };
      };
    };

    app = {
      scarlettIn1 = {
        name = "scarlett_in1";
        description = "Scarlett 4i4 In 1 (mic)";
        channel = "AUX0";
        prioritySession = 2800;
        # 0 keeps this virtual source from becoming the graph driver.
        priorityDriver = 0;
      };
      easyeffectsSink = {
        name = "easyeffects_sink";
        description = "Easy Effects Sink";
      };
      easyeffectsSource = {
        name = "easyeffects_source";
        description = "Easy Effects Source";
      };
    };

    defaults = {
      rawSink = "scarlett.sink";
      rawSource = "scarlett.source";
      appSink = "easyeffects_sink";
      appSource = "scarlett_in1";
    };
  };
}
