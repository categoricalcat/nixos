{
  lib,
  shellCommands,
  scrolling,
  ...
}:

let
  formatSpawnArg =
    arg: if builtins.match "[A-Za-z0-9_./:%+-]+" arg != null then arg else lib.escapeShellArg arg;

  spawnAction = cmd: "spawn ${lib.concatMapStringsSep " " formatSpawnArg cmd}";

  bind = flags: action: { inherit action; } // flags;
  once = bind { repeat = false; };
  locked = bind { allow_when_locked = true; };
  lockedOnce = bind {
    allow_when_locked = true;
    repeat = false;
  };
  spawnOnce = cmd: once (spawnAction cmd);

  getUmbrielBinds =
    {
      desktopShell ? "noctalia",
      hdr ? false,
      terminalCommand,
      emojiCommand ? "smile",
    }:
    let
      cmds = shellCommands.getShellCommands {
        inherit
          desktopShell
          hdr
          terminalCommand
          emojiCommand
          ;
      };
      app = cmds.appCommands;

      actions = {
        terminal = spawnOnce [ terminalCommand ];
        zellijInbox = spawnOnce cmds.zellij.inbox;
        zellijSessions = spawnOnce cmds.zellij.sessions;
        emojiPicker = spawnOnce [ emojiCommand ];
        toggleShortcutsInhibit = bind {
          allow_when_inhibited = true;
          repeat = false;
        } "shortcuts-inhibit-toggle";
        powerOffMonitors = once "dpms-off";

        focusColumnLeft = "window-focus-left";
        focusColumnRight = "window-focus-right";
        focusWindowUp = "window-focus-up";
        focusWindowDown = "window-focus-down";
        moveColumnLeft = "column-move-left";
        moveColumnRight = "column-move-right";
        moveWindowUp = "window-move-up";
        moveWindowDown = "window-move-down";
        focusColumnFirst = "column-focus-first";
        focusColumnLast = "column-focus-last";
        moveColumnToFirst = "column-move-to-first";
        moveColumnToLast = "column-move-to-last";
        focusMonitorLeft = "output-focus-left";
        focusMonitorRight = "output-focus-right";
        focusMonitorUp = "output-focus-up";
        focusMonitorDown = "output-focus-down";
        moveColumnToMonitorLeft = "column-move-to-output-left";
        moveColumnToMonitorRight = "column-move-to-output-right";
        moveColumnToMonitorUp = "column-move-to-output-up";
        moveColumnToMonitorDown = "column-move-to-output-down";
        focusWorkspaceDown = "workspace-next";
        focusWorkspaceUp = "workspace-previous";
        moveColumnToWorkspaceDown = "column-move-to-workspace-next";
        moveColumnToWorkspaceUp = "column-move-to-workspace-previous";
        moveWorkspaceDown = "workspace-move-down";
        moveWorkspaceUp = "workspace-move-up";

        cyclePresetWidth = "window-cycle-primary-extent";
        cyclePresetHeight = "window-cycle-secondary-extent";
        centerColumn = "column-center";
        expandColumn = once "window-toggle-maximize-to-edges";
        shrinkWidth = "window-modify-primary-extent -0.1";
        growWidth = "window-modify-primary-extent +0.1";
        shrinkHeight = "window-modify-secondary-extent -0.1";
        growHeight = "window-modify-secondary-extent +0.1";
        consumeOrExpelLeft = "window-consume-or-expel-left";
        consumeOrExpelRight = "window-consume-or-expel-right";
        toggleTabbed = once "column-toggle-tabbed";

        closeWindow = once "window-close";
        fullscreen = once "window-toggle-fullscreen";
        maximize = once "window-toggle-maximize";
        toggleFloating = once "window-toggle-floating";
        switchFloatingFocus = once "window-focus-switch-floating";
        toggleOverview = once "overview-toggle";
        quit = once "session-quit skip-confirmation";

        volumeUp = locked (spawnAction cmds.audio.volumeUp);
        volumeDown = locked (spawnAction cmds.audio.volumeDown);
        volumeMute = lockedOnce (spawnAction cmds.audio.volumeMute);
        micMute = lockedOnce (spawnAction cmds.audio.micMute);
        mediaPlay = lockedOnce (spawnAction cmds.audio.mediaPlay);
        mediaPrev = locked (spawnAction cmds.audio.mediaPrev);
        mediaNext = locked (spawnAction cmds.audio.mediaNext);
        brightnessUp = locked (spawnAction cmds.brightness.brightnessUp);
        brightnessDown = locked (spawnAction cmds.brightness.brightnessDown);
        toggleTouchpad = lockedOnce ''spawn if [ "$(umbriel config get input.touchpad.enabled)" = "true" ]; then umbriel config set input.touchpad.enabled false; else umbriel config set input.touchpad.enabled true; fi'';

        screenshotInteractive = spawnOnce cmds.screenshots.interactive;
        screenshotFull = spawnOnce cmds.screenshots.full;
        screenshotWindow = spawnOnce cmds.screenshots.window;
      };
    in
    scrolling.workspaceBinds {
      focus = n: "workspace-switch --index ${toString n}";
      move = n: "column-move-to-workspace --index ${toString n}";
    }
    // scrolling.wheelBinds {
      prefix = "Wheel";
      action = intent: bind { cooldown_ms = 150; } actions.${intent};
    }
    // scrolling.bindIntents actions {
      # Emacs B/F/P/N and the schema's Mod+Alt monitor keys
      "Mod+B" = "focusColumnLeft";
      "Mod+Shift+B" = "moveColumnLeft";
      "Mod+0" = "closeWindow";
      "Mod+Alt+Left" = "focusMonitorLeft";
      "Mod+Alt+Right" = "focusMonitorRight";
      "Mod+Alt+Up" = "focusMonitorUp";
      "Mod+Alt+Down" = "focusMonitorDown";
      "Mod+Alt+B" = "focusMonitorLeft";
      "Mod+Alt+F" = "focusMonitorRight";
      "Mod+Alt+P" = "focusMonitorUp";
      "Mod+Alt+Shift+Left" = "moveColumnToMonitorLeft";
      "Mod+Alt+Shift+Right" = "moveColumnToMonitorRight";
      "Mod+Alt+Shift+Up" = "moveColumnToMonitorUp";
      "Mod+Alt+Shift+Down" = "moveColumnToMonitorDown";
      "Mod+Alt+Shift+B" = "moveColumnToMonitorLeft";
      "Mod+Alt+Shift+F" = "moveColumnToMonitorRight";
      "Mod+Alt+Shift+P" = "moveColumnToMonitorUp";
      "Mod+Alt+Shift+N" = "moveColumnToMonitorDown";
    }
    // {
      "Mod+Alt+J" = once "workspace-set-layout toggle";
      "Mod+Alt+Space" = once "keyboard-layout-next";
      "Mod+Alt+L" = spawnOnce app.lockScreen;
      "Mod+Alt+S" = lockedOnce "spawn pkill orca || exec orca";
    }
    // (
      if desktopShell == "noctalia" then
        {
          "Mod+Tab" = spawnOnce [
            "noctalia"
            "msg"
            "window-switcher"
            "hold"
          ];
          "Mod+Shift+Tab" = spawnOnce [
            "noctalia"
            "msg"
            "window-switcher"
            "hold"
            "reverse"
          ];
        }
      else
        {
          "Mod+Tab" = "window-focus-next";
          "Mod+Shift+Tab" = "window-focus-previous";
        }
    )
    // scrolling.appBinds {
      inherit app;
      spawn = _: spawnOnce;
      fallbacks = {
        "Mod+Comma" = "window-consume-left";
        "Mod+Shift+Slash" = once "cheatsheet-toggle";
        "Mod+Alt+R" = "window-cycle-primary-extent-back";
      };
    };
in
{
  inherit getUmbrielBinds;
}
