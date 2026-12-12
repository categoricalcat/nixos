{
  allAddresses,
  config,
  lib,
  ...
}:

let
  proxyLib = import ./proxy-vhosts.nix { inherit lib config; };
in
{
  config = lib.mkIf (config.yi.ingress.role == "local") {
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

      virtualHosts = proxyLib.mkLocalVhosts { inherit allAddresses; };
    };
  };
}
