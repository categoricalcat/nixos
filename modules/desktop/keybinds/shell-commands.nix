{ lib, ... }:

{
  # Returns resolved shell commands for launchers, screenshots, audio, and session controls.
  getShellCommands =
    {
      desktopShell ? "dms",
      compositor ? "niri",
      hdr ? false,
      terminalCommand,
      emojiCommand ? "smile",
    }:
    let
      dmsCall =
        args:
        [
          "dms"
          "ipc"
          "call"
        ]
        ++ args;
      noctaliaMsg =
        args:
        [
          "noctalia"
          "msg"
        ]
        ++ args;
      noctaliaPanel = args: noctaliaMsg ([ "panel-toggle" ] ++ args);

      byShell = {
        dms = {
          appCommands = {
            launcher = dmsCall [
              "spotlight"
              "toggle"
            ];
            launcherBar = dmsCall [
              "spotlight-bar"
              "toggle"
            ];
            clipboard = dmsCall [
              "clipboard"
              "toggle"
            ];
            settings = dmsCall [
              "settings"
              "focusOrToggle"
            ];
            notifications = dmsCall [
              "notifications"
              "toggle"
            ];
            notepad = dmsCall [
              "notepad"
              "toggle"
            ];
            notepadExpand = dmsCall [
              "notepad"
              "toggleExpand"
            ];
            wallpapers = dmsCall [
              "dash"
              "toggle"
              "wallpaper"
            ];
            powerMenu = dmsCall [
              "powermenu"
              "toggle"
            ];
            taskManager = dmsCall [
              "processlist"
              "focusOrToggle"
            ];
            displayProfile = [
              "dms"
              "ipc"
              "outputs"
              "cycleProfile"
            ];
            lockScreen = dmsCall [
              "lock"
              "lock"
            ];
            windowRules = dmsCall [
              "window-rules"
              "toggle"
            ];
            mediaDashboard = dmsCall [
              "dash"
              "toggle"
              "media"
            ];
            colorPicker = dmsCall [
              "color-picker"
              "toggle"
            ];
            nightMode = dmsCall [
              "night"
              "toggle"
            ];
            idleInhibit = dmsCall [
              "inhibit"
              "toggle"
            ];
            workspaceRename = dmsCall [
              "workspace-rename"
              "open"
            ];
            controlCenter = dmsCall [
              "control-center"
              "toggle"
            ];
            dash = dmsCall [
              "dash"
              "toggle"
              ""
            ];
          }
          // lib.optionalAttrs (compositor == "niri") {
            keybindsHelp = dmsCall [
              "keybinds"
              "toggle"
              "niri"
            ];
          };
          screenshots = {
            interactive = [
              "dms"
              "screenshot"
            ];
            full = [
              "dms"
              "screenshot"
              "full"
            ];
            window = [
              "dms"
              "screenshot"
              "window"
            ];
          };
          audio = {
            volumeUp = dmsCall [
              "audio"
              "increment"
              "3"
            ];
            volumeDown = dmsCall [
              "audio"
              "decrement"
              "3"
            ];
            volumeMute = dmsCall [
              "audio"
              "mute"
            ];
            micMute = dmsCall [
              "audio"
              "micmute"
            ];
            mediaPlay = dmsCall [
              "mpris"
              "playPause"
            ];
            mediaPrev = dmsCall [
              "mpris"
              "previous"
            ];
            mediaNext = dmsCall [
              "mpris"
              "next"
            ];
          };
          brightness = {
            brightnessUp = dmsCall [
              "brightness"
              "increment"
              "5"
              ""
            ];
            brightnessDown = dmsCall [
              "brightness"
              "decrement"
              "5"
              ""
            ];
          };
        };

        noctalia = {
          appCommands = {
            launcher = noctaliaPanel [ "launcher" ];
            launcherBar = noctaliaPanel [ "launcher" ];
            clipboard = noctaliaPanel [ "clipboard" ];
            settings = noctaliaMsg [ "settings-toggle" ];
            notifications = noctaliaPanel [
              "control-center"
              "notifications"
            ];
            notepad = noctaliaPanel [ "noctalia/notes:panel" ];
            wallpapers = noctaliaPanel [ "wallpaper" ];
            powerMenu = noctaliaPanel [ "session" ];
            taskManager = noctaliaPanel [
              "control-center"
              "system"
            ];
            lockScreen = noctaliaMsg [
              "session"
              "lock"
            ];
            mediaDashboard = noctaliaPanel [
              "control-center"
              "media"
            ];
            colorPicker = noctaliaMsg [ "color-pick" ];
            nightMode = noctaliaMsg [ "nightlight-toggle" ];
            idleInhibit = noctaliaMsg [ "caffeine-toggle" ];
            controlCenter = noctaliaPanel [ "control-center" ];
            windowSwitcher = noctaliaMsg [
              "window-switcher"
              "hold"
            ];
            windowSwitcherPrev = noctaliaMsg [
              "window-switcher"
              "hold"
              "reverse"
            ];
          };
          screenshots = {
            interactive = noctaliaMsg [ "screenshot-region" ];
            full = noctaliaMsg [ "screenshot-fullscreen" ];
            window = noctaliaMsg [ "screenshot-window" ];
          };
          audio = {
            volumeUp = noctaliaMsg [
              "volume-up"
              "3"
            ];
            volumeDown = noctaliaMsg [
              "volume-down"
              "3"
            ];
            volumeMute = noctaliaMsg [ "volume-mute" ];
            micMute = noctaliaMsg [ "mic-mute" ];
            mediaPlay = noctaliaMsg [
              "media"
              "toggle"
            ];
            mediaPrev = noctaliaMsg [
              "media"
              "previous"
            ];
            mediaNext = noctaliaMsg [
              "media"
              "next"
            ];
          };
          brightness = {
            brightnessUp = noctaliaMsg [
              "brightness-up"
              "5%"
            ];
            brightnessDown = noctaliaMsg [
              "brightness-down"
              "5%"
            ];
          };
        };

        none = {
          appCommands = {
            launcher = [ "fuzzel" ];
            launcherBar = [ "fuzzel" ];
            taskManager = [ "btop" ];
            lockScreen = [ "swaylock" ];
          };
          screenshots =
            if hdr then
              {
                interactive = [
                  "shot"
                  "area"
                ];
                full = [
                  "shot"
                  "full"
                ];
                window = [
                  "shot"
                  "window"
                ];
              }
            else
              {
                interactive = [
                  "grimshot"
                  "copy"
                  "area"
                ];
                full = [
                  "grimshot"
                  "copy"
                  "screen"
                ];
                window = [
                  "grimshot"
                  "copy"
                  "window"
                ];
              };
          audio = {
            volumeUp = [
              "wpctl"
              "set-volume"
              "@DEFAULT_AUDIO_SINK@"
              "5%+"
            ];
            volumeDown = [
              "wpctl"
              "set-volume"
              "@DEFAULT_AUDIO_SINK@"
              "5%-"
            ];
            volumeMute = [
              "wpctl"
              "set-mute"
              "@DEFAULT_AUDIO_SINK@"
              "toggle"
            ];
            micMute = [
              "wpctl"
              "set-mute"
              "@DEFAULT_AUDIO_SOURCE@"
              "toggle"
            ];
            mediaPlay = [
              "playerctl"
              "play-pause"
            ];
            mediaPrev = [
              "playerctl"
              "previous"
            ];
            mediaNext = [
              "playerctl"
              "next"
            ];
          };
          brightness = {
            brightnessUp = [
              "brightnessctl"
              "set"
              "+5%"
            ];
            brightnessDown = [
              "brightnessctl"
              "set"
              "5%-"
            ];
          };
        };
      };
    in
    {
      inherit terminalCommand emojiCommand;
      inherit (byShell.${lib.defaultTo "none" desktopShell} or byShell.none)
        appCommands
        screenshots
        audio
        brightness
        ;
      zellij = {
        inbox = [
          terminalCommand
          "--inbox"
        ];
        sessions = [
          terminalCommand
          "--sessions"
        ];
      };
    };
}
