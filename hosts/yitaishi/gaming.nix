{
  pkgs,
  config,
  lib,
  ...
}:
let
  systemctl = "${config.systemd.package}/bin/systemctl";

  servicesToToggle = [
    "coolercontrold.service"
    "lactd.service"
  ];

  extensionsToToggle = [
    pkgs.gnomeExtensions.vitals.extensionUuid
  ];
in
{
  hardware.fanatec.enable = true;

  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          subject.user == "yi") {
        var unit = action.lookup("unit");
        if (unit == "coolercontrold.service" || unit == "lactd.service") {
          return polkit.Result.YES;
        }
      }
    });
  '';

  programs = {

    gamemode.settings = {
      custom = {
        start = "${pkgs.writeShellScript "gamemode-start" ''
          ${lib.concatMapStringsSep "\n" (svc: "${systemctl} stop ${svc} || true") servicesToToggle}
          ${lib.concatMapStringsSep "\n" (
            ext: "/run/current-system/sw/bin/gnome-extensions disable ${ext} || true"
          ) extensionsToToggle}
        ''}";
        end = "${pkgs.writeShellScript "gamemode-end" ''
          ${lib.concatMapStringsSep "\n" (svc: "${systemctl} start ${svc} || true") servicesToToggle}
          ${lib.concatMapStringsSep "\n" (
            ext: "/run/current-system/sw/bin/gnome-extensions enable ${ext} || true"
          ) extensionsToToggle}
        ''}";
      };
    };

    # VRR + HDR on the Steam gamescope session (240Hz VRR + HDR panels).
    steam.gamescopeSession = {
      enable = true;
      args = [
        "--adaptive-sync"
      ]
      ++ lib.optionals config.desktop.hdr [ "--hdr-enabled" ];
      env = {
        DXVK_HDR = if config.desktop.hdr then "1" else "0";
        ENABLE_GAMESCOPE_WSI = "1";
      };
    };

    gamescope.enableWsi = true;

    coolercontrol.enable = true;
  };

  # LACT owns /run/lactd.sock as root:wheel mode 0660. yi is not in wheel.
  # admin_user grants the socket to yi and leaves /etc/lact/config.yaml writable.
  # services.lact.settings would replace that file with a read-only symlink.
  systemd.services.lactd.preStart = ''
    cfg=/etc/lact/config.yaml
    if [ -f "$cfg" ] && ! ${lib.getExe pkgs.gnugrep} -Eq '^[[:space:]]*admin_user:' "$cfg"; then
      ${lib.getExe pkgs.gnused} -i '/^daemon:/a\  admin_user: yi' "$cfg"
    fi
  '';

  services = {
    lact.enable = true;

    wivrn = {
      enable = true;
      openFirewall = true;

      autoStart = false;

      highPriority = true;

      steam = {
        enable = true;
        importOXRRuntimes = true;
      };
    };

    # Workaround for upstream nixpkgs: wivrn.nix still sets obsolete
    # services.avahi.publish.{enable,userServices}. Force them to null to silence
    # the warning, and configure via services.avahi.settings instead.
    avahi = {
      publish.enable = lib.mkForce null;
      publish.userServices = lib.mkForce null;
      settings.publish = {
        disable-publishing = false;
        disable-user-service-publishing = false;
        publish-addresses = true;
      };
    };
  };

  environment.systemPackages = with pkgs; [
    (makeDesktopItem {
      name = "wivrn-server-toggle";
      desktopName = "Toggle WiVRn Server";
      exec = "${writeShellScript "toggle-wivrn" ''
        if ${systemd}/bin/systemctl --user is-active --quiet wivrn.service; then
          ${systemd}/bin/systemctl --user stop wivrn.service
          ${libnotify}/bin/notify-send "WiVRn" "Server stopped"
        else
          ${systemd}/bin/systemctl --user start wivrn.service
          ${libnotify}/bin/notify-send "WiVRn" "Server started"
        fi
      ''}";
      icon = "io.github.wivrn.wivrn";
      categories = [
        "Utility"
        "Network"
      ];
    })
    android-tools
  ];
}
