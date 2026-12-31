{
  pkgs,
  lib,
  config,
  ...
}:

{
  imports = [
    ../../modules/options/host.nix
    ../../modules/options/server-mode.nix
    ../../modules/options/desktop.nix
    ./common.nix
    ../programs/opencode.nix
    ../../modules/services/ai/dsh/home.nix
  ];

  host = {
    desktopEnvironment = lib.mkDefault null;
    desktopShell = lib.mkDefault null;
    vr = lib.mkDefault false;
  };

  serverMode = {
    headless = lib.mkDefault (config.host.desktopEnvironment == null);
  };

  desktop = {
    keyboard = lib.mkDefault "us";
    monitors = lib.mkDefault [ ];
  };

  home = {
    username = lib.mkDefault "workd";
    homeDirectory = lib.mkDefault (
      if pkgs.stdenv.hostPlatform.isDarwin then "/Users/workd" else "/home/workd"
    );

    packages = (with pkgs; [ nodejs_26 ]) ++ (import ../../nix/cli-tools.nix { inherit pkgs; });
  };
}
