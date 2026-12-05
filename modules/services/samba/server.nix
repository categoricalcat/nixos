_:

let
  addresses = import ../../addresses.nix;
  lanCidr = addresses.hosts.yirukou.network.lan.ipv4.cidr;
  lanCidr6 = addresses.hosts.yirukou.network.lan.ipv6.cidr;

  sambaHardening = {
    NoNewPrivileges = true;
    ProtectSystem = "full";
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectKernelLogs = true;
    ProtectKernelModules = true;
    ProtectKernelTunables = true;
    ProtectControlGroups = true;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK"
    ];
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
  };
in
{
  services.samba = {
    enable = true;
    openFirewall = false;
    nmbd.enable = true;
    # Local standalone user auth (`valid users = "yi"`); AD/domain winbind is unused.
    winbindd.enable = false;

    settings = {
      global = {
        "hosts allow" = "${lanCidr} ${lanCidr6} 127.0.0.1 localhost ::1";
        "hosts deny" = "0.0.0.0/0";
        "load printers" = "no";
        "printing" = "bsd";
        "server min protocol" = "SMB3_11";
        "server smb encrypt" = "required";
        "server smb3 encryption algorithms" = "AES-256-GCM, AES-256-CCM";
      };

      share = {
        path = "/srv/shares/share";
        "read only" = "no";
        "valid users" = "yi";
        "create mask" = "0664";
        "directory mask" = "0775";
      };

      "the.files" = {
        path = "/srv/shares/the.files";
        "read only" = "no";
        "valid users" = "yi";
        "create mask" = "0664";
        "directory mask" = "0775";
      };
    };
  };

  services.samba-wsdd = {
    enable = true;
    openFirewall = false;
  };

  systemd = {
    services = {
      # smbd serves `/srv/shares/the.files` (bind-mounted from `/home/yi/the.files`),
      # so ProtectHome stays unset there while nmbd masks `/home`.
      samba-smbd.serviceConfig = sambaHardening;
      samba-nmbd.serviceConfig = sambaHardening // {
        ProtectHome = true;
      };
    };
    tmpfiles.rules = [
      "d /srv/shares 0755 root root -"
      "d /srv/shares/share 0775 yi yi -"
    ];
  };

  fileSystems."/srv/shares/the.files" = {
    device = "/home/yi/the.files";
    fsType = "none";
    options = [ "bind" ];
  };

}
