# sops.nix
_:
let
  keys = import ./keys.nix;
in
{
  config = {
    # The /persist/keys permission layout, enforced at boot on every host
    # (and by `systemd-tmpfiles --create` in the DR drill after its fresh
    # disk is mounted). The bootstrap scripts keep mkdir/chmod copies for
    # install-time use before a system exists (scripts/).
    systemd.tmpfiles.rules = [
      "d ${keys.paths.keysFolder} 0755 root root -"
      "d ${keys.paths.sopsDir} 0700 root root -"
    ];

    sops = {
      age = {
        # Missing age-pq.key fatals sops-install-secrets (cannot read keyfile).
        keyFile = keys.paths.sopsAgePqKey;
        # Empty list beats sops-nix's mkDefault OpenSSH host-key import.
        sshKeyPaths = [ ];
        generateKey = false;
      };

      # This encrypted file is kept outside the flake source, so use the runtime path.
      defaultSopsFile = keys.paths.sopsDefaultFile;
      useSystemdActivation = true;
      validateSopsFiles = false;
    };

    # SOPS_AGE_SSH_PRIVATE_KEY_FILE is an ssh-ed25519 identity and cannot
    # decrypt this file. Root zsh always points at age-pq.key; a missing
    # file is a hard failure for sops and for sops-install-secrets.
    programs.zsh.shellInit = ''
      if [ "$(id -u)" = 0 ]; then
        export SOPS_AGE_KEY_FILE=${keys.paths.sopsAgePqKey}
        unset SOPS_AGE_KEY
      fi
    '';
  };
}
