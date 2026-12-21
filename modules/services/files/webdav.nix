{
  addresses,
  config,
  lib,
  pkgs,
  systemdHardening,
  ...
}:

let
  authDir = "dufs-auth";
  authEnv = "/run/${authDir}/env";

  buildAuthEnv = pkgs.writeShellApplication {
    name = "dufs-build-auth-env";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssl.bin
    ];
    text = ''
      user=""
      pass=""
      while IFS= read -r line || [ -n "$line" ]; do
        line=''${line%$'\r'}
        case "$line" in
          username=*) user=''${line#username=} ;;
          password=*) pass=''${line#password=} ;;
        esac
      done <"$CREDENTIALS_DIRECTORY/samba"

      if [ -z "$user" ] || [ -z "$pass" ]; then
        echo "samba/credentials/yi missing username or password" >&2
        exit 1
      fi

      hash=$(printf '%s\n' "$pass" | openssl passwd -6 -stdin)
      tmp="$RUNTIME_DIRECTORY/env.tmp"
      printf 'DUFS_AUTH=%s:%s@/:rw\n' "$user" "$hash" >"$tmp"
      mv -f "$tmp" "$RUNTIME_DIRECTORY/env"
    '';
  };
in
{
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = config.networking.hostName == "yifuwuqi";
          message = "modules/services/files/webdav.nix: may only be imported on yifuwuqi (serves /srv/shares behind yifuwuqi's local ingress)";
        }
      ];
    }
    (lib.mkIf config.services.dufs.enable {

      sops.secrets."samba/credentials/yi" = {
        restartUnits = [
          "dufs-auth.service"
          "dufs.service"
        ];
      };

      services.dufs = {
        user = "yi";
        group = "yi";
        servePath = "/srv/shares";
        bindAddresses = [ "127.0.0.1" ];
        port = addresses.services.webdav.port;
        openFirewall = false;
        environmentFile = authEnv;
        settings = {
          allow-upload = true;
          allow-delete = true;
          allow-search = true;
          allow-archive = true;
          allow-hash = true;
        };
      };

      systemd.services = {
        dufs-auth = {
          description = "Render SHA-512 crypt DUFS_AUTH from samba/credentials/yi";
          wantedBy = [ "dufs.service" ];
          before = [ "dufs.service" ];
          wants = [ "sops-install-secrets.service" ];
          after = [ "sops-install-secrets.service" ];
          serviceConfig = systemdHardening // {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe buildAuthEnv;
            LoadCredential = "samba:${config.sops.secrets."samba/credentials/yi".path}";
            RuntimeDirectory = authDir;
            RuntimeDirectoryMode = "0700";
            RuntimeDirectoryPreserve = true;
            UMask = "0077";
          };
        };

        dufs = {
          requires = [ "dufs-auth.service" ];
          partOf = [ "dufs-auth.service" ];
          after = [ "dufs-auth.service" ];
          unitConfig.RequiresMountsFor = [ "/srv/shares/the.files" ];
          serviceConfig = {
            # Upstream dufs.nix sets UMask=0077; match /srv/shares/share (0775 yi:yi)
            # so files uploaded over WebDAV stay group-writable across NFS.
            UMask = lib.mkForce "0002";
            InaccessiblePaths = [
              "${config.users.users.yi.home}/.ssh"
              "${config.users.users.yi.home}/.config/sops"
            ];
          };
        };
      };
    })
  ];
}
