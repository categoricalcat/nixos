{
  config,
  lib,
  ...
}:
let
  keys = import ../../../secrets/keys.nix;
  crypto = import ../../../modules/services/identity/ssh/crypto.nix;
  allAddresses = import ../../../modules/addresses.nix;
  dynamicSshConfig = import ../../../modules/services/identity/ssh/dynamic.nix {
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
        # Mesh key first: silent host-to-hop auth where it is authorized.
        # The FIDO2 key is a fallback (yitaishi, root, forges) — regular ssh
        # keeps working on hosts where the token stub is absent.
        IdentityFile = [
          "~/.ssh/id_ed25519"
          "~/.ssh/id_ed25519_sk"
          "~/.ssh/id_git_ed25519"
        ];
      };
    };

    extraConfig = builtins.readFile ../../assets/dotfiles/ssh/config + ''
      ${dynamicSshConfig}
    '';
  };
}
