{
  self,
  inputs,
  lib,
  ...
}:
{
  perSystem =
    { config, pkgs, ... }:
    {
      checks = {
        # Forgejo Actions matrix CI + ssh-ng distributed builds + offline fallback.
        ci-distributed-build = pkgs.testers.runNixOSTest (
          import ./ci-distributed-build-test.nix {
            ciBridge = config.packages.ci-bridge;
          }
        );

        # Isolated Harmonia signed cache qualification (retention, GC, negative checks).
        ci-cache = pkgs.testers.runNixOSTest (
          import ./ci-cache-test.nix {
            ciBridge = config.packages.ci-bridge;
          }
        );

        # Manual CD with ledger gate, deploy-rs, boot/rollback, and zero builds.
        ci-cd = pkgs.testers.runNixOSTest (
          import ./ci-cd-test.nix {
            ciBridge = config.packages.ci-bridge;
          }
        );

        nginx-confinement = pkgs.testers.runNixOSTest (
          import ../../../modules/services/ingress/nginx/confinement-test.nix {
            sopsNix = inputs.sops-nix;
          }
        );

        service-confinement = pkgs.testers.runNixOSTest (
          import ./service-confinement-test.nix {
            sopsNix = inputs.sops-nix;
          }
        );

        gateway-failover = pkgs.testers.runNixOSTest ../../../modules/gateway-failover/test.nix;
        dr-recovery = pkgs.testers.runNixOSTest (
          import ../../../secrets/test.nix { sopsNix = inputs.sops-nix; }
        );
        arr-vm = pkgs.testers.runNixOSTest (
          import ../../../modules/arr/test.nix {
            sopsNix = inputs.sops-nix;
            arrPackage = config.packages.arr;
            torrentIndexerPackage = config.packages.torrent-indexer;
          }
        );

        jellyfin-vm = pkgs.testers.runNixOSTest (
          import ../../../modules/services/media/jellyfin-test.nix {
            sopsNix = inputs.sops-nix;
            jellyfinPackage = config.packages.jellyfin;
            hostConfig = self.nixosConfigurations.yifuwuqi.config;
          }
        );

        digarr-vm = pkgs.testers.runNixOSTest (
          import ../../../modules/arr/digarr-test.nix {
            sopsNix = inputs.sops-nix;
            digarrPackage = config.packages.digarr;
            digarrReconcilePackage = config.packages.digarr-reconcile;
          }
        );

        firecrawl-mcp-vm = pkgs.testers.runNixOSTest (
          import ./firecrawl-mcp-test.nix {
            firecrawlMcpPackage = config.packages.firecrawl-mcp;
            hostConfig = self.nixosConfigurations.yifuwuqi.config;
          }
        );

        # Runs the shared dns-recovery module on yirukou against systemd-resolved
        # with stubs standing in for AdGuard (::1:53, 127.0.0.1:53) and Unbound
        # (127.0.0.1:5335).
        yirukou-dns-recovery =
          let
            edge = self.nixosConfigurations.yirukou.config;
            unboundPort = toString edge.services.unbound.settings.server.port;
            recCfg = edge.yi.networking.dnsRecovery;
          in
          pkgs.testers.runNixOSTest {
            name = "yirukou-dns-recovery";
            nodes.router = {
              imports = [ ../../../modules/networking/dns-recovery.nix ];
              _module.args.systemdHardening = (import ../../../modules/hardening).baseline;
              services.resolved = { inherit (edge.services.resolved) enable settings; };
              yi.networking.dnsRecovery = {
                inherit (recCfg)
                  enable
                  after
                  fallbackServers
                  probeScript
                  ;
              };
            };
            testScript = ''
              LOCAL = ["::1", "127.0.0.1"]
              FALLBACK = ["9.9.9.9", "149.112.112.112"]
              DROPIN = "/run/systemd/resolved.conf.d/99-dns-recovery.conf"

              def nameservers():
                  return [
                      line.split()[1]
                      for line in router.succeed("cat /etc/resolv.conf").splitlines()
                      if line.startswith("nameserver ")
                  ]

              def check(expected):
                  router.succeed("systemctl reset-failed dns-recovery.service")
                  router.succeed("systemctl start dns-recovery.service")
                  router.succeed(f"test {'-e' if expected == FALLBACK else '! -e'} {DROPIN}")
                  if expected == FALLBACK:
                      dropin = router.succeed(f"cat {DROPIN}")
                      assert "DNSOverTLS=yes" in dropin, dropin
                      assert "9.9.9.9#dns.quad9.net" in dropin, dropin
                  assert nameservers() == expected, nameservers()

              router.wait_for_unit("systemd-resolved.service")
              router.wait_for_unit("dns-recovery.timer")
              router.succeed("systemctl stop dns-recovery.timer")
              assert nameservers() == LOCAL, nameservers()

              # Nothing answers locally; a second run is a no-op.
              check(FALLBACK)
              check(FALLBACK)

              # Stub on ::1:53, 127.0.0.1:53, and 127.0.0.1:5335; /tmp/servfail-<tag>
              # flips that listener to SERVFAIL.
              router.succeed(
                  """${lib.getExe pkgs.python3} - <<'PY' >/tmp/stub.log 2>&1 &
              import os, select, socket, struct
              listeners = {}
              for fam, addr, port, tag in (
                  (socket.AF_INET6, "::1", 53, "v6-53"),
                  (socket.AF_INET, "127.0.0.1", 53, "v4-53"),
                  (socket.AF_INET, "127.0.0.1", ${unboundPort}, "unbound"),
              ):
                  s = socket.socket(fam, socket.SOCK_DGRAM)
                  s.bind((addr, port))
                  listeners[s] = tag
              open("/tmp/stub-ready", "w").close()
              while True:
                  for s in select.select(list(listeners), [], [])[0]:
                      query, peer = s.recvfrom(512)
                      rcode = 2 if os.path.exists(f"/tmp/servfail-{listeners[s]}") else 0
                      s.sendto(query[:2] + struct.pack("!H", 0x8400 | rcode) + query[4:], peer)
              PY"""
              )
              router.wait_for_file("/tmp/stub-ready")
              check(LOCAL)
              check(LOCAL)

              # Unbound failing while AdGuard still answers both loopback families.
              router.succeed("touch /tmp/servfail-unbound")
              check(FALLBACK)
              router.succeed("rm /tmp/servfail-unbound")
              check(LOCAL)

              # IPv6 ::1:53 failing while IPv4 127.0.0.1:53 still answers.
              router.succeed("touch /tmp/servfail-v6-53")
              check(FALLBACK)
              router.succeed("rm /tmp/servfail-v6-53")
              check(LOCAL)

              # IPv4 127.0.0.1:53 failing.
              router.succeed("touch /tmp/servfail-v4-53")
              check(FALLBACK)
            '';
          };

        # Runs yifuwuqi's shared dns-recovery module against a verified DoT stub
        # on 10.42.0.1:853 (dns.aset.love) proving non-flapping failover to
        # Quad9 DoT and automatic restoration when yirukou:853 recovers.
        yifuwuqi-dns-recovery =
          let
            allAddresses = import ../../../modules/addresses.nix;
            central = self.nixosConfigurations.yifuwuqi.config;
            recCfg = central.yi.networking.dnsRecovery;
            yirukouIp = allAddresses.hosts.yirukou.network.lan.ipv4.host;
            dnsDomain = "dns.${allAddresses.baseDomain}";
            testCerts = pkgs.runCommand "test-dot-certs" { nativeBuildInputs = [ pkgs.openssl ]; } ''
              mkdir -p "$out"
              openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
                -keyout "$out/ca.key" -out "$out/ca.crt" -days 30 \
                -subj "/CN=Test DNS CA"
              openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
                -keyout "$out/server.key" -out "$out/server.csr" \
                -subj "/CN=${dnsDomain}"
              printf 'subjectAltName=DNS:%s,IP:%s\nextendedKeyUsage=serverAuth\n' \
                "${dnsDomain}" "${yirukouIp}" > ext.cnf
              openssl x509 -req -in "$out/server.csr" -CA "$out/ca.crt" -CAkey "$out/ca.key" \
                -CAcreateserial -out "$out/server.crt" -days 30 -extfile ext.cnf
            '';
          in
          pkgs.testers.runNixOSTest {
            name = "yifuwuqi-dns-recovery";
            nodes.central = {
              imports = [ ../../../modules/networking/dns-recovery.nix ];
              _module.args.systemdHardening = (import ../../../modules/hardening).baseline;
              security.pki.certificateFiles = [ "${testCerts}/ca.crt" ];
              services.resolved = {
                enable = true;
                settings.Resolve = {
                  inherit (central.services.resolved.settings.Resolve)
                    DNS
                    DNSOverTLS
                    FallbackDNS
                    MulticastDNS
                    LLMNR
                    Cache
                    DNSSEC
                    ;
                  # Keep default loopback stub in the single-node VM.
                  DNSStubListener = "yes";
                };
              };
              yi.networking.dnsRecovery = {
                inherit (recCfg)
                  enable
                  fallbackServers
                  probeScript
                  ;
                after = [ ];
              };
              environment.systemPackages = [ pkgs.iproute2 ];
            };
            testScript = ''
              DROPIN = "/run/systemd/resolved.conf.d/99-dns-recovery.conf"

              def check(expect_fallback):
                  central.succeed("systemctl reset-failed dns-recovery.service")
                  central.succeed("systemctl start dns-recovery.service")
                  central.succeed(f"test {'-e' if expect_fallback else '! -e'} {DROPIN}")
                  status = central.succeed("resolvectl dns")
                  if expect_fallback:
                      dropin = central.succeed(f"cat {DROPIN}")
                      assert "DNSOverTLS=yes" in dropin, dropin
                      assert "9.9.9.9#dns.quad9.net" in dropin, dropin
                      assert "9.9.9.9#dns.quad9.net" in status, status
                  else:
                      assert "${yirukouIp}#${dnsDomain}" in status, status
                      assert "9.9.9.9#dns.quad9.net" not in status, status

              central.wait_for_unit("systemd-resolved.service")
              central.wait_for_unit("dns-recovery.timer")
              central.succeed("systemctl stop dns-recovery.timer")
              central.succeed("ip addr add ${yirukouIp}/32 dev lo")

              # yirukou:853 unreachable -> Quad9 DoT fallback active.
              check(True)
              check(True)

              # Bring up a verified TLS DoT listener on 10.42.0.1:853.
              central.succeed(
                  """${lib.getExe pkgs.python3} - <<'PY' >/tmp/dot-stub.log 2>&1 &
              import os, socket, ssl, struct

              ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
              ctx.load_cert_chain("${testCerts}/server.crt", "${testCerts}/server.key")

              srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
              srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
              srv.bind(("${yirukouIp}", 853))
              srv.listen(8)
              open("/tmp/dot-ready", "w").close()

              while True:
                  conn, _ = srv.accept()
                  try:
                      with ctx.wrap_socket(conn, server_side=True) as tls:
                          hdr = tls.recv(2)
                          if len(hdr) < 2:
                              continue
                          n = struct.unpack("!H", hdr)[0]
                          q = b""
                          while len(q) < n:
                              chunk = tls.recv(n - len(q))
                              if not chunk:
                                  break
                              q += chunk
                          # The probe asks for a random name, so healthy is NXDOMAIN (3).
                          rcode = 2 if os.path.exists("/tmp/servfail-853") else 3
                          resp = q[:2] + struct.pack("!H", 0x8400 | rcode) + q[4:]
                          tls.sendall(struct.pack("!H", len(resp)) + resp)
                  except Exception:
                      pass
              PY"""
              )
              central.wait_for_file("/tmp/dot-ready")

              # Primary DoT healthy -> drop-in removed and does not flap on rerun.
              check(False)
              check(False)

              # Primary DoT returns SERVFAIL -> fails over to Quad9 DoT, then recovers.
              central.succeed("touch /tmp/servfail-853")
              check(True)
              central.succeed("rm /tmp/servfail-853")
              check(False)
            '';
          };

        # Exercises the real yirukou AdGuard Home + Unbound + Valkey DNS stack
        # offline: proves authoritative .lan/.ts A/AAAA/PTR/NXDOMAIN, AGH
        # use_private_ptr_resolvers, split-horizon aset.love rewrites, Unbound
        # survival without killing AGH, and unbound-checkconf on the full
        # production config (including RFC 8806 auth-zone).
        yirukou-dns-authority =
          let
            allAddresses = import ../../../modules/addresses.nix;
            edge = self.nixosConfigurations.yirukou.config;
            unboundPort = toString edge.services.unbound.settings.server.port;
            prodUnboundConf = edge.environment.etc."unbound/unbound.conf".source;
          in
          pkgs.testers.runNixOSTest {
            name = "yirukou-dns-authority";
            nodes.router =
              { lib, ... }:
              {
                imports = [
                  ../../../modules/networking/sysctl-base.nix
                  ../../../modules/services/valkey.nix
                  ../../../modules/services/dns/unbound.nix
                  ../../../modules/services/dns/adguardhome.nix
                ];
                _module.args = {
                  inherit allAddresses;
                  addresses = allAddresses.hosts.yirukou;
                };
                networking.hostName = "yirukou";
                yi.services.valkey.enable = true;
                services = {
                  unbound = {
                    enable = true;
                    # Offline sandbox cannot download root.zone; production config
                    # syntax (with auth-zone) is verified via unbound-checkconf below.
                    settings.auth-zone = lib.mkForce [ ];
                  };
                  adguardhome = {
                    enable = true;
                    # Offline sandbox cannot download external Hagezi blocklists.
                    settings.filters = lib.mkForce [ ];
                  };
                };
                environment.systemPackages = [
                  pkgs.dnsutils
                  edge.services.unbound.package
                ];
              };
            testScript = ''
              start_all()
              router.wait_for_unit("redis.service")
              router.wait_for_unit("unbound.service")
              router.wait_for_unit("adguardhome.service")
              # The unit is active before AdGuard binds its DNS listeners.
              router.wait_for_open_port(53, "127.0.0.1")
              router.wait_for_open_port(53, "::1")

              # Validate the full production yirukou unbound.conf (including RFC 8806 auth-zone).
              router.succeed("unbound-checkconf ${prodUnboundConf}")

              # Forward A/AAAA through AdGuard (::1 and 127.0.0.1) -> authoritative Unbound.
              assert router.succeed("dig +short @127.0.0.1 yifuwuqi.lan A").strip() == "10.42.0.2"
              assert router.succeed("dig +short @::1 yifuwuqi.lan AAAA").strip() == "fd75:c55f:6d19:1::2"
              assert router.succeed("dig +short @127.0.0.1 yirukou.ts A").strip() == "100.69.0.1"
              assert router.succeed("dig +short @127.0.0.1 yitaishi.ts A").strip() == "100.69.0.4"

              # Direct Unbound query carries AA (authoritative answer) flag.
              ub_out = router.succeed("dig @127.0.0.1 -p ${unboundPort} yifuwuqi.lan A")
              assert " aa" in ub_out, ub_out

              # Reverse PTRs through AdGuard (proves use_private_ptr_resolvers = true).
              assert router.succeed("dig +short @127.0.0.1 -x 10.42.0.2").strip() == "yifuwuqi.lan."
              assert router.succeed("dig +short @::1 -x fd75:c55f:6d19:1::2").strip() == "yifuwuqi.lan."
              assert router.succeed("dig +short @127.0.0.1 -x 100.69.0.4").strip() == "yitaishi.ts."

              # Nonexistent names in static zones return local NXDOMAIN without WAN.
              assert "status: NXDOMAIN" in router.succeed("dig @127.0.0.1 nope.lan A")
              assert "status: NXDOMAIN" in router.succeed("dig @127.0.0.1 nope.ts A")

              # Split-horizon aset.love rewrites remain in AdGuard.
              assert router.succeed("dig +short @127.0.0.1 dns.aset.love A").strip() == "10.42.0.1"
              assert router.succeed("dig +short @127.0.0.1 ssh.aset.love A").strip() == "10.42.0.2"

              # Restarting Unbound must NOT stop AdGuard Home (no bindsTo/partOf).
              ag_pid_before = router.succeed("systemctl show -p MainPID --value adguardhome.service").strip()
              router.succeed("systemctl restart unbound.service")
              router.wait_for_unit("unbound.service")
              assert router.succeed("systemctl is-active adguardhome.service").strip() == "active"
              ag_pid_after = router.succeed("systemctl show -p MainPID --value adguardhome.service").strip()
              assert ag_pid_before == ag_pid_after, f"adguardhome restarted: {ag_pid_before} -> {ag_pid_after}"

              # With Unbound dead AdGuard still answers cached names, so only an
              # uncached name exposes the outage (yifuwuqi's dns-recovery probe).
              router.succeed("systemctl stop unbound.service")
              assert "status: NOERROR" in router.succeed("dig @127.0.0.1 yifuwuqi.lan A")
              assert "status: SERVFAIL" in router.succeed("dig @127.0.0.1 uncached.lan A")
            '';
          };

        # VM test (impermanence plan, Decision 8): boots the yirukou
        # tmpfs-root + /persist layout with its initrd-critical binds and
        # reboots twice, proving mount ordering, canary persistence, modes
        # and machine-id stability before the router is ever touched. The
        # impermanence module rides the host's mkNixosHost wiring, so the
        # test receives it explicitly.
        yirukou-storage =
          let
            # nixpkgs vmTools initrdUtils omits libz.so.1 required by kmod 34.2;
            # disable zlib only in vmTools' kmod (the VM initrd uses .ko.xz modules).
            # Drop once vmTools copies libz.so.* into initrdUtils.
            vmPkgs = pkgs.extend (
              _final: prev: {
                vmTools = prev.vmTools.override {
                  kmod = prev.kmod.overrideAttrs (old: {
                    mesonFlags = (old.mesonFlags or [ ]) ++ [ (prev.lib.mesonEnable "zlib" false) ];
                  });
                };
              }
            );
          in
          vmPkgs.testers.runNixOSTest (
            import ../../../hosts/yirukou/storage/test.nix {
              inherit (inputs) impermanence;
            }
          );

        # Prove the NFS server and client modules operate NFSv4.2-only
        # without rpcbind or v2/v3 statd (zero :111 listeners, TCP 2049 bound
        # strictly to 100.69.0.6, all_squash to yi:yi, and clean systemd state).
        nfs-v4-no-rpcbind =
          let
            # qemu-vm.nix replaces top-level `fileSystems` with `mkVMOverride
            # virtualisation.fileSystems`; remap the real module's `fileSystems`
            # so the VM exercises its exact mounts alongside the default VM root.
            withVmFs =
              path:
              let
                mod = import path;
              in
              lib.mirrorFunctionArgs mod (
                args:
                let
                  res = mod args;
                  # `config` is the module's `mkIf`; its body sits under `content`.
                  inherit (res.config) content;
                in
                res
                // {
                  config = res.config // {
                    content = removeAttrs content [ "fileSystems" ] // {
                      virtualisation.fileSystems = content.fileSystems;
                    };
                  };
                }
              );
          in
          pkgs.testers.runNixOSTest {
            name = "nfs-v4-no-rpcbind";
            nodes = {
              server =
                { lib, ... }:
                {
                  imports = [ (withVmFs ../../../modules/services/files/nfs/server.nix) ];
                  services.nfs.server.enable = true;
                  _module.args.addresses.network.tailscale = {
                    interface = "eth1";
                    ipv4 = {
                      host = "100.69.0.6";
                      cidr = "100.64.0.0/10";
                    };
                  };
                  virtualisation.vlans = [ 1 ];
                  networking = {
                    # Override the NixOS test driver's auto-assigned 192.168.1.x VLAN IP.
                    interfaces.eth1.ipv4.addresses = lib.mkForce [
                      {
                        address = "100.69.0.6";
                        prefixLength = 10;
                      }
                    ];
                    firewall.interfaces.eth1.allowedTCPPorts = [ 2049 ];
                  };
                  users = {
                    groups.yi.gid = 1000;
                    users.yi = {
                      isNormalUser = true;
                      uid = 1000;
                      group = "yi";
                    };
                  };
                  system.activationScripts.seedTheFiles = ''
                    mkdir -p /home/yi/the.files /srv/shares/the.files /srv/shares/share
                    chown 1000:1000 /home/yi/the.files /srv/shares/share
                    chmod 0775 /srv/shares/share
                    printf 'from-server\n' > /home/yi/the.files/hello
                    chown 1000:1000 /home/yi/the.files/hello
                  '';
                };

              client =
                { lib, ... }:
                {
                  imports = [ (withVmFs ../../../modules/services/files/nfs/client.nix) ];
                  yi.services.nfsClient.enable = true;
                  _module.args.allAddresses.hosts.yifuwuqi.network.tailscale.ipv4.host = "100.69.0.6";
                  virtualisation.vlans = [ 1 ];
                  # Override the NixOS test driver's auto-assigned 192.168.1.x VLAN IP.
                  networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
                    {
                      address = "100.69.0.4";
                      prefixLength = 10;
                    }
                  ];
                };
            };

            testScript = ''
              import datetime as dt

              start_all()
              server.wait_for_unit("nfs-server.service")
              server.wait_for_unit("nfs-mountd.service")
              client.wait_for_unit("multi-user.target")

              server.succeed("systemd-analyze verify nfs-server.service nfs-server-retry.service")

              for node in (server, client):
                failed = node.succeed("systemctl --failed --no-legend").strip()
                assert failed == "", f"failed units on {node.name}: {failed}"
                rpcbind_socks = node.succeed("ss -tuln | awk '$5 ~ /:111$/'").strip()
                assert rpcbind_socks == "", f"unexpected :111 listener on {node.name}: {rpcbind_socks}"

              nfs_tcp = server.succeed("ss -tln | awk '$4 ~ /:2049$/ { print $4 }'").strip().splitlines()
              assert nfs_tcp == ["100.69.0.6:2049"], f"expected only 100.69.0.6:2049 TCP, got {nfs_tcp}"
              nfs_udp = server.succeed("ss -uln | awk '$4 ~ /:2049$/'").strip()
              assert nfs_udp == "", f"unexpected UDP 2049 listener: {nfs_udp}"
              versions = server.succeed("cat /proc/fs/nfsd/versions").split()
              for want in ("-3", "-4.0", "+4.1", "+4.2"):
                assert want in versions, f"nfsd versions {versions} lack {want}"

              assert client.succeed("cat /mnt/nfs/the.files/hello").strip() == "from-server"
              client.succeed("printf 'from-client-tf\n' > /mnt/nfs/the.files/probe")
              assert server.succeed("stat -c '%u:%g' /home/yi/the.files/probe").strip() == "1000:1000"
              client.succeed("printf 'from-client\n' > /mnt/nfs/share/probe")
              assert server.succeed("stat -c '%u:%g' /srv/shares/share/probe").strip() == "1000:1000"
              assert server.succeed("cat /srv/shares/share/probe").strip() == "from-client"
              mounts = client.succeed("findmnt -n -o FSTYPE,OPTIONS /mnt/nfs/share")
              assert "nfs4" in mounts and "vers=4.2" in mounts and "proto=tcp" in mounts, f"bad mount opts: {mounts}"

              # Exercise the power-outage retry path: without 100.69.0.6 on eth1,
              # nfs-wait-tailscale-ip times out (30s) and OnFailure=nfs-server-retry.service
              # backs off 30s before re-queuing nfs-server.service, bringing both
              # nfs-server.service and BoundBy=nfs-mountd.service back cleanly.
              server.succeed("systemctl stop nfs-server.service")
              server.succeed("ip addr del 100.69.0.6/10 dev eth1")
              server.succeed("systemctl start --no-block nfs-server.service")
              server.wait_until_succeeds(
                'test "$(systemctl show -p ActiveState --value nfs-server-retry.service)" = "activating"',
                timeout=dt.timedelta(seconds=120),
              )
              server.succeed("ip addr add 100.69.0.6/10 dev eth1")
              server.wait_until_succeeds(
                'test "$(systemctl show -p ActiveState --value nfs-server.service)" = "active"',
                timeout=dt.timedelta(seconds=90),
              )
              server.wait_for_unit("nfs-mountd.service")
              failed_after = server.succeed("systemctl --failed --no-legend").strip()
              assert failed_after == "", f"failed units after retry recovery: {failed_after}"
              nfs_tcp_after = server.succeed("ss -tln | awk '$4 ~ /:2049$/ { print $4 }'").strip().splitlines()
              assert nfs_tcp_after == ["100.69.0.6:2049"], f"expected only 100.69.0.6:2049 TCP after retry, got {nfs_tcp_after}"
            '';
          };
      };
    };
}
