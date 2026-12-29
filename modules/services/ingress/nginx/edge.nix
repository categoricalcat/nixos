{
  allAddresses,
  config,
  lib,
  pkgs,
  ...
}:

let
  # The edge host's own record. Not a module argument: both roles are
  # statically imported by every ingress host, and the DR fixture supplies
  # only `allAddresses`.
  addresses = allAddresses.hosts.${config.networking.hostName};
  inherit (allAddresses) baseDomain;
  restrictTo = cidrs: ''
    ${builtins.concatStringsSep "\n" (map (cidr: "allow ${cidr};") cidrs)}
    deny all;
  '';
  restrictedProxyConfig = restrictTo allAddresses.proxyTrustedCidrs;
  dnsDomain = "dns.${allAddresses.baseDomain}";
  dohProxy = "http://127.0.0.1:${toString addresses.services.adguardhome.port}/dns-query";
  # Use Cloudflare's public DNS exclusively for ACME propagation since we use Cloudflare DNS-01
  acmeResolvers = map (ns: "--dns.resolvers=${ns}:53") allAddresses.dnsProviders.cloudflare.ipv4;
  proxyLib = import ./proxy-vhosts.nix { inherit lib config; };
  authGate = proxyLib.mkAuthGate { inherit allAddresses; };
  yitaishi = allAddresses.hosts.yitaishi;
  sdCpp = yitaishi.services.sd-cpp;
  # The scraper is the central host, so the address half of the machine-path
  # gate admits only it; the client certificate is the real gate.
  centralLan = allAddresses.hosts.${allAddresses.monitoring.centralHost}.network.lan.ipv4.host;
in
{
  config = lib.mkIf (config.yi.ingress.role == "edge" && config.services.nginx.enable) {
    sops.secrets = {
      cloudflare_api_token = { };
    };

    security.acme = {
      acceptTerms = true;
      defaults.email = allAddresses.email;

      certs.${baseDomain} = {
        domain = "*.${baseDomain}";
        extraDomainNames = [ baseDomain ];
        dnsProvider = "cloudflare";
        environmentFile = config.sops.secrets.cloudflare_api_token.path;
        extraLegoFlags = acmeResolvers;
        group = "nginx";
        # useACMEHost reloads nginx only; AdGuard Home holds the cert in memory
        # for :853 DoT/DoQ and must restart on renewal so yifuwuqi's strict DoT
        # stub never hits an expired leaf.
        reloadServices = lib.optional config.services.adguardhome.enable "adguardhome.service";
        # Stage 5a: P-384 leaf (CNSA 2.0); renews on next ACME run after deploy.
        keyType = "ec384";
      };
    };

    systemd = {
      tmpfiles.rules = [
        "d /var/lib/goaccess 0755 nginx nginx -"
      ]
      ++ lib.optionals (config.security.acme.certs ? ${baseDomain}) [
        "d /var/lib/acme/${baseDomain} 0750 acme nginx -"
      ];

      services = {
        # Live yirukou 2026-12-21: adguardhome.service is DynamicUser=yes,
        # User=adguardhome, SupplementaryGroups empty. ACME material is
        # root:nginx 0750, so the runtime unit joins nginx here.
        adguardhome.serviceConfig.SupplementaryGroups = [ "nginx" ];
        nginx.serviceConfig = {
          # identity would drop host-netns CAP_NET_BIND_SERVICE, and lowering
          # ip_unprivileged_port_start to 80 would open those ports to every
          # local user. false keeps the capability and the mtls group.
          PrivateUsers = lib.mkForce false;
          BindReadOnlyPaths = [
            "/var/lib/acme/${baseDomain}"
            "/var/lib/goaccess"
          ];
        };
        "acme-${baseDomain}" = {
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
                  name = "acme-bootstrap-${baseDomain}";
                  runtimeInputs = [ pkgs.systemd ];
                  text = ''
                    if [ ! -e ${lib.escapeShellArg "/var/lib/acme/${baseDomain}/acme-success"} ]; then
                      systemctl start --no-block ${lib.escapeShellArg "acme-order-renew-${baseDomain}.service"}
                    fi
                  '';
                }
              )
            }"
          ];
        };
      };
    };

    services.nginx = {
      recommendedGzipSettings = true;
      # Keep proxy_set_header out of http{} so internal /authelia-check and
      # static gated locations do not trigger gixy proxy_set_header_redefinition;
      # proxied locations opt into recommendedProxySettings individually.
      recommendedProxySettings = false;
      appendHttpConfig = ''
        proxy_redirect off;
        proxy_connect_timeout ${config.services.nginx.proxyTimeout};
        proxy_send_timeout ${config.services.nginx.proxyTimeout};
        proxy_read_timeout ${config.services.nginx.proxyTimeout};
        # Public edge TLS 1.3 profile: PQ hybrids first, classical group fallbacks.
        ${config.yi.mtls.tls.edgeHttpConfig}
      '';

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
        "yirukou.lan" = {
          serverName = "yirukou.lan";
          forceSSL = false;
          locations."/".extraConfig = ''
            default_type text/plain;
            return 200 "yirukou.lan ok";
          '';
        };

        # Apex aset.love
        "${allAddresses.baseDomain}" = {
          useACMEHost = allAddresses.baseDomain;
          forceSSL = true;
          extraConfig = ''
            default_type text/markdown;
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
              recommendedProxySettings = true;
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
            recommendedProxySettings = true;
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
              recommendedProxySettings = true;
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
              recommendedProxySettings = true;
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
              recommendedProxySettings = true;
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
      }
      // proxyLib.mkRemoteVhosts { inherit allAddresses authGate restrictedProxyConfig; };
    };
  };
}
