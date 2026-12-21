{
  keyboardProfile ? "us",
  inputs,
  monitors ? [ ],
  animationRate ? null,
  stateVersion,
  enableWorkd ? false,
}:
{
  useGlobalPkgs = true;
  useUserPackages = true;
  overwriteBackup = true;
  backupFileExtension = "bkp";
  extraSpecialArgs = {
    inherit
      inputs
      stateVersion
      ;
    theme = import ./theme.nix;
  };

  sharedModules = [
    (
      {
        osConfig ? null,
        lib,
        ...
      }:
      let
        os = lib.defaultTo { } osConfig;
        osDesktop = os.desktop or { };
      in
      {
        home = {
          backupFileExtension = "bkp";
          overwriteBackup = true;
        };

        desktop = {
          monitors = osDesktop.monitors or monitors;
          keyboard = osDesktop.keyboard or keyboardProfile;
        }
        // builtins.intersectAttrs {
          mouse = null;
          hdr = null;
          animationRate = null;
        } osDesktop
        // lib.optionalAttrs (animationRate != null) {
          inherit animationRate;
        };
      }
      // builtins.intersectAttrs {
        host = null;
        serverMode = null;
      } os
    )
  ];

  users = {
    yi = {
      imports = [ ../users/home/yijia.nix ];
      home.stateVersion = stateVersion;
    };
    root = {
      imports = [ ../users/home/root.nix ];
      home.stateVersion = stateVersion;
    };
  }
  // (
    if enableWorkd then
      {
        workd = {
          imports = [ ../users/home/workd.nix ];
          home.stateVersion = stateVersion;
        };
      }
    else
      { }
  );
}
