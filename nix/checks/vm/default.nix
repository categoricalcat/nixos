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
          }
        );

        # Runs the yirukou DNS recovery module against systemd-resolved
        # configured as on yirukou, with a stub standing in for AdGuard (:53) and
        # Unbound (its loopback listener).
        yirukou-dns-recovery =
          let
            allAddresses = import ../../../modules/addresses.nix;
            edge = self.nixosConfigurations.yirukou.config;
            unboundPort = toString edge.services.unbound.settings.server.port;
          in
          pkgs.testers.runNixOSTest {
            name = "yirukou-dns-recovery";
            nodes.router = {
              imports = [ ../../../hosts/yirukou/networking/dns-recovery.nix ];
              _module.args = {
                inherit allAddresses;
                addresses = allAddresses.hosts.yirukou;
                systemdHardening = (import ../../../modules/hardening).baseline;
              };
              services = {
                resolved = { inherit (edge.services.resolved) enable settings; };
                unbound.settings.server.port = edge.services.unbound.settings.server.port;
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
                  # reset-failed also clears the start-rate counter; the timer
                  # runs once a minute, this test starts the unit seven times.
                  router.succeed("systemctl reset-failed dns-recovery.service")
                  router.succeed("systemctl start dns-recovery.service")
                  router.succeed(f"test {'-e' if expected == FALLBACK else '! -e'} {DROPIN}")
                  assert nameservers() == expected, nameservers()

              router.wait_for_unit("systemd-resolved.service")
              router.wait_for_unit("dns-recovery.timer")
              # Manual runs below must not race a timer-triggered one.
              router.succeed("systemctl stop dns-recovery.timer")
              assert nameservers() == LOCAL, nameservers()

              # Nothing answers locally; a second run is a no-op.
              check(FALLBACK)
              check(FALLBACK)

              # /tmp/servfail-<port> makes that listener answer SERVFAIL, which dig
              # still reports with exit status 0.
              router.succeed(
                  """${lib.getExe pkgs.python3} - <<'PY' >/tmp/stub.log 2>&1 &
              import os, select, socket, struct
              listeners = {}
              for port in (53, ${unboundPort}):
                  s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                  s.bind(("127.0.0.1", port))
                  listeners[s] = port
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

              # Unbound failing while AdGuard still answers from its rewrite table.
              router.succeed("touch /tmp/servfail-${unboundPort}")
              check(FALLBACK)
              router.succeed("rm /tmp/servfail-${unboundPort}")
              check(LOCAL)

              router.succeed("touch /tmp/servfail-53")
              check(FALLBACK)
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
                timeout=dt.timedelta(seconds=60),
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
