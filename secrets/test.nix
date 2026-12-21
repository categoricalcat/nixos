# Clean-VM disaster-recovery drill: rehearses the bootstrap runbook's most
# dangerous assumption in the bootstrap runbook — that
# identity, secrets, ownership, and data come back together on a rebuilt
# machine — with synthetic keys only. Nothing real is encrypted or decrypted.
#
# `survivor` plays a keyed host walking the enrollment path (host SSH key
# migration -> age identity derivation -> sops encrypt to its own recipient,
# the secrets package's real commands from default.nix) and holds the backups
# (PostgreSQL dump for forgejo and SOPS-encrypted cache signing key). `rebuilt`
# plays the lost machine reinstalled from scratch: fresh identity, nothing
# decryptable until the survivor rekeys via `sops updatekeys` with the real
# creation-rules renderer (sopsYamlFor), then restore,
# re-activate, and serve the restored state through the real local ingress.
#
# Deliberately out of scope: the `nixos-install` step itself (upstream-tested)
# and the AdGuard->Unbound resolver chain (unbound needs
# a host-local valkey; access is asserted at the ingress layer over the
# registry LAN address instead). The rebuilt node's spare disk stands in for
# the freshly installed root disk: bootstrap-disk partitions it with the
# exact runbook layout and its root partition is mounted at /persist, so every
# recovery step writes to the prepared volume.
{ sopsNix }:
let
  allAddresses = import ../modules/addresses.nix;
  yi = allAddresses.hosts.yifuwuqi;
  lan = yi.network.lan.ipv4.host;
  gateway = allAddresses.hosts.yirukou.network.lan.ipv4.host;
  inherit (yi.services) nix-cache ingress;
  inherit (nix-cache) domain;

  # The production creation-rules shape, rendered at test time with the two
  # in-test recipients. Placeholder lines are replaced in the test script;
  # the rekey path the drill exercises is the one sync-secrets.sh uses.
  rulesTemplate = (import ./keys.nix).sopsYamlFor [
    "@SURVIVOR_R@"
    "@REBUILT_R@"
    "@SURVIVOR_PQ@"
    "@REBUILT_PQ@"
  ];
