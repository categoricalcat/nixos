{
  allAddresses,
  lib,
  config,
  ...
}:

let
  proxyLib = import ./proxy-vhosts.nix { inherit lib config; };
in
{
  imports = [ ../mtls.nix ];

  # One nginx listener on the LAN address fronts every proxied backend;
  # backends bind loopback (exceptions keep the LAN address). With
  # `yi.mtls.enable` the listener requires the peer's client certificate.
  services.nginx = {
    enable = true;
    serverTokens = false;
    # Internal mTLS hop: TLS 1.3 only; Groups/Ciphersuites from yi.mtls.tls SSOT
    # (recommendedTlsSettings stays off — its Groups would duplicate ours).
    sslProtocols = "TLSv1.3";

    # X-Forwarded-* / X-Real-IP set by yirukou pass through; a direct request
    # falls back to this hop's own values so a non-gateway peer cannot forge a
    # client identity.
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

  # The listener binds the LAN address, which may not exist until the link is
  # up; the module default only orders after network.target.
  systemd.services.nginx = {
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
  };
}
