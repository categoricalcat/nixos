{
  config,
  lib,
  pkgs,
  allAddresses,
  ...
}:

let
  port = toString allAddresses.hosts.${config.networking.hostName}.services.jellyfin.port;
  inherit (import ../../virtualisation/container-identity.nix { inherit lib; }) pin;
in
{
  config = lib.mkIf config.services.jellyfin.enable {
    users.groups.media.gid = lib.mkDefault (pin 330);

    systemd.tmpfiles.rules = [
      "d /persist/media 2775 root media - -"
    ];

    services.jellyfin.group = "media";

    systemd.services.jellyfin = {
      # Jellyfin has no declarative port option: InternalHttpPort lives in
      # mutable network.xml. Only rewrite listen ports on an existing file;
      # PublicHttpPort is advertised/UPnP and stays untouched.
      preStart = lib.mkBefore ''
        networkXml=${lib.escapeShellArg "${config.services.jellyfin.configDir}/network.xml"}
        port=${port}
        if [ -e "$networkXml" ]; then
          ${lib.getExe pkgs.gnused} -i \
            -e "s|<InternalHttpPort>[0-9]*</InternalHttpPort>|<InternalHttpPort>$port</InternalHttpPort>|" \
            -e "s|<HttpServerPortNumber>[0-9]*</HttpServerPortNumber>|<HttpServerPortNumber>$port</HttpServerPortNumber>|" \
            "$networkXml"
        fi
      '';
      serviceConfig = {
        # Upstream jellyfin unit defaults restrict media dir sharing; match shared media permissions.
        UMask = lib.mkForce "0002";
        PrivateUsers = lib.mkForce "identity";
        ReadWritePaths = [ "/persist/media" ];
        SupplementaryGroups = [
          "render"
          "video"
        ];
      };
    };
  };
}
