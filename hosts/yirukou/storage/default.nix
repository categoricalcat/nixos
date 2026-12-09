# yirukou storage layout (impermanence plan, Decisions 1-3/6): tmpfs root
# wiped every boot, the whole existing Ext4 disk mounted at /persist, and
# the initrd-critical binds declared as fileSystems so the fstab generator
# emits x-systemd.requires-mounts-for=/sysroot/persist (the initrd mounts
# them in order, before impermanence's stage-2 persistence). Not deployed
# until the maintenance window stages /keys and a --boot generation.
{ lib, ... }:
{
  fileSystems = {
    "/" = {
      device = "none";
      fsType = "tmpfs";
      options = [
        "defaults"
        "size=2G"
        "mode=755"
      ];
    };

    "/persist" = {
      device = "/dev/disk/by-uuid/685d4cb2-aba3-44d5-b9ba-20a9692ff385";
      fsType = "ext4";
      neededForBoot = true;
    };
  }
  //
    lib.genAttrs
      [
        "/nix"
        "/var/log"
        "/var/lib/nixos"
      ]
      (dir: {
        device = "/persist${dir}";
        fsType = "none";
        options = [ "bind" ];
        neededForBoot = true;
        depends = [ "/persist" ];
      });

  environment.persistence."/persist" = {
    directories = [
      "/var/lib/acme"
      {
        directory = "/var/lib/ai-ssh";
        user = "yi";
        group = "yi";
        mode = "0700";
      }
      "/var/lib/tailscale"
      # AdGuardHome, kea and vector keep data here; /var/lib/<name> is a
      # systemd-managed symlink into private/.
      {
        directory = "/var/lib/private";
        mode = "0700";
      }
      "/var/lib/unbound"
      "/var/lib/redis"
      "/var/lib/goaccess"
      "/var/lib/chrony"
      "/var/lib/systemd/coredump"
      "/var/lib/systemd/timers"
      "/var/lib/prometheus-node-exporter"
      "/var/cache/vulnix"
    ];
    files = [
      "/etc/machine-id"
      "/var/lib/logrotate.status"
      "/var/lib/systemd/random-seed"
    ];
    users.yi = {
      directories = [
        {
          directory = ".ssh";
          mode = "0700";
        }
        {
          directory = ".config/sops";
          mode = "0700";
        }
        "the.files"
      ];
      files = [ ".bash_history" ];
    };
    users.root = {
      directories = [
        {
          directory = ".ssh";
          mode = "0700";
        }
        {
          directory = ".config/sops";
          mode = "0700";
        }
      ];
      files = [ ".bash_history" ];
    };
  };
}
