{
  addresses,
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:
let
  keys = import ../../../secrets/keys.nix;
  crypto = import ./crypto.nix;
  formatListenAddr = addr: if lib.hasInfix ":" addr then "[${addr}]" else addr;
  dynamicSshConfig = import ./dynamic.nix { inherit lib allAddresses keys; };

  lan = allAddresses.hosts.yirukou.network.lan.ipv4;
  # yirukou SNATs every subnet-route client to this address, so it stands for
  # the whole tailnet rather than for one LAN device.
  gateway = lan.host;

  aiGate = pkgs.writeShellScript "ai-gate" (builtins.readFile ./scripts/ai-gate.sh);
in
{
  imports = [ ./known-hosts.nix ];

  options.yi.ssh = {
    permitRootKeyLogin = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Allow SSH login as root via public key (prohibit-password).";
    };
  };

  config = {
    systemd.services.sshd = {
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "time-sync.target"
      ]
      ++ (lib.optional config.services.tailscale.enable "tailscaled.service");

      startLimitIntervalSec = 0;
      serviceConfig.RestartSec = "2s";

      # Fatal on any configured host key missing from /persist: generateHostKeys
      # is false, so nothing can mint a replacement identity behind this guard.
      preStart = lib.mkBefore ''
        ${lib.concatMapStrings (k: ''
          if [ ! -s ${k.path} ]; then
            echo "Missing persisted SSH host key: ${k.path}" >&2
            echo "Refusing to generate a new host/SOPS identity automatically." >&2
            exit 1
          fi
        '') config.services.openssh.hostKeys}
      '';
    };

    services.openssh = {
      enable = true;
      # Hosts open SSH explicitly per interface (yirukou br0/tailscale0,
      # yifuwuqi eno1/tailscale0/cloudflared) or bind tailscale0 (trusted).
      # Leaving openFirewall=true leaks TCP 24212 onto WAN, VLAN 42, and containers.
      openFirewall = false;
      ports = [ addresses.ssh.listenPort ];
      # Persisted keys are the only identity source; auto-minting would create
      # identities no known_hosts or SOPS recipient has ever registered.
      generateHostKeys = false;

      # 4e-final: sshd loads only the PQ host key. The classical file stays
      # on disk (rollback safety; root's age identity derivation reads it)
      # but is no longer a server identity.
      hostKeys = [
        {
          path = keys.paths.sshHostPqKey;
          type = "mldsa44-ed25519";
        }
      ];

      listenAddresses = map (addr: {
        addr = formatListenAddr addr;
        port = addresses.ssh.listenPort;
      }) addresses.ssh.listenAddresses;

      settings = {
        AllowUsers = [
          "root"
          "yi"
          "nix-builder"
          "ai"
        ]
        ++ lib.optional config.host.workd "workd";
        PermitRootLogin = if config.yi.ssh.permitRootKeyLogin then "prohibit-password" else "no";
        GatewayPorts = "yes";
        # Password auth is off globally; re-enabled only for LAN clients below.
        # With UsePAM, keyboard-interactive is a second password path, so it
        # is switched off alongside.
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        KexAlgorithms = crypto.kexAlgorithms;
        Ciphers = crypto.ciphers;
        Macs = crypto.macs;
        # sshd.nix's settings format joins lists only for Ciphers/Kex/Macs;
        # anything else list-shaped throws, so these arrive pre-joined.
        # Stage 4e: sshd offers only the PQ host key.
        HostKeyAlgorithms = lib.concatStringsSep "," crypto.hostSignatureAlgorithms;
        PubkeyAcceptedAlgorithms = lib.concatStringsSep "," crypto.signatureAlgorithms;
        Compression = "no";
        RekeyLimit = "512M 1h";
        # Explicit for the crypto-ssh contract: the default is yes, drift is
        # what the contract must catch.
        ObscureKeystrokeTiming = "yes";
        # The gateway is key-only, so exempting it from sshd's penalty
        # throttle cannot help a guesser.
        PerSourcePenaltyExemptList = gateway;
      };

      # Additional performance settings
      extraConfig = ''
        MaxSessions 20
        # MaxStartups 10:30:100

        # Faster SFTP (if using internal-sftp)
        Subsystem sftp internal-sftp

        # LAN devices keep password auth; ts/nb/cloudflared and the gateway
        # (which carries the tailnet) do not.
        # Match Address matches the client source address.
        Match Address ${lan.cidr},!${gateway}
          PasswordAuthentication yes
          KbdInteractiveAuthentication yes

        ${lib.optionalString (!config.yi.ssh.permitRootKeyLogin) ''
          # Root login is strictly restricted to Tailscale connections via public key.
          Match User root Address 100.64.0.0/10,fd7a:115c:a1e0::/48
            PermitRootLogin prohibit-password
        ''}

        Match User nix-builder
          AuthenticationMethods publickey
          PasswordAuthentication no
          KbdInteractiveAuthentication no
          X11Forwarding no
          AllowTcpForwarding no
          AllowAgentForwarding no
          AllowStreamLocalForwarding no
          PermitTTY no
          PermitOpen none
          ForceCommand nix-daemon --stdio

        Match User ai
          AuthenticationMethods publickey
          PasswordAuthentication no
          KbdInteractiveAuthentication no
          X11Forwarding no
          AllowTcpForwarding no
          AllowAgentForwarding no
          AllowStreamLocalForwarding no
          PermitTTY no
          ForceCommand ${aiGate}
      '';
    };

    programs.ssh.extraConfig = ''
      ${dynamicSshConfig}
      ${builtins.readFile ../../../users/assets/dotfiles/ssh/config}
      Host *
        KexAlgorithms ${lib.concatStringsSep "," crypto.kexAlgorithms}
        Ciphers ${lib.concatStringsSep "," crypto.ciphers}
        MACs ${lib.concatStringsSep "," crypto.macs}
        HostKeyAlgorithms ${lib.concatStringsSep "," crypto.signatureAlgorithms}
        PubkeyAcceptedAlgorithms ${lib.concatStringsSep "," crypto.signatureAlgorithms}
    '';

    programs.mosh.enable = false;
  };
}
