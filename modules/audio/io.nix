{
  config,
  lib,
  ...
}:
let
  io = config.yi.audio.io;
  enabled = io != { };
  raw = io.raw or { };
  app = io.app or { };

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

  namedCard =
    card: extra:
    {
      "device.nick" = card.nick;
      "device.description" = card.description;
    }
    // extra;

  namedNode =
    node: extra:
    {
      "node.nick" = node.nick;
      "node.description" = node.description;
      "priority.session" = node.prioritySession;
      "priority.driver" = node.priorityDriver;
    }
    // extra;

  rawDefault = path: lib.attrByPath (lib.splitString "." path) null raw;
  rawSinkDefault = rawDefault (io.defaults.rawSink or "");
  rawSourceDefault = rawDefault (io.defaults.rawSource or "");

  scarlettCapture = lib.optionalString enabled "alsa_input.usb-Focusrite_Scarlett_4i4_4th_Gen_${raw.scarlett.serial}-00.pro-input-0";
  scarlettPlayback = lib.optionalString enabled "alsa_output.usb-Focusrite_Scarlett_4i4_4th_Gen_${raw.scarlett.serial}-00.pro-output-0";

  # Any inventory card with profile = "off" is named and held Off.
  offCards = lib.optionals enabled (
    lib.filter (card: (card.profile or null) == "off") (lib.attrValues raw)
  );
