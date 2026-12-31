{
  lib,
  writeShellApplication,
  mkpasswd,
  jq,
  sops,
}:
let
  registry = import ./keys.nix;
in
writeShellApplication {
  name = "mk-passwd";
  runtimeInputs = [
    mkpasswd
    jq
    sops
  ];
  inheritPath = false;
  runtimeEnv = {
    GANG_CIPHER_HOSTS = lib.concatStringsSep " " registry.gangCipherHosts;
    LOCAL_CIPHER = registry.paths.sopsDefaultFile;
    SOPS_AGE_KEY_FILE = registry.paths.sopsAgePqKey;
  };
  text = builtins.readFile ./scripts/sops/mk-passwd.sh;
}
