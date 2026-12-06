{
  config,
  lib,
  ...
}:
let
  keys = import ../../../secrets/keys.nix;
  crypto = import ../../../modules/services/ssh/crypto.nix;
  allAddresses = import ../../../modules/addresses.nix;
  dynamicSshConfig = import ../../../modules/services/ssh/dynamic.nix {
    inherit lib allAddresses keys;
  };
in
{
  services.ssh-agent.enable = true;

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    settings = {
      "*" = {
        KexAlgorithms = crypto.kexAlgorithms;
        Ciphers = crypto.ciphers;
        MACs = crypto.macs;
        HostKeyAlgorithms = crypto.signatureAlgorithms;
        PubkeyAcceptedAlgorithms = crypto.signatureAlgorithms;
        AddKeysToAgent = if config.serverMode.headless then "15m" else "yes";
        IdentityFile = [
          "~/.ssh/id_ed25519"
          "~/.ssh/id_git_ed25519"
        ];
      };
    };

    extraConfig = builtins.readFile ../../assets/dotfiles/ssh/config + ''
      ${dynamicSshConfig}
    '';
  };
}
