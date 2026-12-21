# yirukou storage layout: tmpfs root wiped every boot, the whole existing
# Ext4 disk mounted at /persist, and the initrd-critical binds declared as
# fileSystems so the fstab generator emits
# x-systemd.requires-mounts-for=/sysroot/persist (the initrd mounts them in
# order, before impermanence's stage-2 persistence).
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

  # logrotate replaces its state file via atomic rename (.tmp -> status),
  # which fails with EBUSY on a single-file bind mount; keep it inside a
  # persisted directory instead (0750 + logrotate's UMask=0027 also satisfies
  # logrotate's non-world-readable lock check).
  services.logrotate.extraArgs = [
    "--state"
    "/var/lib/logrotate/status"
  ];

  # Enforce that legacy pre-cutover /persist/persist (duplicate keys) and the
  # superseded single-file logrotate status never linger on /persist.
  systemd.tmpfiles.rules = [
    "R /persist/persist - - - -"
    "r /persist/var/lib/logrotate.status - - - -"
  ];

  environment.persistence."/persist" = {
    directories = [
      "/var/lib/acme"
      {
        directory = "/var/lib/ai-ssh";
        user = "yi";
        group = "yi";
        mode = "0700";
      }
      {
        directory = "/var/lib/logrotate";
        mode = "0750";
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
      "/var/lib/systemd/random-seed"
    ];
    users.yi = {
      directories = [
        {
          directory = ".ssh";
          mode = "0700";
        }
        {
          directory = ".config/google-authenticator";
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
          directory = ".config/google-authenticator";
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
