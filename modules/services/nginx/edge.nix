{
  addresses,
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  restrictTo = cidrs: ''
    ${builtins.concatStringsSep "\n" (map (cidr: "allow ${cidr};") cidrs)}
    deny all;
  '';
  restrictedProxyConfig = restrictTo allAddresses.proxyTrustedCidrs;
  dnsDomain = "dns.${allAddresses.baseDomain}";
  dohProxy = "http://127.0.0.1:${toString addresses.services.adguardhome.port}/dns-query";
  # Use Cloudflare's public DNS exclusively for ACME propagation since we use Cloudflare DNS-01
  cloudflareIpv4 = lib.filter (ns: !lib.hasInfix ":" ns) addresses.dns.cloudflare;
  acmeResolvers = map (ns: "--dns.resolvers=${ns}:53") cloudflareIpv4;
  certDomains = [
    allAddresses.baseDomain
    allAddresses.legacyDomain
  ];
  proxyLib = import ./proxy-vhosts.nix { inherit lib config; };
  authGate = proxyLib.mkAuthGate { inherit allAddresses; };
  yitaishi = allAddresses.hosts.yitaishi;
  sdCpp = yitaishi.services.sd-cpp;
  # The scraper is the central host, so the address half of the machine-path
  # gate admits only it; the client certificate is the real gate.
  centralLan = allAddresses.hosts.${allAddresses.monitoring.centralHost}.network.lan.ipv4.host;
in
{
  # `config.yi.mtls` is read while the vhosts are built, so the module that
  # declares it must be in scope here rather than only via another import.
  imports = [ ../mtls.nix ];

  sops.secrets = {
    cloudflare_api_token = { };
  };

  security.acme = {
    acceptTerms = true;
    defaults.email = allAddresses.email;

    certs = lib.genAttrs certDomains (domain: {
      domain = "*.${domain}";
      extraDomainNames = [ domain ];
      dnsProvider = "cloudflare";
      environmentFile = config.sops.secrets.cloudflare_api_token.path;
      extraLegoFlags = acmeResolvers;
      group = "nginx";
    });
  };

  users.users.adguardhome = {
    extraGroups = [ "nginx" ];
    isSystemUser = true;
    group = "nginx";
  };

  systemd.services =
    lib.genAttrs' certDomains (
      cert:
      lib.nameValuePair "acme-${cert}" {
        # Upstream security.acme unconditionally pulls acme-order-renew-<cert>
        # via Wants= on every boot, stalling boot for ~80s in serialized lego
        # retries if WAN DHCP is not ready yet. mkForce drops the boot-time
        # Wants= while ExecStartPost still triggers initial issuance on a fresh
        # host. Existing certs, including SAN changes, renew via the daily
        # acme-renew-<cert>.timer or `systemctl start acme-order-renew-<cert>`.
        wants = lib.mkForce [ "acme-setup.service" ];
        serviceConfig.ExecStartPost = lib.mkAfter [
          "+${
            lib.getExe (
              pkgs.writeShellApplication {
                name = "acme-bootstrap-${cert}";
                runtimeInputs = [ pkgs.systemd ];
                text = ''
                  if [ ! -e ${lib.escapeShellArg "/var/lib/acme/${cert}/acme-success"} ]; then
                    systemctl start --no-block ${lib.escapeShellArg "acme-order-renew-${cert}.service"}
                  fi
                '';
              }
            )
          }"
        ];
      }
    )
    // {
      nginx.after = [ "network-online.target" ];
      nginx.wants = [ "network-online.target" ];
    };

  services.nginx = {
    enable = true;
    recommendedGzipSettings = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;
    serverTokens = false;

    virtualHosts = {
      # One mTLS listener on the LAN address serves the machine-scrape paths;
      # Prometheus cannot set Host, so it arrives on this default vhost. It is
      # separate from the public 443 vhosts: those keep browser TLS only.
      "_mtls-metrics" =
        proxyLib.mkMachineVhost {
          inherit allAddresses;
          accessConfig = ''
            allow ${centralLan};
            deny all;
          '';
        }
        // {
          serverName = "_";
        };

      # Catch-all: unmatched Host headers land here instead of on the
      # alphabetically-first vhost (adguardhome), so unknown URLs return 404
      # rather than the AdGuard UI. add_header does not fire on 404 without
      # `always`, so the body content type comes from default_type.
      "_" = {
        default = true;
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;
        locations."/".extraConfig = ''
          default_type text/plain;
          return 404 "unknown host\n";
        '';
      };

      # Local test vhost
      "yirukou.local" = {
        serverName = "yirukou.local";
        forceSSL = false;
        locations."/" = {
          extraConfig = ''
            add_header Content-Type text/plain;
            return 200 "yirukou.local ok";
          '';
        };
      };

      # Apex aset.love
      "${allAddresses.baseDomain}" = {
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;
        extraConfig = ''
          add_header Content-Type text/markdown;
          return 200 "${allAddresses.baseDomain} is ok";
        '';
      };

      # Secure AdGuard Web UI
      "${addresses.services.adguardhome.domain}" = {
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;
        locations = authGate.locations // {
          "/" = {
            proxyPass = "http://127.0.0.1:${toString addresses.services.adguardhome.port}";
            extraConfig = authGate.directives + restrictedProxyConfig;
          };
        };
      };

      # DNS-over-HTTPS Endpoint
      ${dnsDomain} = {
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;
        locations."/dns-query" = {
          proxyPass = dohProxy;
          extraConfig = restrictedProxyConfig;
        };
      };

      "_doh-ddr" = {
        serverName = dnsDomain;
        useACMEHost = allAddresses.baseDomain;
        onlySSL = true;
        http2 = true;
        listen = [
          {
            # AdGuard uses this port on loopback for DDR advertisement.
            addr = addresses.network.lan.ipv4.host;
            port = addresses.services.adguardhome.dohPort;
            ssl = true;
          }
        ];
        locations = {
          "= /dns-query" = {
            proxyPass = dohProxy;
            extraConfig = restrictTo allAddresses.ddrDohTrustedCidrs;
          };
          "/".return = 404;
        };
      };

      # GoAccess real-time web log analyzer — local on yirukou
      "goaccess.${allAddresses.baseDomain}" = {
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;

        locations = authGate.locations // {
          "/" = {
            root = "/var/lib/goaccess";
            index = "index.html";
            extraConfig = authGate.directives + restrictedProxyConfig;
          };

          "/ws" = {
            proxyPass = "http://127.0.0.1:7890";
            proxyWebsockets = true;
            extraConfig = ''
              ${authGate.directives}
              proxy_read_timeout 3600;
              proxy_send_timeout 3600;
              ${restrictedProxyConfig}
            '';
          };
        };
      };

      # The image backend lives on yitaishi rather than behind yifuwuqi's
      # local ingress, so proxy to its firewall-scoped Tailscale listener.
      "${sdCpp.domain}" = {
        useACMEHost = allAddresses.baseDomain;
        forceSSL = true;
        locations = authGate.locations // {
          "/" = {
            proxyPass = "http://${yitaishi.network.tailscale.ipv4.host}:${toString sdCpp.port}";
            extraConfig = ''
              ${authGate.directives}
              client_max_body_size 128M;
              proxy_read_timeout 1d;
              proxy_send_timeout 1d;
              ${restrictedProxyConfig}
            '';
          };
        };
      };

      # Legacy domain redirects
      "${allAddresses.legacyDomain}" = {
        useACMEHost = allAddresses.legacyDomain;
        forceSSL = true;
        locations."/" = {
          return = "301 https://${allAddresses.baseDomain}$request_uri";
        };
      };

      "~^(?<sub>.+)\\.${lib.replaceStrings [ "." ] [ "\\." ] allAddresses.legacyDomain}$" = {
        useACMEHost = allAddresses.legacyDomain;
        forceSSL = true;
        locations."/" = {
          return = "301 https://$sub.${allAddresses.baseDomain}$request_uri";
        };
      };

    }
    // proxyLib.mkRemoteVhosts { inherit allAddresses authGate restrictedProxyConfig; };
  };
}
