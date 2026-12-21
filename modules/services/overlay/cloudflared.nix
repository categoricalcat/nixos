{
  config,
  addresses,
  lib,
  pkgs,
  ...
}:

let
  network = addresses.containers.cloudflared.network;
  sources = pkgs.callPackage ../../../nix/sources.nix { };
  inherit (import ../../virtualisation/container-identity.nix { inherit lib; }) pin;
in
{
  options.yi.services.cloudflared.enable = lib.mkEnableOption "Cloudflare tunnel container";

  config = lib.mkIf config.yi.services.cloudflared.enable {
    users.groups.cloudflared.gid = pin 332;
    users.users.cloudflared = {
      isSystemUser = true;
      uid = pin 332;
      group = "cloudflared";
    };

    sops.templates."cloudflared.env".content = ''
      TUNNEL_TOKEN=${config.sops.placeholder."tokens/cloudflared"}
    '';

    virtualisation.oci-containers.containers.cloudflared = {
      autoStart = true;
      image = sources.oci.cloudflared;
      # Run as non-root; map container UID to host user `cloudflared` group
      user = "${toString config.users.users.cloudflared.uid}:${toString config.users.groups.cloudflared.gid}";
      environmentFiles = [
        config.sops.templates."cloudflared.env".path
      ];
      cmd = [
        "tunnel"
        "--no-autoupdate"
        "run"
      ];
      environment = {
        NO_AUTOUPDATE = "true";
        # Hybrid X25519MLKEM768 for the tunnel session. cloudflared reads this
        # itself; the token stays in the sops env file.
        TUNNEL_POST_QUANTUM = "true";
      };
      networks = [ network.name ];
      extraOptions = [ "--ip=${network.ipv4.host}" ];
    };

    systemd.services."podman-cloudflared" = {
      serviceConfig.ExecStartPre = lib.mkBefore [
        "${config.virtualisation.podman.package}/bin/podman network create --ignore --driver bridge --interface-name ${network.interface} --subnet ${network.ipv4.cidr} --gateway ${network.ipv4.gateway} ${network.name}"
      ];
      wants = [
        "network-online.target"
        "sops-nix.service"
      ];
      after = [
        "network-online.target"
        "sops-nix.service"
      ];
    };

    systemd.tmpfiles.rules = [
      "d /etc/cloudflared 0750 root root -"
    ];

    sops.secrets."tokens/cloudflared" = { };
  };
}
