# Proves nginx confinement for both ingress roles: the chroot is the service
# root, edge keeps host users (PrivateUsers=no) so it binds 443 and reads both
# ACME certs and mtls keys, local uses PrivateUsers=identity for mtls +
# grafana.sock (surviving backend restarts via RuntimeDirectoryPreserve),
# credential includes start cleanly when empty and reload into the same inode,
# nginx.conf store aliases mount automatically, and /persist/keys/sops +
# out-of-closure store paths stay invisible inside /proc/$pid/root.
{ sopsNix }:
let
  allAddresses = import ../../../addresses.nix;
  edgeLan = allAddresses.hosts.yirukou.network.lan.ipv4.host;
  localLan = allAddresses.hosts.yifuwuqi.network.lan.ipv4.host;

  # Shared helper for generating synthetic EC P-384 CA + leaf certs in test VMs.
  mkCertScript =
    pkgs:
    {
      serverCn,
      serverSan,
      serverCert,
      serverKey,
      extraLeaves ? "",
    }:
    ''
      dir=/persist/keys/mtls
      install -d -m 0750 -o root -g mtls "$dir"
      install -d -m 0700 /persist/keys/sops
      printf secret >/persist/keys/sops/marker
      openssl=${pkgs.openssl}/bin/openssl

      mint_leaf() {
        local cn="$1" key="$2" crt="$3" san="''${4:-}"
        "$openssl" ecparam -name secp384r1 -genkey -noout -out "$key"
        "$openssl" req -new -key "$key" -subj "/CN=$cn" -out /tmp/leaf.csr
        if [ -n "$san" ]; then
          printf 'subjectAltName=%s\n' "$san" >/tmp/leaf.ext
          "$openssl" x509 -req -in /tmp/leaf.csr -CA "$dir/service-ca.crt" -CAkey "$dir/ca.key" \
            -CAcreateserial -days 2 -extfile /tmp/leaf.ext -out "$crt"
        else
          "$openssl" x509 -req -in /tmp/leaf.csr -CA "$dir/service-ca.crt" -CAkey "$dir/ca.key" \
            -CAcreateserial -days 2 -out "$crt"
        fi
      }

      "$openssl" ecparam -name secp384r1 -genkey -noout -out "$dir/ca.key"
      "$openssl" req -x509 -new -key "$dir/ca.key" -days 2 -subj /CN=test-ca -out "$dir/service-ca.crt"
      mint_leaf ${serverCn} ${serverKey} ${serverCert} ${serverSan}
      ${extraLeaves}
      chgrp mtls "$dir"/*
      chmod 0640 "$dir"/*
      chmod 0750 "$dir"
    '';
in
{
  name = "nginx-confinement";

  defaults =
    { pkgs, ... }:
    {
      imports = [
        sopsNix.nixosModules.sops
        ./default.nix
      ];
      _module.args.allAddresses = allAddresses;
      networking = {
        useNetworkd = true;
        useDHCP = false;
        firewall.enable = false;
      };
      environment.systemPackages = [
        pkgs.curl
        pkgs.openssl
      ];
      sops = {
        validateSopsFiles = false;
        defaultSopsFile = "/var/empty/secrets.yaml";
        age = {
          keyFile = "/var/empty/age.key";
          sshKeyPaths = [ ];
          generateKey = false;
        };
      };
      systemd.services.sops-install-secrets.enable = false;
      services.nginx.enable = true;
    };

  nodes = {
    edge =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        networking = {
          hostName = "yirukou";
          interfaces.eth1.ipv4.addresses = [
            {
              address = edgeLan;
              prefixLength = 24;
            }
          ];
        };
        yi.ingress.role = "edge";
        security.acme.certs = lib.mkForce { };
        services.nginx = {
          virtualHosts = lib.mkForce {
            "aset.love" = {
              serverName = "aset.love";
              onlySSL = true;
              sslCertificate = "/var/lib/acme/aset.love/fullchain.pem";
              sslCertificateKey = "/var/lib/acme/aset.love/key.pem";
              listen = [
                {
                  addr = edgeLan;
                  port = 443;
                  ssl = true;
                }
              ];
              extraConfig = ''
                access_log /var/log/nginx/access.log;
              '';
              locations = {
                "/".extraConfig = ''
                  default_type text/plain;
                  return 200 "edge ok\n";
                '';
                "/goaccess/".alias = "/var/lib/goaccess/";
              };
            };
            "_mtls" = {
              default = true;
              serverName = "_";
              addSSL = true;
              sslCertificate = config.yi.mtls.serverCert;
              sslCertificateKey = config.yi.mtls.serverKey;
              extraConfig = config.yi.mtls.machineVerify;
              listen = [
                {
                  addr = edgeLan;
                  port = 24120;
                  ssl = true;
                }
              ];
              locations."/".extraConfig = ''
                default_type text/plain;
                return 200 "edge mtls ok\n";
              '';
            };
          };
        };
        system.activationScripts.nginxConfinementCerts.text = ''
          install -d -m 0750 -o root -g nginx /var/lib/acme/aset.love
          install -d -m 0755 -o nginx -g nginx /var/lib/goaccess
          printf 'goaccess ok\n' >/var/lib/goaccess/index.html
          chown nginx:nginx /var/lib/goaccess/index.html
          ${pkgs.openssl}/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 \
            -days 2 -nodes -subj /CN=aset.love \
            -keyout /var/lib/acme/aset.love/key.pem \
            -out /var/lib/acme/aset.love/fullchain.pem
          chown root:nginx /var/lib/acme/aset.love/key.pem /var/lib/acme/aset.love/fullchain.pem
          chmod 0640 /var/lib/acme/aset.love/key.pem /var/lib/acme/aset.love/fullchain.pem
          ${mkCertScript pkgs {
            serverCn = "yirukou-server";
            serverSan = "DNS:yirukou.lan";
            inherit (config.yi.mtls) serverCert serverKey;
            extraLeaves = ''
              mint_leaf yifuwuqi-client /tmp/client.key /tmp/client.crt
            '';
          }}
        '';
      };

    local =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        storeAsset = pkgs.writeTextDir "asset.txt" "store asset ok\n";
        grafanaStub = pkgs.writers.writePython3 "grafana-unix-stub" { } ''
          import grp
          import http.server
          import os
          import socketserver

          sock = "/run/grafana/grafana.sock"
          if os.path.exists(sock):
              os.unlink(sock)


          class Handler(http.server.BaseHTTPRequestHandler):
              def do_GET(self):
                  body = b"grafana ok\n"
                  self.send_response(200)
                  self.send_header("Content-Type", "text/plain")
                  self.send_header("Content-Length", str(len(body)))
                  self.end_headers()
                  self.wfile.write(body)

              def log_message(self, *args):
                  pass


          class UnixHTTPServer(socketserver.UnixStreamServer):
              pass


          srv = UnixHTTPServer(sock, Handler)
          os.chown(sock, -1, grp.getgrnam("nginx").gr_gid)
          os.chmod(sock, 0o660)
          srv.serve_forever()
        '';
      in
      {
        networking = {
          hostName = "yifuwuqi";
          interfaces.eth1.ipv4.addresses = [
            {
              address = localLan;
              prefixLength = 24;
            }
          ];
        };
        yi.ingress.role = "local";

        users = {
          groups.grafana = { };
          users.grafana = {
            isSystemUser = true;
            group = "grafana";
            extraGroups = [ config.services.nginx.group ];
          };
        };

        systemd = {
          tmpfiles.rules = [
            "d /run/grafana 0755 grafana grafana -"
            "d /run/opencode-yi-ingress-credential 0700 nginx nginx -"
          ];
          services = {
            # Exercises local-ingress.nix's /run/grafana + credential binds without
            # booting full Grafana/OpenCode stacks inside the VM.
            nginx.serviceConfig = {
              BindPaths = [ "/run/grafana" ];
              BindReadOnlyPaths = [ "-/run/opencode-yi-ingress-credential" ];
            };
            grafana-stub = {
              description = "Unix socket stub mimicking grafana.service RuntimeDirectoryPreserve";
              wantedBy = [ "multi-user.target" ];
              serviceConfig = {
                User = "grafana";
                Group = "grafana";
                RuntimeDirectory = "grafana";
                RuntimeDirectoryMode = "0755";
                RuntimeDirectoryPreserve = true;
                ExecStart = "${grafanaStub}";
              };
            };
          };
        };

        services.nginx = {
          virtualHosts = lib.mkForce {
            "local.test" = {
              serverName = "local.test";
              addSSL = true;
              sslCertificate = config.yi.mtls.serverCert;
              sslCertificateKey = config.yi.mtls.serverKey;
              extraConfig = config.yi.mtls.serverVerify;
              listen = [
                {
                  addr = localLan;
                  port = 24120;
                  ssl = true;
                }
              ];
              locations = {
                "/".extraConfig = ''
                  default_type text/plain;
                  return 200 "local ok\n";
                '';
                "/grafana/".proxyPass = "http://unix:/run/grafana/grafana.sock:/";
                "/cred".extraConfig = ''
                  set $injected "missing";
                  include /run/opencode-yi-ingress-credential/*.conf;
                  default_type text/plain;
                  return 200 "$injected\n";
                '';
                "/store-asset/".alias = "${storeAsset}/";
              };
            };
          };
        };
        system.activationScripts.nginxConfinementCerts.text = mkCertScript pkgs {
          serverCn = "yifuwuqi-server";
          serverSan = "DNS:local.test";
          inherit (config.yi.mtls) serverCert serverKey;
          extraLeaves = ''
            mint_leaf yirukou-client /tmp/client.key /tmp/client.crt
            mint_leaf other-client /tmp/wrong.key /tmp/wrong.crt
          '';
        };
      };
  };

  testScript =
    { nodes, ... }:
    let
      edgeNginxBin = "${nodes.edge.services.nginx.package}/bin/nginx";
      localNginxBin = "${nodes.local.services.nginx.package}/bin/nginx";
    in
    ''
      def check_confined(node, private_users, private_users_ex, nginx_bin):
          node.wait_for_unit("nginx.service")
          root = node.succeed("systemctl show -p RootDirectory --value nginx").strip()
          assert root == "/run/confinement/nginx.service", root
          users = node.succeed("systemctl show -p PrivateUsers --value nginx").strip()
          assert users == private_users, users
          users_ex = node.succeed("systemctl show -p PrivateUsersEx --value nginx").strip()
          assert users_ex == private_users_ex, users_ex

          # Positive controls: /proc/$pid/root is populated and holds nginx itself.
          pid = node.succeed("systemctl show -p MainPID --value nginx").strip()
          assert pid.isdigit() and int(pid) > 1, pid
          node.succeed(f"test -e /proc/{pid}/root/etc/passwd")
          node.succeed(f"test -x /proc/{pid}/root{nginx_bin}")
          node.succeed(f"test ! -e /proc/{pid}/root/etc/ssl/certs")

          # Negative controls with host-existence preconditions (non-vacuous).
          node.succeed(
              f"test -f /persist/keys/sops/marker && test ! -e /proc/{pid}/root/persist/keys/sops/marker"
          )
          node.succeed(
              "outside=$(readlink -f /run/current-system/sw/bin/nix-store) && "
              f"test -e \"$outside\" && test ! -e \"/proc/{pid}/root$outside\""
          )

          node.succeed("systemctl reload nginx")
          node.wait_for_unit("nginx.service")

      start_all()

      check_confined(edge, "no", "no", "${edgeNginxBin}")
      edge.succeed(
          "curl --fail --silent --show-error --insecure "
          "https://${edgeLan}/ | grep -qx 'edge ok'"
      )
      edge.succeed(
          "curl --fail --silent --show-error --insecure "
          "https://${edgeLan}/goaccess/index.html | grep -qx 'goaccess ok'"
      )
      edge.succeed("grep -q '/goaccess/index.html' /var/log/nginx/access.log")
      edge.succeed(
          "curl --fail --silent --show-error "
          "--cacert /persist/keys/mtls/service-ca.crt "
          "--cert /tmp/client.crt --key /tmp/client.key "
          "--resolve yirukou.lan:24120:${edgeLan} "
          "https://yirukou.lan:24120/ | grep -qx 'edge mtls ok'"
      )

      check_confined(local, "yes", "identity", "${localNginxBin}")
      local.wait_for_unit("grafana-stub.service")
      local.wait_for_file("/run/grafana/grafana.sock")

      mtls_curl = (
          "curl --fail --silent --show-error "
          "--cacert /persist/keys/mtls/service-ca.crt "
          "--cert /tmp/client.crt --key /tmp/client.key "
          "--resolve local.test:24120:${localLan}"
      )
      local.succeed(f"{mtls_curl} https://local.test:24120/ | grep -qx 'local ok'")
      local.succeed(f"{mtls_curl} https://local.test:24120/store-asset/asset.txt | grep -qx 'store asset ok'")
      local.succeed(f"{mtls_curl} https://local.test:24120/grafana/ | grep -qx 'grafana ok'")

      # Prove RuntimeDirectoryPreserve=true keeps /run/grafana mounted across restarts.
      local.succeed("systemctl restart grafana-stub.service")
      local.wait_for_unit("grafana-stub.service")
      local.wait_until_succeeds(f"{mtls_curl} https://local.test:24120/grafana/ | grep -qx 'grafana ok'")

      # Prove empty credential dir allows startup and reload sees later writes in-place.
      local.succeed(f"{mtls_curl} https://local.test:24120/cred | grep -qx 'missing'")
      local.succeed(
          "printf 'set $injected \"present\";\\n' >/run/opencode-yi-ingress-credential/basic-auth.conf && "
          "chown nginx:nginx /run/opencode-yi-ingress-credential/basic-auth.conf && "
          "chmod 0600 /run/opencode-yi-ingress-credential/basic-auth.conf && "
          "systemctl reload nginx"
      )
      local.wait_until_succeeds(f"{mtls_curl} https://local.test:24120/cred | grep -qx 'present'")

      # Negative mTLS assertions: wrong CN gets HTTP 403 and missing client cert is rejected.
      local.succeed(
          "code=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' "
          "--cacert /persist/keys/mtls/service-ca.crt "
          "--cert /tmp/wrong.crt --key /tmp/wrong.key "
          "--resolve local.test:24120:${localLan} "
          "https://local.test:24120/) && test \"$code\" = 403"
      )
      local.fail(
          "curl --fail --silent --show-error "
          "--cacert /persist/keys/mtls/service-ca.crt "
          "--resolve local.test:24120:${localLan} "
          "https://local.test:24120/"
      )
    '';
}