in
{
  options.yi.audio.io = lib.mkOption {
    type = lib.types.attrs;
    default = { };
    description = "Host audio/MIDI I/O inventory. Empty skips I/O declarations.";
  };

  config = lib.mkMerge [
    {
      # Disable suspend pops on all ALSA hardware. Independent of the host inventory.
      services.pipewire.wireplumber.extraConfig."99-disable-suspend" = {
        "monitor.alsa.rules" = [
          (rule [
            { "node.name" = "~alsa_input.*"; }
            { "node.name" = "~alsa_output.*"; }
          ] { "session.suspend-timeout-seconds" = 0; })
        ];
      };
    }

    (lib.mkIf enabled {
      assertions = [
        {
          assertion = raw.scarlett.source.nodeName == scarlettCapture;
          message = "yi.audio.io.raw.scarlett.source.nodeName must match the serial-derived pro-input-0 name";
        }
        {
          assertion = raw.scarlett.sink.nodeName == scarlettPlayback;
          message = "yi.audio.io.raw.scarlett.sink.nodeName must match the serial-derived pro-output-0 name";
        }
        {
          assertion = rawSinkDefault != null && rawSinkDefault ? nodeName;
          message = "yi.audio.io.defaults.rawSink must resolve to a raw node with nodeName";
        }
        {
          assertion = rawSourceDefault != null && rawSourceDefault ? nodeName;
          message = "yi.audio.io.defaults.rawSource must resolve to a raw node with nodeName";
        }
        {
          assertion = io.defaults.appSource == app.scarlettIn1.name;
          message = "yi.audio.io.defaults.appSource must equal app.scarlettIn1.name";
        }
        {
          assertion = io.defaults.appSink == app.easyeffectsSink.name;
          message = "yi.audio.io.defaults.appSink must equal app.easyeffectsSink.name";
        }
        {
          # EasyEffects 8 hardcodes these node names in tags_pipewire.hpp.
          assertion = app.easyeffectsSink.name == "easyeffects_sink";
          message = "yi.audio.io.app.easyeffectsSink.name must stay easyeffects_sink";
        }
        {
          assertion = app.easyeffectsSource.name == "easyeffects_source";
          message = "yi.audio.io.app.easyeffectsSource.name must stay easyeffects_source";
        }
        {
          assertion =
            rawSinkDefault != null && rawSinkDefault.prioritySession > raw.hifi.sink.prioritySession;
          message = "raw default sink priority.session must outrank the USB HIFI sink";
        }
        {
          assertion =
            rawSourceDefault != null
            && rawSourceDefault.prioritySession > raw.emeet.source.prioritySession
            && rawSourceDefault.prioritySession > raw.hifi.source.prioritySession;
          message = "raw default source priority.session must outrank EMEET and USB HIFI sources";
        }
        {
          assertion = app.scarlettIn1.prioritySession > raw.scarlett.source.prioritySession;
          message = "scarlett_in1 priority.session must outrank the 6-ch Scarlett source";
        }
        {
          # PipeWire ignores priority.driver <= 0 when choosing a graph driver.
          assertion = app.scarlettIn1.priorityDriver <= 0;
          message = "scarlett_in1 priority.driver must be <= 0 so Scarlett capture stays the driver";
        }
        {
          assertion = raw.bluetoothDongle.audioNodes == false;
          message = "yi.audio.io.raw.bluetoothDongle.audioNodes must be false on this inventory";
        }
      ];

      services.pipewire.wireplumber.extraConfig = {
        # Scarlett 4i4: Pro Audio Profile. USB pro-audio playback stays the hardware default sink.
        # No api.alsa.headroom: it raises the follower target and multiplies resyncs when the JACK client runs late.
        "10-scarlett-pro-audio" = {
          "device.profile.priority.rules" = [
            (rule [ { "device.name" = raw.scarlett.cardMatch; } ] {
              "priorities" = [ raw.scarlett.profile ];
            })
          ];
        };

        "20-raw-io" = {
          "monitor.alsa.rules" = [
            (rule [ { "device.name" = raw.scarlett.cardMatch; } ] (namedCard raw.scarlett { }))
            (rule raw.emeet.cardMatches (namedCard raw.emeet { }))
            (rule raw.hifi.cardMatches (namedCard raw.hifi { }))
            (rule [ { "node.name" = raw.scarlett.sink.nodeMatch; } ] (namedNode raw.scarlett.sink { }))
            (rule [ { "node.name" = raw.scarlett.source.nodeMatch; } ] (namedNode raw.scarlett.source { }))
            (rule raw.emeet.source.matches (namedNode raw.emeet.source { }))
            (rule raw.hifi.sink.matches (
              namedNode raw.hifi.sink (
                lib.optionalAttrs raw.hifi.sink.bitperfect (
                  bitperfect
                  // {
                    "audio.allowed-rates" = rates;
                  }
                )
              )
            ))
            (rule raw.hifi.source.matches (namedNode raw.hifi.source { }))
          ]
          ++ map (
            card:
            rule card.cardMatches (
              namedCard card {
                # Cards with no live nodes stay Off so they cannot become unknown defaults.
                "device.profile" = card.profile;
              }
            )
          ) offCards;
        };

        # ALSA MIDI is one bridge node; per-port nicks are not a WirePlumber rule surface.
        "20-raw-midi"."monitor.alsa-midi.properties" = {
          "node.name" = raw.midi.bridge.nodeName;
          "node.nick" = raw.midi.bridge.nick;
          "node.description" = raw.midi.bridge.description;
          "api.alsa.disable-longname" = raw.midi.bridge.disableLongname;
        };

      };

      # Mono mic source for calls: Scarlett input 1 is AUX0 on the 6-channel
      # pro-audio capture node, which maps onto only the left channel of stereo
      # pipelines. Internal stream class hides the plumbing leg from app mixers,
      # BT HFP autoswitch, and EasyEffects; dont-fallback + linger waits for the
      # Scarlett across boot/unplug instead of falling back to another mic.
      services.pipewire.extraConfig.pipewire."20-scarlett-in1-mic"."context.modules" = [
        {
          name = "libpipewire-module-loopback";
          args = {
            "node.description" = app.scarlettIn1.description;
            "capture.props" = {
              "node.name" = "${app.scarlettIn1.name}.capture";
              "media.class" = "Stream/Input/Audio/Internal";
              "target.object" = raw.scarlett.source.nodeName;
              "audio.position" = [ app.scarlettIn1.channel ];
              "stream.dont-remix" = true;
              "node.passive" = true;
              "node.dont-fallback" = true;
              "node.linger" = true;
            };
            "playback.props" = {
              "node.name" = app.scarlettIn1.name;
              "media.class" = "Audio/Source";
              "audio.position" = [ "MONO" ];
              "priority.session" = app.scarlettIn1.prioritySession;
              "priority.driver" = app.scarlettIn1.priorityDriver;
            };
          };
        }
      ];
    })
  ];
}
