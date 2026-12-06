# sops.nix
{
  lib,
  pkgs,
  config,
  ...
}:
let
  keys = import ./keys.nix;
  # The installed secrets file decrypts with age-pq.key alone.
  # yirukou's copy did not (deploy 2026-12-05 22:23 −03: 0 successful
  # groups). yitaishi still has the pre-rekey ciphertext. yixiaoqing has
  # no pq identity. yichuang is not a keyed host. Those keep the SSH key.
  pqOnly = builtins.elem config.networking.hostName [
    "yifuwuqi"
  ];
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
        # Minted hosts only. A null agePq placeholder has no key file, and
        # sops-install-secrets fatals when keyFile is set and missing.
        keyFile = lib.mkIf (builtins.elem config.networking.hostName keys.agePqHosts) keys.paths.sopsAgePqKey;
        # An absent value would lose to sops-nix's mkDefault, which imports
        # the OpenSSH ed25519 host key. The empty list is what drops it.
        sshKeyPaths = lib.mkMerge [
          (lib.mkIf pqOnly [ ])
          (lib.mkIf (!pqOnly) [ keys.paths.sshHostKey ])
        ];
        generateKey = false;
      };

      # This encrypted file is kept outside the flake source, so use the runtime path.
      defaultSopsFile = keys.paths.sopsDefaultFile;
      useSystemdActivation = true;
      validateSopsFiles = false;
    };

    # SOPS_AGE_SSH_PRIVATE_KEY_FILE is an ssh-ed25519 identity and cannot
    # decrypt this file. Root zsh on a pq-only host points at age-pq.key.
    # The others still derive the classical age key from the host SSH key.
    programs.zsh.shellInit = lib.mkMerge [
      (lib.mkIf pqOnly ''
        if [ "$(id -u)" = 0 ] && [ -r ${keys.paths.sopsAgePqKey} ]; then
          export SOPS_AGE_KEY_FILE=${keys.paths.sopsAgePqKey}
          unset SOPS_AGE_KEY
        fi
      '')
      (lib.mkIf (!pqOnly) ''
        if [ "$(id -u)" = 0 ] && [ -r ${keys.paths.sshHostKey} ]; then
          export SOPS_AGE_KEY="$(${lib.getExe pkgs.ssh-to-age} -private-key -i ${keys.paths.sshHostKey})"
        fi
      '')
    ];
  };
}