in
{
  name = "dr-recovery";

  defaults =
    { config, pkgs, ... }:
    let
      hydraBridge = pkgs.callPackage ../packages/hydra-bridge { };
    in
    {
      _module.args.allAddresses = allAddresses;
      networking = {
        useNetworkd = true;
        useDHCP = false;
        # The drill targets recovery, not the edge policy.
        firewall.enable = false;
        # Registry lookups in the imported modules key on the host name.
        hostName = "yifuwuqi";
      };
      users.users.yi = {
        isNormalUser = true;
        group = "yi";
      };
      users.groups.yi = { };

      environment = {
        systemPackages = [
          pkgs.sops
          # Brings its own tools; installing them here too would hide a
          # missing runtimeInput.
          (pkgs.callPackage ./default.nix { })
          pkgs.curl
          pkgs.jq
          pkgs.openssl
        ];
      };

      imports = [
        sopsNix.nixosModules.sops
        ./sops.nix
        ../modules/options/server-mode.nix
        ../modules/maintenance.nix
        ../modules/services/postgresql.nix
      ];

      sops.secrets."keys/nix-cache-signing" = {
        owner = "root";
        group = "root";
        mode = "0400";
        restartUnits = [ "harmonia.service" ];
      };

      services = {
        # nixos-install generates host keys during install; the openssh module
        # does the same here, so ensure-host-key migrates a real first-boot key.
        openssh.enable = true;
        postgresql.enable = true;

        harmonia.cache = {
          enable = true;
          signKeyPaths = [ config.sops.secrets."keys/nix-cache-signing".path ];
          settings = {
            bind = "127.0.0.1:${toString nix-cache.port}";
            priority = 35;
            real_nix_store = "/nix/store";
            nix_db_path = "/var/lib/nix-cache/db.sqlite";
          };
        };
      };

      systemd = {
        tmpfiles.rules = [ "d /var/lib/nix-cache 0755 root root -" ];
        services = {
          hydra-cache-init = {
            before = [ "harmonia.service" ];
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${pkgs.lib.getExe hydraBridge} init-cache --cache-db /var/lib/nix-cache/db.sqlite";
            };
          };
          harmonia = {
            after = [ "hydra-cache-init.service" ];
            requires = [ "hydra-cache-init.service" ];
            serviceConfig.ReadOnlyPaths = [ "/var/lib/nix-cache" ];
          };
        };
      };
    };

  nodes = {
    survivor = {
      virtualisation.memorySize = 1024;
      # The test framework puts the shared vlan-1 network on eth1 (its
      # default `virtualisation.vlans = [ 1 ]`; QEMU's built-in NIC keeps
      # eth0), so the registry LAN addresses go on eth1.
      networking.interfaces.eth1.ipv4.addresses = [
        {
          address = gateway;
          prefixLength = 24;
        }
      ];
    };

    rebuilt = {
      imports = [ ../modules/services/ingress/nginx ];
      services.nginx.enable = true;
      yi.ingress.role = "local";
      # The ingress is mTLS in production; the drill has no service CA or sops
      # keys, and what it verifies is recovery, so it keeps plain HTTP.
      yi.mtls.enable = false;
      virtualisation = {
        memorySize = 2048;
        # Sparse qcow2 sized for the runbook layout (1 GiB ESP + 32 GiB swap).
        emptyDiskImages = [ 36864 ];
      };
      networking.interfaces.eth1.ipv4.addresses = [
        {
          address = lan;
          prefixLength = 24;
        }
      ];
    };
  };

  testScript = ''
    import base64

    secret_path = "/run/secrets/keys/nix-cache-signing"
    host_key = "/persist/keys/ssh/ssh_host_ed25519_key"
    sops_yaml = "/persist/keys/sops/secrets.yaml"
    repo_yaml = "/root/repo/.sops.yaml"  # stands in for the repo's rendered .sops.yaml
    ingress = "http://${lan}:${toString ingress.port}"
    cache_host = "Host: ${domain}"
    # The enrollment steps, shared by both nodes' walks.
    enroll = (
        f"ensure-host-key {host_key} yifuwuqi"
        f" && derive-age-key {host_key} /root/.config/sops/age/keys.txt root:root"
        f" && ensure-age-pq-key > /tmp/age-pq.pub"
    )

    start_all()

    with subtest("first boot is the honest empty-machine state"):
        for m in (survivor, rebuilt):
            m.wait_for_unit("postgresql.service")
            # No host identity at /persist: sops cannot decrypt anything yet.
            m.wait_until_succeeds("systemctl is-failed --quiet sops-install-secrets.service")
            m.fail("systemctl start harmonia.service")
            m.fail("systemctl is-active --quiet harmonia.service")
            m.fail(f"test -e {secret_path}")

    with subtest("survivor walks the enrollment path with the real scripts"):
        survivor.succeed(enroll)
        # nixos-install-style migration: the /persist key IS the first-boot key.
        etc_pub = survivor.succeed("cat /etc/ssh/ssh_host_ed25519_key.pub").strip()
        survivor_pub = survivor.succeed(f"cat {host_key}.pub").strip()
        assert etc_pub == survivor_pub, "host key was regenerated instead of migrated"
        sr = survivor.succeed(f"ssh-pub-to-age '{survivor_pub}'").strip()
        survivor.succeed("test \"$(stat -c '%a:%U:%G' /persist/keys/sops/age-pq.key)\" = 600:root:root")
        spq = survivor.succeed("cat /tmp/age-pq.pub").strip()
        assert spq.startswith("age1pq1"), "age-pq recipient missing"

        sign_key = survivor.succeed(
            "nix --extra-experimental-features nix-command key generate-secret --key-name ${domain}-1"
        ).strip()
        survivor.succeed(
            "printf 'keys:\\n  nix-cache-signing: %s\\n' "
            f"'{sign_key}' >/tmp/secrets-plain.yaml"
        )
        # /persist/keys/sops exists with the declarative layout from
        # secrets/sops.nix (boot tmpfiles); only the repo copy and rules
        # render inside sync-secrets cannot run here.
        # Hostname yifuwuqi no longer passes the SSH host key to
        # sops-install-secrets, so the first ciphertext has to include the
        # pq recipient minted above.
        survivor.succeed(f"sops --encrypt --age {sr},{spq} /tmp/secrets-plain.yaml > {sops_yaml}")
        survivor.succeed(f"rm /tmp/secrets-plain.yaml; chmod 0600 {sops_yaml}")
        survivor.succeed("systemctl restart sops-install-secrets.service")
        owner = survivor.succeed(f"stat -c '%U:%G:%a' {secret_path}").strip()
        assert owner == "root:root:400", f"secret rendered as {owner}"
        survivor.succeed(
            "systemctl reset-failed harmonia.service harmonia.socket"
            " && systemctl restart harmonia.socket hydra-cache-init.service harmonia.service"
        )
        survivor.wait_for_unit("harmonia.service")
        survivor.wait_for_open_port(${toString nix-cache.port})
        info = survivor.succeed("curl -sf http://127.0.0.1:${toString nix-cache.port}/nix-cache-info")
        assert "Priority: 35" in info, f"unexpected cache info: {info!r}"

    with subtest("survivor produces the backup artifacts"):
        survivor.succeed(
            "runuser -u postgres -- psql -d forgejo -c 'create table if not exists drill_recovery (proof text)'"
        )
        survivor.succeed(
            "runuser -u postgres -- psql -d forgejo -c \"insert into drill_recovery values ('restored-payload')\""
        )
        survivor.succeed("runuser -u postgres -- pg_dump -d forgejo -f /tmp/forgejo.sql")

    with subtest("rebuilt reinstalls onto the prepared disk"):
        # Safety guards rehearsed: the running-root disk (/dev/vda) and the
        # prepared disk once its root partition is mounted must both refuse.
        rebuilt.fail("bootstrap-disk /dev/vda /mnt")
        rebuilt.succeed("bootstrap-disk /dev/vdb /persist")
        rebuilt.succeed("findmnt -t ext4 /persist")
        rebuilt.fail("bootstrap-disk /dev/vdb /tmp")
        rebuilt.succeed("lsblk -o PARTLABEL /dev/vdb | grep -q BOOT")
        # The declarative /persist layout (keys, sops, postgres roots; see
        # secrets/sops.nix and modules/services/postgresql.nix) re-creates on
        # the mounted disk in one sweep.
        rebuilt.succeed("systemd-tmpfiles --create")
        rebuilt.succeed(enroll)
        rebuilt.succeed("cp /tmp/age-pq.pub /tmp/shared/rebuilt-age-pq.pub")
        rebuilt_pub = rebuilt.succeed(f"cat {host_key}.pub").strip()
        rr = rebuilt.succeed(f"ssh-pub-to-age '{rebuilt_pub}'").strip()
        assert sr != rr, "rebuilt regenerated the survivor's identity"

    with subtest("survivor rekeys the secrets for the new identity"):
        rpq = survivor.succeed("cat /tmp/shared/rebuilt-age-pq.pub").strip()
        assert rpq.startswith("age1pq1") and rpq != spq, "rebuilt age-pq recipient missing"
        rules = (
            r"""${rulesTemplate}"""
            .replace("@SURVIVOR_R@", sr)
            .replace("@REBUILT_R@", rr)
            .replace("@SURVIVOR_PQ@", spq)
            .replace("@REBUILT_PQ@", rpq)
        )
        b64 = base64.b64encode(rules.encode()).decode()
        # The runbook's move, shape for shape: a "repo" copy of the secrets
        # file beside the rendered .sops.yaml, `sops updatekeys -y
        # secrets/secrets.yaml` from that directory (creation rules match
        # paths relative to the config), then the sync-secrets-style copy
        # back to /persist.
        survivor.succeed(
            "mkdir -p /root/repo/secrets"
            f" && cp {sops_yaml} /root/repo/secrets/secrets.yaml"
            f" && echo {b64} | base64 -d > {repo_yaml}"
        )
        survivor.succeed(
            "cd /root/repo"
            ' && SOPS_AGE_KEY="$(cat /root/.config/sops/age/keys.txt)" sops updatekeys -y secrets/secrets.yaml'
        )
        survivor.succeed("grep -q age1pq1 /root/repo/secrets/secrets.yaml")
        survivor.succeed(f"install -m 0600 -o root -g root /root/repo/secrets/secrets.yaml {sops_yaml}")
        survivor.succeed(f"cp {sops_yaml} /tmp/forgejo.sql /tmp/shared/")

    with subtest("rebuilt restores identity, secrets, and data"):
        rebuilt.succeed(f"install -m 0600 -o root -g root /tmp/shared/secrets.yaml {sops_yaml}")
        rebuilt.succeed("cp /tmp/shared/forgejo.sql /tmp/")
        # Postgres moves onto the prepared disk: the tmpfiles sweep above
        # recreated the data roots there and a restart initdb's a fresh
        # cluster to restore into.
        rebuilt.succeed("systemctl restart postgresql.service")
        rebuilt.wait_for_unit("postgresql.service")
        # The ensure* setup unit (registry databases, roles) is a oneshot;
        # restart it so the fresh on-disk cluster gets them back.
        rebuilt.succeed("systemctl restart postgresql-setup.service")
        rebuilt.wait_for_unit("postgresql-setup.service")
        rebuilt.succeed("runuser -u postgres -- psql -d forgejo -f /tmp/forgejo.sql >/dev/null")
        row = rebuilt.succeed("runuser -u postgres -- psql -tAd forgejo -c 'select proof from drill_recovery'").strip()
        assert row == "restored-payload", f"pg restore returned {row!r}"

        rebuilt.succeed("systemctl restart sops-install-secrets.service")
        decrypted = rebuilt.succeed(f"cat {secret_path}").strip()
        assert decrypted == sign_key, "rekeyed secrets do not decrypt under the rebuilt identity"
        rebuilt.succeed(
            "systemctl reset-failed harmonia.service harmonia.socket"
            " && systemctl restart harmonia.socket hydra-cache-init.service harmonia.service"
        )
        rebuilt.wait_for_unit("harmonia.service")
        rebuilt.wait_for_open_port(${toString nix-cache.port})

    with subtest("restored state is served through the real local ingress"):
        survivor.wait_until_succeeds("ping -c 1 -W 1 ${lan}")
        # The gateway allowlist in proxy-vhosts.nix admits only yirukou's LAN
        # address; the survivor holds it, so it can fetch /nix-cache-info from
        # the restored Harmonia daemon through the local ingress.
        cache_info = survivor.wait_until_succeeds(
            f"curl -sf -H '{cache_host}' {ingress}/nix-cache-info"
        )
        assert "Priority: 35" in cache_info, f"unexpected ingress cache info: {cache_info!r}"
        # An unindexed path must return 404 (isolated Harmonia DB, never host store).
        missing = survivor.succeed(
            f"curl -s -o /dev/null -w '%{{http_code}}' -H '{cache_host}' "
            f"{ingress}/00000000000000000000000000000000.narinfo"
        ).strip()
        assert missing == "404", f"unexpected status for unindexed path: {missing}"
        # A non-gateway source is denied at the door, exactly as in production.
        denied = rebuilt.succeed(
            f"curl -s -o /dev/null -w '%{{http_code}}' -H '{cache_host}' {ingress}/"
        ).strip()
        assert denied == "403", f"ingress answered {denied} to a non-gateway peer"

    with subtest("generate converges an unseeded CA host instead of failing"):
        # setup-sops chains `mtls-pki-generate` (nix run .#secrets). This node
        # is the registry's CA host, so an unseeded run mints the CA and its
        # own pair rather than exiting: the command is the seed, not a
        # follower. The peer half of the mesh needs SSH to yirukou, which the
        # drill does not have, so it warns and leaves the pair staged here.
        rebuilt.succeed("mtls-pki-generate")
        rebuilt.succeed("test -e /persist/keys/mtls/service-ca.crt")
        rebuilt.succeed("test -e /persist/keys/mtls/service-ca.key")
        rebuilt.succeed("test -e /persist/keys/mtls/yifuwuqi-server.crt")
        rebuilt.succeed("test -e /persist/keys/mtls/yifuwuqi-client.crt")
        # Own pair is group-readable for the mtls consumers, the CA key never.
        rebuilt.succeed("test \"$(stat -c %a /persist/keys/mtls/service-ca.key)\" = 600")
        rebuilt.succeed("test \"$(stat -c %a /persist/keys/mtls/yifuwuqi-server.key)\" = 640")
        # Idempotent: a second run signs nothing new.
        before = rebuilt.succeed("sha256sum /persist/keys/mtls/*-server.crt")
        rebuilt.succeed("mtls-pki-generate")
        assert rebuilt.succeed("sha256sum /persist/keys/mtls/*-server.crt") == before

    with subtest("rotate re-signs this host's pair against the existing CA"):
        # The CA key is here now, so rotate has to work: it replaces the pair
        # and leaves the CA alone.
        ca = rebuilt.succeed("sha256sum /persist/keys/mtls/service-ca.crt")
        old = rebuilt.succeed("sha256sum /persist/keys/mtls/yifuwuqi-server.crt")
        rebuilt.succeed("mtls-pki-rotate")
        assert rebuilt.succeed("sha256sum /persist/keys/mtls/service-ca.crt") == ca
        new = rebuilt.succeed("sha256sum /persist/keys/mtls/yifuwuqi-server.crt")
        assert new != old, "rotate did not re-sign this host's leaf"

    # The peer half of the mesh opens SSH, which the drill does not have, so
    # the push/skip/unreachable behaviour is covered at implementation time
    # against an ssh stub.
  '';
}
