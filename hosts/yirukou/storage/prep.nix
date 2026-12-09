# Deploy 1 (Prep) storage configuration for yirukou's impermanence migration
# (docs/src/plans/impermanence-yirukou-plan.md, Decision 4): keeps the
# existing Ext4 root active, pre-creates absent optional persisted files via
# tmpfiles, and stages /keys + logs the pre-cutover baseline in a guarded
# oneshot. Replaced by ./default.nix in Deploy 2 and deleted in Deploy 3.
{
  lib,
  pkgs,
  ...
}:
let
  rootDevice = "/dev/disk/by-uuid/685d4cb2-aba3-44d5-b9ba-20a9692ff385";
in
{
  fileSystems."/" = {
    device = rootDevice;
    fsType = "ext4";
  };

  # impermanence's mount-file.bash never creates a missing source (symlinks
  # instead of binding); `f` creates absent files without truncating existing
  # ones.
  systemd.tmpfiles.rules = [
    "f /var/lib/logrotate.status 0644 root root -"
    "f /root/.bash_history 0600 root root -"
    "f /home/yi/.bash_history 0600 yi yi -"
  ];

  systemd.services.yirukou-impermanence-prep = {
    description = "Stage /keys and verify preconditions before yirukou impermanence cutover";
    wantedBy = [ "multi-user.target" ];
    after = [
      "local-fs.target"
      "systemd-tmpfiles-setup.service"
      "systemd-tmpfiles-resetup.service"
      "sysinit-reactivation.target"
      "tailscaled.service"
    ];
    unitConfig.ConditionPathIsMountPoint = "!/persist";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${
        lib.getExe (
          pkgs.writeShellApplication {
            name = "yirukou-impermanence-prep";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.diffutils
              pkgs.jq
              pkgs.rsync
              pkgs.tailscale
              pkgs.util-linux
            ];
            text = builtins.readFile ./prep.sh;
          }
        )
      } ${lib.escapeShellArg rootDevice}";
    };
  };
}
