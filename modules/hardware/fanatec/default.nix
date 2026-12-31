{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.fanatec;
  fanatecDir = "/home/yi/.config/fanatec";
  profileDir = "${fanatecDir}/profiles";
  seedDir = ../../../hosts/yitaishi/fanatec;
  source = (pkgs.callPackage ../../../nix/sources/generated.nix { }).hid-fanatecff;
  # nixpkgs ships 0.2.3; track gotzl/hid-fanatecff master for 0.3.x+ HIDRAW
  # simulation descriptor (#22), uaccess 71-fanatec.rules (#190/#195), CSL DD
  # 8-bit damper guard (#198), periodic PID FFB (#201), and SHO on/off.
  # Drop once nixpkgs catches up past 0.3.2 + post-0.3.2 fixes.
  hid-fanatecff = config.boot.kernelPackages.hid-fanatecff.overrideAttrs {
    version = "unstable-${source.date}-${builtins.substring 0 7 source.version}";
    inherit (source) src;
    postPatch = ''
      substituteInPlace 71-fanatec.rules \
        --replace-fail '/usr/bin/evdev-joystick' '${lib.getExe' pkgs.linuxconsoletools "evdev-joystick"}' \
        --replace-fail '/bin/sh' '${lib.getExe pkgs.bashNonInteractive}'
    '';
    postInstall = ''
      install -Dm644 71-fanatec.rules \
        "$out/lib/udev/rules.d/71-fanatec.rules"
    '';
  };
in
{
  options.hardware.fanatec.enable = lib.mkEnableOption "Fanatec CSL DD profiles";

  config = lib.mkIf cfg.enable {

    boot.extraModulePackages = [ hid-fanatecff ];
    services.udev.packages = [ hid-fanatecff ];
    # 71-fanatec.rules assigns GROUP="games" on hidraw and sysfs tuning/LED nodes.
    users.groups.games = { };

    systemd.tmpfiles.rules = [
      "d ${fanatecDir} 0755 yi yi -"
      "d ${profileDir} 0755 yi yi -"
      "C ${fanatecDir}/current-profile 0644 yi yi - ${seedDir}/current-profile"
      "C ${profileDir}/ams2.env 0644 yi yi - ${seedDir}/ams2.env"
      "C ${profileDir}/beamng.env 0644 yi yi - ${seedDir}/beamng.env"
    ];

    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="ftec_tuning", ATTRS{idVendor}=="0eb7", ATTRS{idProduct}=="0020", TAG+="systemd", ENV{SYSTEMD_WANTS}="fanatec-tuning.service"
    '';

    systemd.services.fanatec-tuning = {
      description = "Apply Fanatec CSL DD tuning";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "fanatec-tuning";
            runtimeInputs = [ pkgs.coreutils ];
            text = ''
              set -eu

              pointerFile="${fanatecDir}/current-profile"
              [ -r "$pointerFile" ] || exit 0

              profileFile="${profileDir}/$(tr -d '[:space:]' < "$pointerFile").env"
              [ -r "$profileFile" ] || exit 0

              declare -A attrs=()
              while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                "" | \#*) continue ;;
                export\ *=*) line="''${line#export }" ;;
                esac
                case "$line" in
                *=*)
                  key="''${line%%=*}"
                  val="''${line#*=}"
                  key="''${key#"''${key%%[![:space:]]*}"}"
                  key="''${key%"''${key##*[![:space:]]}"}"
                  val="''${val#"''${val%%[![:space:]]*}"}"
                  val="''${val%"''${val##*[![:space:]]}"}"
                  case "$val" in
                  \"*\") val="''${val#\"}" && val="''${val%\"}" ;;
                  \'*\') val="''${val#\'}" && val="''${val%\'}" ;;
                  esac
                  [ -n "$key" ] && attrs["$key"]="$val"
                  ;;
                esac
              done <"$profileFile"

              for dev in \
                /sys/module/hid_fanatec/drivers/hid:fanatec/0003:0EB7:0020.*/ftec_tuning/* \
                /sys/module/hid_fanatec/drivers/hid:fanatec/0003:0EB7:0020.*/tuning_menu
              do
                [ -d "$dev" ] || continue

                # Event-driven init populates SLOT asynchronously; driver rejects
                # writes with -EINVAL until the base reports initial tuning data.
                i=0
                while [ "$i" -lt 50 ]; do
                  slot=$(cat "$dev/SLOT" 2>/dev/null || true)
                  [ -n "$slot" ] && [ "$slot" != "-1" ] && break
                  sleep 0.1
                  i=$((i + 1))
                done

                for attr in SLOT SEN FF SHO BLI FFS DRI FOR SPR DPR NDP NFR brF FEI ACP INT NIN FUL; do
                  value="''${attrs[$attr]-}"
                  [ -n "$value" ] || continue
                  [ -e "$dev/$attr" ] || continue
                  printf '%s' "$value" > "$dev/$attr"
                  # Work around gotzl/hid-fanatecff#202: rapid writes race with the
                  # base's 1.3-4.1 ms status report overwriting ftec_tuning_data.
                  sleep 0.05
                done
              done
            '';
          }
        );
      };
    };
  };
}
