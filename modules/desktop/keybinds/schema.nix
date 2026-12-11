_:

{
  # Shared desktop keybindings consumed across GNOME (modules/desktop/gnome/home.nix)
  # and the scrolling compositors (modules/desktop/keybinds/scrolling.nix).
  bindings = {
    terminal = {
      description = "Open Terminal";
      keys = [
        "SUPER,t"
        "SUPER,Return"
      ];
    };
    zellijInbox = {
      description = "Zellij Inbox";
      keys = [
        "SUPER,z"
      ];
    };
    zellijSessions = {
      description = "Zellij Sessions";
      keys = [
        "SUPER+SHIFT,z"
      ];
    };
    clipboard = {
      description = "Clipboard Manager";
      keys = [
        "SUPER,v"
      ];
    };
    emojiPicker = {
      description = "Emoji Picker";
      keys = [
        "SUPER,period"
      ];
    };
    closeWindow = {
      description = "Close Window";
      keys = [
        "SUPER,q"
        "SUPER,0"
      ];
    };
    focusNext = {
      description = "Focus Next Window";
      keys = [
        "SUPER,Tab"
      ];
    };
    focusPrev = {
      description = "Focus Previous Window";
      keys = [
        "SUPER+SHIFT,Tab"
      ];
    };
    screenshotInteractive = {
      description = "Screenshot: Interactive";
      keys = [
        "none,Print"
        "SUPER+SHIFT,s"
        "none,XF86Launch1"
      ];
    };
    micMute = {
      description = "Mute Microphone";
      keys = [
        "none,XF86AudioMicMute"
        "none,F12"
      ];
    };
  };
}
