{ lib, bindings }:

let
  toNiriKey =
    keyStr:
    let
      parts = lib.splitString "," keyStr;
      modsPart = lib.elemAt parts 0;
      keyPart = lib.elemAt parts 1;
      modMap = {
        "SUPER" = "Mod";
        "CTRL" = "Ctrl";
        "ALT" = "Alt";
        "SHIFT" = "Shift";
      };
      specialKeys = {
        "space" = "Space";
        "period" = "Period";
        "comma" = "Comma";
        "slash" = "Slash";
        "equal" = "Equal";
        "minus" = "Minus";
        "bracketleft" = "BracketLeft";
        "bracketright" = "BracketRight";
        "return" = "Return";
        "delete" = "Delete";
        "backspace" = "BackSpace";
        "escape" = "Escape";
        "tab" = "Tab";
      };
      mods = lib.filter (m: m != "" && m != "none") (lib.splitString "+" modsPart);
      niriMods = map (m: modMap.${m} or m) mods;
      keyUpper =
        specialKeys.${lib.toLower keyPart}
        or (if lib.stringLength keyPart == 1 then lib.toUpper keyPart else keyPart);
      allParts = niriMods ++ [ keyUpper ];
    in
    lib.concatStringsSep "+" allParts;

  # Umbriel parses Niri chord syntax with case-insensitive keysyms, so one spelling serves both;
  # each generator maps the intents to its own actions.
  keys = {
    "Mod+T" = "terminal";
    "Mod+Return" = "terminal";
    ${toNiriKey (lib.head bindings.zellijInbox.keys)} = "zellijInbox";
    ${toNiriKey (lib.head bindings.zellijSessions.keys)} = "zellijSessions";
    "Mod+Period" = "emojiPicker";
    "Mod+Escape" = "toggleShortcutsInhibit";
    "Mod+Shift+P" = "powerOffMonitors";
    "Mod+Alt+L" = "lockScreen";
    "Mod+Alt+S" = "orca";

    # Focus column / window
    "Mod+Left" = "focusColumnLeft";
    "Mod+Right" = "focusColumnRight";
    "Mod+Up" = "focusWindowUp";
    "Mod+Down" = "focusWindowDown";
    "Mod+H" = "focusColumnLeft";
    "Mod+L" = "focusColumnRight";
    "Mod+K" = "focusWindowUp";
    "Mod+J" = "focusWindowDown";

    # Move column / window
    "Mod+Shift+Left" = "moveColumnLeft";
    "Mod+Shift+Right" = "moveColumnRight";
    "Mod+Shift+Up" = "moveWindowUp";
    "Mod+Shift+Down" = "moveWindowDown";
    "Mod+Shift+H" = "moveColumnLeft";
    "Mod+Shift+L" = "moveColumnRight";
    "Mod+Shift+K" = "moveWindowUp";
    "Mod+Shift+J" = "moveWindowDown";

    # Column first / last
    "Mod+Home" = "focusColumnFirst";
    "Mod+End" = "focusColumnLast";
    "Mod+Ctrl+Home" = "moveColumnToFirst";
    "Mod+Ctrl+End" = "moveColumnToLast";

    # Monitor navigation
    "Mod+Ctrl+Left" = "focusMonitorLeft";
    "Mod+Ctrl+Right" = "focusMonitorRight";
    "Mod+Ctrl+H" = "focusMonitorLeft";
    "Mod+Ctrl+L" = "focusMonitorRight";
    "Mod+Ctrl+K" = "focusMonitorUp";
    "Mod+Ctrl+J" = "focusMonitorDown";

    # Move column to monitor
    "Mod+Shift+Ctrl+Left" = "moveColumnToMonitorLeft";
    "Mod+Shift+Ctrl+Right" = "moveColumnToMonitorRight";
    "Mod+Shift+Ctrl+Up" = "moveColumnToMonitorUp";
    "Mod+Shift+Ctrl+Down" = "moveColumnToMonitorDown";
    "Mod+Shift+Ctrl+H" = "moveColumnToMonitorLeft";
    "Mod+Shift+Ctrl+L" = "moveColumnToMonitorRight";
    "Mod+Shift+Ctrl+K" = "moveColumnToMonitorUp";
    "Mod+Shift+Ctrl+J" = "moveColumnToMonitorDown";

    # Workspace navigation
    "Mod+Page_Down" = "focusWorkspaceDown";
    "Mod+Page_Up" = "focusWorkspaceUp";
    "Mod+U" = "focusWorkspaceDown";
    "Mod+I" = "focusWorkspaceUp";

    # Move column to workspace
    "Mod+Ctrl+Page_Down" = "moveColumnToWorkspaceDown";
    "Mod+Ctrl+Page_Up" = "moveColumnToWorkspaceUp";
    "Mod+Ctrl+Down" = "moveColumnToWorkspaceDown";
    "Mod+Ctrl+Up" = "moveColumnToWorkspaceUp";
    "Mod+Ctrl+U" = "moveColumnToWorkspaceDown";
    "Mod+Ctrl+I" = "moveColumnToWorkspaceUp";

    # Move workspace
    "Mod+Shift+Page_Down" = "moveWorkspaceDown";
    "Mod+Shift+Page_Up" = "moveWorkspaceUp";
    "Mod+Shift+U" = "moveWorkspaceDown";
    "Mod+Shift+I" = "moveWorkspaceUp";

    # Layout
    "Mod+R" = "cyclePresetWidth";
    "Mod+Shift+R" = "cyclePresetHeight";
    "Mod+C" = "centerColumn";
    "Mod+Ctrl+F" = "expandColumn";
    "Mod+Minus" = "shrinkWidth";
    "Mod+Equal" = "growWidth";
    "Mod+Shift+Minus" = "shrinkHeight";
    "Mod+Shift+Equal" = "growHeight";
    "Mod+BracketLeft" = "consumeOrExpelLeft";
    "Mod+BracketRight" = "consumeOrExpelRight";
    "Mod+W" = "toggleTabbed";

    # Window state
    "Mod+Q" = "closeWindow";
    "Mod+F" = "fullscreen";
    "Mod+Shift+F" = "maximize";
    "Mod+Shift+Space" = "toggleFloating";
    "Mod+Shift+T" = "toggleFloating";
    "Mod+Shift+V" = "switchFloatingFocus";
    "Mod+O" = "toggleOverview";
    "Alt+Tab" = "toggleOverview";
    "Alt+Shift+Tab" = "toggleOverview";
    "Mod+Shift+E" = "quit";
    "Ctrl+Alt+Delete" = "quit";

    # Audio and brightness
    XF86AudioRaiseVolume = "volumeUp";
    XF86AudioLowerVolume = "volumeDown";
    XF86AudioMute = "volumeMute";
    XF86AudioMicMute = "micMute";
    F12 = "micMute";
    XF86AudioPlay = "mediaPlay";
    XF86AudioPause = "mediaPlay";
    XF86AudioPrev = "mediaPrev";
    XF86AudioNext = "mediaNext";
    XF86MonBrightnessUp = "brightnessUp";
    XF86MonBrightnessDown = "brightnessDown";
    XF86TouchpadToggle = "toggleTouchpad";

    # Screenshots
    Print = "screenshotInteractive";
    "Mod+Shift+S" = "screenshotInteractive";
    XF86Launch1 = "screenshotInteractive";
    "Ctrl+Print" = "screenshotFull";
    "Ctrl+XF86Launch1" = "screenshotFull";
    "Alt+Print" = "screenshotWindow";
    "Alt+XF86Launch1" = "screenshotWindow";
  };

  # Modifiers -> wheel direction -> intent; generators supply their wheel key prefix.
  wheel = {
    Mod = {
      Down = "focusColumnRight";
      Up = "focusColumnLeft";
      Right = "focusColumnRight";
      Left = "focusColumnLeft";
    };
    "Mod+Ctrl" = {
      Down = "moveColumnRight";
      Up = "moveColumnLeft";
      Right = "moveColumnRight";
      Left = "moveColumnLeft";
    };
    "Mod+Shift" = {
      Down = "focusWorkspaceDown";
      Up = "focusWorkspaceUp";
    };
    "Mod+Ctrl+Shift" = {
      Down = "moveColumnToWorkspaceDown";
      Up = "moveColumnToWorkspaceUp";
    };
  };

  # Key -> shell app commands in precedence order; the first non-null one is bound.
  apps = {
    "Alt+Space" = [ "launcher" ];
    "Mod+Space" = [ "launcherBar" ];
    "Mod+V" = [ "clipboard" ];
    "Mod+Comma" = [ "settings" ];
    "Mod+Ctrl+N" = [ "notifications" ];
    "Mod+N" = [
      "notepad"
      "notifications"
    ];
    "Mod+Shift+N" = [ "notepadExpand" ];
    "Mod+Y" = [ "wallpapers" ];
    "Mod+X" = [ "powerMenu" ];
    "Mod+P" = [ "displayProfile" ];
    "Mod+Shift+Slash" = [ "keybindsHelp" ];
    "Mod+Shift+W" = [ "windowRules" ];
    "Mod+M" = [
      "mediaDashboard"
      "taskManager"
    ];
    "Ctrl+Alt+M" = [ "taskManager" ];
    "Mod+A" = [ "controlCenter" ];
    "Mod+D" = [ "dash" ];
    "Mod+Shift+C" = [ "colorPicker" ];
    "Mod+Alt+N" = [ "nightMode" ];
    "Mod+Alt+I" = [ "idleInhibit" ];
    "Mod+Alt+R" = [ "workspaceRename" ];
  };
in
{
  bindIntents = actions: extraKeys: lib.mapAttrs (_: intent: actions.${intent}) (keys // extraKeys);

  workspaceBinds =
    { focus, move }:
    lib.mergeAttrsList (
      map (n: {
        "Mod+${toString n}" = focus n;
        "Mod+Shift+${toString n}" = move n;
        "Mod+Ctrl+${toString n}" = move n;
      }) (lib.range 1 9)
    );

  wheelBinds =
    { prefix, action }:
    lib.concatMapAttrs (
      mods: lib.mapAttrs' (dir: intent: lib.nameValuePair "${mods}+${prefix}${dir}" (action intent))
    ) wheel;

  appBinds =
    {
      app,
      spawn,
      fallbacks,
    }:
    lib.filterAttrs (_: bind: bind != null) (
      lib.mapAttrs (
        key: names:
        let
          name = lib.findFirst (n: (app.${n} or null) != null) null names;
        in
        if name != null then spawn name app.${name} else fallbacks.${key} or null
      ) apps
    );
}
