{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Shell-agnostic battery sync for both DMS and Noctalia, triggered at session
  # start and via kernel inotify on `/run/tlp/last_pwr` (0 resident memory):
  # - Disables 2.8K Umbriel blur, shadow shaders, and animations while unplugged
  #   or on `power-saver` (`2`), keeping Xe2 `gt0` in `gt-c6`; restores on AC.
  # - Turns off `tpacpi::kbd_backlight` when unplugged.
  # - Soft-blocks unconnected Bluetooth via `rfkill` so `btintel_pcie`
  #   (`0000:00:14.7`) stops firing ~20 MSI-X IRQs/s while idle.
  powerSync = lib.getExe (
    pkgs.writeShellApplication {
      name = "yixiaoqing-power-sync";
      runtimeInputs = [
        config.programs.umbriel.package
        pkgs.bluez
        pkgs.brightnessctl
        pkgs.coreutils
        pkgs.util-linux
      ];
      text = ''
        online=1
        if [[ -r /sys/class/power_supply/AC/online ]]; then
          online="$(</sys/class/power_supply/AC/online)"
        fi
        tlp_profile=""
        if [[ -r /run/tlp/last_pwr ]]; then
          read -r tlp_profile _ </run/tlp/last_pwr || true
        fi

        for _ in 1 2 3 4 5; do
          umbriel outputs >/dev/null 2>&1 && break
          sleep 0.2
        done

        if [[ "$online" == "0" || "$tlp_profile" == "2" || "''${NOCTALIA_POWER_PROFILE:-}" == "power-saver" ]]; then
          umbriel config set appearance.blur.enabled false || true
          umbriel config set appearance.shadow.enabled false || true
          umbriel config set animation.enabled false || true

          if [[ "$online" == "0" ]]; then
            brightnessctl --device=tpacpi::kbd_backlight --quiet set 0 || true
          fi

          if [[ -z "$(bluetoothctl devices Connected 2>/dev/null || true)" ]]; then
            bluetoothctl power off >/dev/null 2>&1 || true
            rfkill block bluetooth || true
          fi
        else
          umbriel config unset appearance.blur.enabled || true
          umbriel config unset appearance.shadow.enabled || true
          umbriel config unset animation.enabled || true
        fi
      '';
    }
  );

  # Both DMS (`bluez/manager.go`) and Noctalia (`bluetooth_service.cpp`) clear
  # `rfkill` when powering Bluetooth ON, but only set BlueZ `Powered = false`
  # when turning it OFF — leaving Lunar Lake `btintel_pcie` active in `D0`.
  # Block `rfkill` whenever `org.bluez.Adapter1` transitions to `Powered=false`.
  btRfkillWatch = lib.getExe (
    pkgs.writeShellApplication {
      name = "yixiaoqing-bt-rfkill";
      runtimeInputs = [
        pkgs.bluez
        pkgs.coreutils
        pkgs.glib
        pkgs.gnugrep
        pkgs.util-linux
      ];
      text = ''
        gdbus monitor --system --dest org.bluez | while IFS= read -r line; do
          if [[ "$line" == *"'org.bluez.Adapter1'"* && "$line" == *"'Powered': <false>"* ]]; then
            sleep 0.5
            if bluetoothctl show 2>/dev/null | grep -q "Powered: no"; then
              rfkill block bluetooth || true
            fi
          fi
        done
      '';
    }
  );
in
{
  # Lenovo DYTC (`thinkpad_acpi` + `proc_thermal_pci`) manages Lunar Lake
  # thermals and keeps fans passive in `low-power`; `thinkfan` polled the EC
  # every 5s (16 `gpe6E` interrupts/poll) and `thermald` exits unsupported.
  services = {
    upower.enable = true;

    logind.settings.Login = {
      HandleLidSwitch = "suspend";
      HandleLidSwitchDocked = "suspend";
      HandleLidSwitchExternalPower = "suspend";
    };
  };

  powerManagement = {
    enable = true;
    powertop.enable = false;
  };

  systemd.targets = {
    sleep.enable = true;
    suspend.enable = true;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  home-manager.users.yi = lib.mkMerge [
    {
      # Suppress Valent's global `/etc/xdg/autostart` daemon on battery login;
      # Valent remains installed for manual launch.
      xdg.configFile."autostart/ca.andyholmes.Valent-autostart.desktop".text = ''
        [Desktop Entry]
        Type=Application
        Name=Valent
        Hidden=true
      '';

      systemd.user = {
        services = {
          yixiaoqing-power-sync = {
            Unit = {
              Description = "Sync Umbriel effects, keyboard LED, and Bluetooth rfkill with power state";
              After = [
                "graphical-session.target"
                "dms.service"
                "noctalia.service"
              ];
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = powerSync;
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };

          yixiaoqing-bt-rfkill = {
            Unit = {
              Description = "Soft-block Bluetooth rfkill when BlueZ Adapter1 powers off";
              After = [ "graphical-session.target" ];
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              ExecStart = btRfkillWatch;
              Restart = "on-failure";
              RestartSec = 2;
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };
        };

        paths.yixiaoqing-power-sync = {
          Unit = {
            Description = "Watch TLP profile/AC state changes for Umbriel power sync";
            PartOf = [ "graphical-session.target" ];
          };
          Path.PathChanged = "/run/tlp/last_pwr";
          Install.WantedBy = [ "graphical-session.target" ];
        };
      };
    }

    (lib.mkIf (config.desktop.shell == "noctalia") {
      programs.noctalia.settings = {
        hooks =
          lib.genAttrs [
            "started"
            "battery_discharging"
            "battery_charging"
            "battery_plugged"
            "power_profile_changed"
          ] (_: powerSync)
          // {
            bluetooth_disabled = "${lib.getExe' pkgs.util-linux "rfkill"} block bluetooth";
          };

        idle.behavior = {
          screen-off = {
            enabled = true;
            timeout = 180.0;
            locked_timeout = 30.0;
          };
          lock = {
            enabled = true;
            timeout = 300.0;
          };
          lock-and-suspend = {
            enabled = true;
            timeout = 600.0;
            locked_timeout = 180.0;
          };
        };

        # Cut bar-driven Xe2/PSR2 wakeups, spectrum/marquee animations, and minute NVMe writes.
        control_center.media.show_visualizer = false;
        shell.screen_time_enabled = false;
        weather.effects = false;
        widget.media = {
          audio_spectrum = false;
          title_scroll = "none";
        };
        system.monitor = {
          cpu_poll_seconds = 15.0;
          memory_poll_seconds = 15.0;
          network_poll_seconds = 15.0;
          disk_poll_seconds = 60.0;
        };
      };
    })

    (lib.mkIf (config.desktop.shell == "dms") {
      programs.dank-material-shell = {
        enableAudioWavelength = false;
        settings = {
          batteryMonitorTimeout = 180;
          batteryPostLockMonitorTimeout = 30;
          batteryLockTimeout = 300;
          batterySuspendTimeout = 600;
          acMonitorTimeout = 600;
          acPostLockMonitorTimeout = 60;
          acLockTimeout = 900;
          acSuspendTimeout = 0;
          batteryChargeLimit = 80;
          batteryAutoPowerSaver = true;
          audioVisualizerEnabled = false;
          scrollTitleEnabled = false;
          wellbeingEnabled = false;
        };
      };
    })
  ];

  environment.systemPackages = [
    pkgs.powertop
    pkgs.powerstat
  ];
}
