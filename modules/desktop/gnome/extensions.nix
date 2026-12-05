{ pkgs, ... }:
[
  pkgs.gnomeExtensions.vitals
  # gnomeExtensions.gtile
  pkgs.gnomeExtensions.kimpanel
  # gnomeExtensions.paperwm
  pkgs.gnomeExtensions.pip-on-top
  pkgs.gnomeExtensions.impatience
  pkgs.gnomeExtensions.user-themes
  (pkgs.gnomeExtensions.mpris-label.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace players.js \
        --replace-fail "import Gio from 'gi://Gio';" "import Gio from 'gi://Gio'; import GioUnix from 'gi://GioUnix';" \
        --replace-fail "Gio.DesktopAppInfo" "GioUnix.DesktopAppInfo"
    '';
  }))
  (pkgs.gnomeExtensions.appindicator.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace trayIconsManager.js \
        --replace-fail "Util.Logger.warning" "Util.Logger.warn"
    '';
  }))
  pkgs.gnomeExtensions.dash-to-panel
  pkgs.gnomeExtensions.weather-oclock
  # this bitch crashing: gnomeExtensions.tiling-assistant
  pkgs.gnomeExtensions.clipboard-indicator
  pkgs.gnomeExtensions.vertical-workspaces
  pkgs.gnomeExtensions.switch-workspaces-on-active-monitor
]
