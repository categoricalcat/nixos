{
  allAddresses,
  config,
  lib,
  options,
  ...
}:

let
  proxyLib = import ./proxy-vhosts.nix { inherit lib config; };
  hostServices = allAddresses.hosts.${config.networking.hostName}.services or { };
  hasOpencode = (options.services ? opencode) && config.services.opencode.enable;
  hasDsh = (options.services ? dsh) && config.services.dsh.enable;
in
{
  config = lib.mkIf (config.yi.ingress.role == "local" && config.services.nginx.enable) {
    systemd.services.nginx.serviceConfig = {
      # 24120 is unprivileged. identity keeps SupplementaryGroups = [ "mtls" ]
      # and the grafana socket's nginx gid mapped; "self" would remap both to nobody.
      PrivateUsers = lib.mkForce "identity";
      BindPaths = lib.optionals config.services.grafana.enable [ "/run/grafana" ];
      BindReadOnlyPaths =
        lib.optionals hasOpencode [ "-/run/opencode-ingress-credential" ]
        ++ lib.optionals hasDsh [ "-/run/dsh-ingress-credential" ];
    };
    systemd.tmpfiles.rules =
      lib.optionals config.services.grafana.enable [
        "d /run/grafana 0755 grafana grafana -"
      ]
      ++ lib.optionals hasOpencode [
        "d /run/opencode-ingress-credential 0700 nginx nginx -"
      ]
      ++ lib.optionals hasDsh [
        "d /run/dsh-ingress-credential 0750 root nginx -"
      ];

    # One nginx listener on the LAN address fronts every proxied backend;
    # backends bind loopback (exceptions keep the LAN address). With
    # `yi.mtls.enable` the listener requires the peer's client certificate.
    services.nginx = {
      # Internal mTLS hop: PQ-only Groups and 256-bit Ciphersuites from
      # yi.mtls.tls SSOT; X-Forwarded-* / X-Real-IP set by yirukou pass through,
      # while direct requests fall back to this hop's own values so a
      # non-gateway peer cannot forge a client identity.
      appendHttpConfig = ''
        ${config.yi.mtls.tls.serverHttpConfig}
        map $http_x_forwarded_proto $forwarded_proto {
          default $http_x_forwarded_proto;
          ''' $scheme;
        }
        map $http_x_forwarded_host $forwarded_host {
          default $http_x_forwarded_host;
          ''' $host;
        }
        map $http_x_real_ip $forwarded_addr {
          default $http_x_real_ip;
          ''' $remote_addr;
        }
      '';

      virtualHosts = lib.recursiveUpdate (proxyLib.mkLocalVhosts { inherit allAddresses; }) (
        lib.optionalAttrs (hostServices ? hydra) (
          let
            inherit (hostServices) hydra;
          in
          {
            ${hydra.domain}.locations."/ws" = {
              proxyPass = "http://127.0.0.1:${toString hydra.wsPort}";
              proxyWebsockets = true;
              extraConfig = ''
                proxy_set_header Host $host;
                proxy_set_header X-Real-IP $forwarded_addr;
                proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
                proxy_set_header X-Forwarded-Host $forwarded_host;
                proxy_set_header X-Forwarded-Proto $forwarded_proto;
                proxy_read_timeout 1d;
                proxy_send_timeout 1d;
              '';
            };
          }
        )
      );
    };
  };
}
