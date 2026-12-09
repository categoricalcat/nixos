{ ... }:

{
  imports = [ ../../modules/boot-common.nix ];

  boot = {
    loader.systemd-boot.configurationLimit = 10;
    # Deploy 2 cutover generation only (impermanence plan, Decision 9): console
    # stage-1 shell if initrd enters emergency.target; removed in Deploy 3.
    initrd.systemd.emergencyAccess = true;
  };
}
