{
  lib,
  writeShellApplication,
  mkpasswd,
  jq,
  openssl,
  sops,
}:
let
  registry = import ./keys.nix;
  passwords = import ./passwords.nix;
in
writeShellApplication {
  name = "mk-passwd";
  runtimeInputs = [
    mkpasswd
    jq
    openssl
    sops
  ];
  inheritPath = false;
  runtimeEnv = {
    GANG_CIPHER_HOSTS = lib.concatStringsSep " " registry.gangCipherHosts;
    LOCAL_CIPHER = registry.paths.sopsDefaultFile;
    SOPS_AGE_KEY_FILE = registry.paths.sopsAgePqKey;
    GENERATED_TARGETS = passwords.generatedTargets;
    PASSWORD_TARGETS = passwords.targetArgs;
    PASSWORD_USAGE = passwords.usage;
  };
  text = builtins.readFile ./scripts/sops/mk-passwd.sh;
}
