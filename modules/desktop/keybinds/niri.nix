{
  lib,
  shellCommands,
  scrolling,
  ...
}:

let
  getNiriBinds =
    {
      desktopShell ? "dms",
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
        compositor = "niri";
      };
      app = cmds.appCommands;

      spawnTitleBind = title: cmd: {
        hotkey-overlay.title = title;
        action.spawn = cmd;
      };

      lockedSpawn = cmd: {
        allow-when-locked = true;
        action.spawn = cmd;
      };

      spawnScreenshots =
        lib.elem desktopShell [
          "dms"
          "noctalia"
        ]
        || hdr;

      actions = {
        terminal = spawnTitleBind "Open Terminal" [ terminalCommand ];
        zellijInbox = spawnTitleBind "Zellij Inbox" cmds.zellij.inbox;
        zellijSessions = spawnTitleBind "Zellij Sessions" cmds.zellij.sessions;
        emojiPicker = spawnTitleBind "Emoji Picker" [ emojiCommand ];
        toggleShortcutsInhibit = {
          allow-inhibiting = false;
          action."toggle-keyboard-shortcuts-inhibit" = [ ];
        };
        powerOffMonitors.action."power-off-monitors" = [ ];
        lockScreen = spawnTitleBind "Lock Screen" app.lockScreen;
        orca = {
          allow-when-locked = true;
          action."spawn-sh" = [ "pkill orca || exec orca" ];
        };

        focusColumnLeft.action."focus-column-left" = [ ];
        focusColumnRight.action."focus-column-right" = [ ];
        focusWindowUp.action."focus-window-up" = [ ];
        focusWindowDown.action."focus-window-down" = [ ];
        moveColumnLeft.action."move-column-left" = [ ];
        moveColumnRight.action."move-column-right" = [ ];
        moveWindowUp.action."move-window-up" = [ ];
        moveWindowDown.action."move-window-down" = [ ];
        focusColumnFirst.action."focus-column-first" = [ ];
        focusColumnLast.action."focus-column-last" = [ ];
        moveColumnToFirst.action."move-column-to-first" = [ ];
        moveColumnToLast.action."move-column-to-last" = [ ];
        focusMonitorLeft.action."focus-monitor-left" = [ ];
        focusMonitorRight.action."focus-monitor-right" = [ ];
        focusMonitorUp.action."focus-monitor-up" = [ ];
        focusMonitorDown.action."focus-monitor-down" = [ ];
        moveColumnToMonitorLeft.action."move-column-to-monitor-left" = [ ];
        moveColumnToMonitorRight.action."move-column-to-monitor-right" = [ ];
        moveColumnToMonitorUp.action."move-column-to-monitor-up" = [ ];
        moveColumnToMonitorDown.action."move-column-to-monitor-down" = [ ];
        focusWorkspaceDown.action."focus-workspace-down" = [ ];
        focusWorkspaceUp.action."focus-workspace-up" = [ ];
        moveColumnToWorkspaceDown.action."move-column-to-workspace-down" = [ ];
        moveColumnToWorkspaceUp.action."move-column-to-workspace-up" = [ ];
        moveWorkspaceDown.action."move-workspace-down" = [ ];
        moveWorkspaceUp.action."move-workspace-up" = [ ];

        cyclePresetWidth.action."switch-preset-column-width" = [ ];
        cyclePresetHeight.action."switch-preset-window-height" = [ ];
        centerColumn.action."center-column" = [ ];
        expandColumn.action."expand-column-to-available-width" = [ ];
        shrinkWidth.action."set-column-width" = [ "-10%" ];
        growWidth.action."set-column-width" = [ "+10%" ];
        shrinkHeight.action."set-window-height" = [ "-10%" ];
        growHeight.action."set-window-height" = [ "+10%" ];
        consumeOrExpelLeft.action."consume-or-expel-window-left" = [ ];
        consumeOrExpelRight.action."consume-or-expel-window-right" = [ ];
        toggleTabbed.action."toggle-column-tabbed-display" = [ ];

        closeWindow = {
          repeat = false;
          action."close-window" = [ ];
        };
        fullscreen.action."fullscreen-window" = [ ];
        maximize.action."maximize-column" = [ ];
        toggleFloating = {
          hotkey-overlay.title = "Toggle Floating";
          action."toggle-window-floating" = [ ];
        };
        switchFloatingFocus.action."switch-focus-between-floating-and-tiling" = [ ];
        toggleOverview = {
          repeat = false;
          action."toggle-overview" = [ ];
        };
        quit.action."quit" = [ ];

        volumeUp = lockedSpawn cmds.audio.volumeUp;
        volumeDown = lockedSpawn cmds.audio.volumeDown;
        volumeMute = lockedSpawn cmds.audio.volumeMute;
        micMute = lockedSpawn cmds.audio.micMute;
        mediaPlay = lockedSpawn cmds.audio.mediaPlay;
        mediaPrev = lockedSpawn cmds.audio.mediaPrev;
        mediaNext = lockedSpawn cmds.audio.mediaNext;
        brightnessUp = lockedSpawn cmds.brightness.brightnessUp;
        brightnessDown = lockedSpawn cmds.brightness.brightnessDown;
        toggleTouchpad =
          lockedSpawn [
            "niri"
            "msg"
            "action"
            "toggle-touchpad"
          ]
          // {
            repeat = false;
          };

        screenshotInteractive =
          if spawnScreenshots then
            spawnTitleBind "Screenshot: Region" cmds.screenshots.interactive
          else
            { action."screenshot" = [ ]; };
        screenshotFull =
          if spawnScreenshots then
            spawnTitleBind "Screenshot: Full Screen" cmds.screenshots.full
          else
            { action."screenshot-screen" = [ ]; };
        screenshotWindow =
          if spawnScreenshots then
            spawnTitleBind "Screenshot: Window" cmds.screenshots.window
          else
            { action."screenshot-window" = [ ]; };
      };

      titles = {
        launcher = "Application Launcher";
        launcherBar = "Spotlight Bar";
        clipboard = "Clipboard Manager";
        settings = "Settings";
        notifications = "Notification Center";
        notepad = "Notepad";
        notepadExpand = "Notepad: Expand";
        wallpapers = "Browse Wallpapers";
        powerMenu = "Power Menu: Toggle";
        displayProfile = "Cycle Display Profile";
        keybindsHelp = "Keyboard Shortcuts";
        windowRules = "Create window rule";
        mediaDashboard = "Media";
        taskManager = "Task Manager";
        controlCenter = "Control Center";
        dash = "Dash";
        colorPicker = "Color Picker";
        nightMode = "Night Mode";
        idleInhibit = "Idle Inhibit";
        workspaceRename = "Rename Workspace";
      };
    in
    scrolling.workspaceBinds {
      focus = n: { action."focus-workspace" = [ n ]; };
      move = n: { action."move-column-to-workspace" = [ n ]; };
    }
    // scrolling.wheelBinds {
      prefix = "WheelScroll";
      action = intent: { cooldown-ms = 150; } // actions.${intent};
    }
    // scrolling.bindIntents actions { }
    // {
      "Mod+Ctrl+R".action."reset-window-height" = [ ];
      "Mod+Ctrl+C".action."center-visible-columns" = [ ];
    }
    // scrolling.appBinds {
      inherit app;
      spawn = name: spawnTitleBind titles.${name};
      fallbacks = {
        "Mod+Comma".action."consume-window-into-column" = [ ];
        "Mod+Shift+Slash".action."show-hotkey-overlay" = [ ];
        "Mod+Alt+R".action."switch-preset-column-width-back" = [ ];
      };
    };

  # Format args list into KDL quotes: [ "dms" "ipc" "call" ] -> '"dms" "ipc" "call"'
  formatKdlArgs =
    args:
    lib.concatStringsSep " " (map (a: ''"${builtins.replaceStrings [ "\"" ] [ "\\\"" ] a}"'') args);

  # Generate clean KDL text for dms/binds.kdl
  generateDmsBindsKdl =
    {
      desktopShell ? "dms",
      hdr ? false,
      terminalCommand,
      emojiCommand ? "smile",
    }:
    let
      binds = getNiriBinds {
        inherit
          desktopShell
          hdr
          terminalCommand
          emojiCommand
          ;
      };

      formatBindKdl =
        key: val:
        let
          flags =
            (lib.optionalString (val ? allow-when-locked && val.allow-when-locked) " allow-when-locked=true")
            + (lib.optionalString (val ? allow-inhibiting && !val.allow-inhibiting) " allow-inhibiting=false")
            + (lib.optionalString (val ? repeat && !val.repeat) " repeat=false")
            + (lib.optionalString (val ? cooldown-ms) " cooldown-ms=${toString val.cooldown-ms}")
            + (lib.optionalString (
              val ? hotkey-overlay.title
            ) " hotkey-overlay-title=\"${val.hotkey-overlay.title}\"");

          actionName = builtins.head (builtins.attrNames val.action);
          actionArgs = val.action.${actionName};

          actionBody =
            if actionName == "spawn" then
              "spawn ${formatKdlArgs actionArgs};"
            else if actionName == "spawn-sh" then
              "spawn-sh \"${builtins.replaceStrings [ "\"" ] [ "\\\"" ] (builtins.head actionArgs)}\";"
            else if actionArgs == [ ] then
              "${actionName};"
            else
              "${actionName} ${
                lib.concatStringsSep " " (
                  map (a: if builtins.isString a then ''"${a}"'' else toString a) actionArgs
                )
              };";
        in
        "    ${key}${flags} { ${actionBody} }";

      bindLines = lib.concatStringsSep "\n" (lib.mapAttrsToList formatBindKdl binds);
    in
    ''
      binds {
      ${bindLines}
      }

      recent-windows {
          binds {
              Mod+Tab         { next-window; }
              Mod+Shift+Tab   { previous-window; }
              Mod+grave       { next-window     filter="app-id"; }
              Mod+Shift+grave { previous-window filter="app-id"; }
          }
      }
    '';
in
{
  inherit
    getNiriBinds
    generateDmsBindsKdl
    ;
}
