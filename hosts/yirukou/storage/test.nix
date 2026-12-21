# VM proof for the yirukou storage layout: the initrd-critical binds declared
# as `fileSystems` must order against /persist inside the initrd, and
# impermanence's persistence must survive reboots with the declared modes, a
# stable bound machine-id, uninterrupted persistent journald history, working
# atomic logrotate state updates, and safe legacy /persist/persist cleanup.
# The VM's root disk plays the router's ext4: the runtime disk is a CoW
# overlay of the full-install system image (closure and all) and mounts at
# /persist wholesale, mirroring the in-place cutover, so the /nix bind
# carries a real store exactly like the router will.
{
  impermanence,
}:
{
  name = "yirukou-storage";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        impermanence.nixosModules.impermanence
        ./default.nix
      ];

      # Match yirukou so the VM verifies persistent journald continuity and
      # atomic logrotate state renames inside /var/lib/logrotate.
      services.journald.settings.Journal.Storage = "persistent";
      services.logrotate.enable = true;

      # environment.persistence.users.* and /var/lib/ai-ssh require yi:yi.
      users = {
        users.yi = {
          isNormalUser = true;
          uid = 1000;
          group = "yi";
        };
        groups.yi = { };
      };

      virtualisation = {
        # Switch the runtime disk from the blank ext4 to the contentful
        # system-image overlay (needs the bootloader installed for the
        # runtime disk to adopt the system image as its backing file).
        useBootLoader = true;
        # The store arrives through the /persist -> /nix bind, like
        # production; skip the test infra's separate read-only store disk.
        useNixStoreImage = false;
        # Disables qemu-vm.nix's mkVMOverride replacement of config.fileSystems
        # (qemu-vm.nix:1430) so the VM boots default.nix's real fileSystems merge.
        fileSystems = lib.mkForce { };
      };

      # Only the backing partition identifier differs from production's NVMe UUID.
      fileSystems."/persist".device = lib.mkForce "/dev/disk/by-label/nixos";
    };

  testScript = ''
    import json

    machine.start(allow_reboot=True)
    machine.wait_for_unit("multi-user.target")

    def assert_clean_boot():
        failed = machine.succeed("systemctl list-units --state=failed --no-legend")
        assert failed.strip() == "", failed

    def assert_layout():
        root_line = machine.succeed("findmnt -no TARGET,FSTYPE,SOURCE /").strip()
        assert root_line == "/ tmpfs none", root_line
        root_opts = machine.succeed("findmnt -no OPTIONS /").strip().split(",")
        assert "size=2097152k" in root_opts, root_opts
        assert machine.succeed("stat -c %a /").strip() == "755"
        assert machine.succeed("findmnt -no FSTYPE /persist").strip() == "ext4"
        for path in ["/nix", "/var/log", "/var/lib/nixos"]:
            got = machine.succeed(f"findmnt -no FSTYPE,SOURCE {path}").strip()
            assert got.startswith("ext4") and f"[{path}]" in got, got

    def assert_persistence(machine_id, expected_boots):
        machine.fail("test -e /root/volatile-canary")
        machine.succeed("test -f /persist/persistent-canary")
        machine.succeed("test -f /var/log/persistent-log-canary")
        machine.succeed("test -f /var/lib/private/canary")
        machine.succeed("test -f /var/lib/ai-ssh/canary")
        machine.succeed("grep -q key /home/yi/.ssh/canary")
        machine.succeed('test "$(stat -c %a /home/yi/.ssh)" = 700')
        machine.succeed("grep -q totp /home/yi/.config/google-authenticator/secret")
        machine.succeed('test "$(stat -c %a /home/yi/.config/google-authenticator)" = 700')
        machine.succeed(
            "tmp=$(mktemp /home/yi/.config/google-authenticator/.secret.XXXXXX)"
            " && echo totp > \"$tmp\""
            " && mv \"$tmp\" /home/yi/.config/google-authenticator/secret"
        )
        machine.succeed('test "$(stat -c %a /var/lib/private)" = 700')
        machine.succeed('test "$(stat -c %a /var/lib/logrotate)" = 750')
        machine.succeed('test "$(stat -c %a:%U:%G /var/lib/ai-ssh)" = 700:yi:yi')
        assert machine.succeed("cat /etc/machine-id").strip() == machine_id
        assert machine.succeed("findmnt -no FSTYPE /etc/machine-id").strip() == "ext4"
        assert machine.succeed("findmnt -no FSTYPE /var/lib/logrotate").strip() == "ext4"
        machine.succeed("test -f /var/lib/logrotate/status")
        machine.succeed('test "$(stat -c %a /var/lib/logrotate/status)" = 640')
        machine.succeed("systemctl start logrotate.service")
        machine.fail("test -e /persist/persist")
        machine.succeed("test -f /persist/keys/active-canary")
        journal_dirs = machine.succeed("ls -1 /var/log/journal").strip().splitlines()
        assert journal_dirs == [machine_id], journal_dirs
        boots = json.loads(machine.succeed("journalctl --list-boots -o json --no-pager"))
        assert len(boots) == expected_boots, boots
        assert_clean_boot()

    assert_layout()

    # Bootstrap state the router's live disk already carries that the freshly
    # built image lacks. Building the image ran the node's own impermanence
    # activation, which left self-symlinks where the persisted state files
    # belong; replace them here and let the file units re-run.
    machine.succeed(
        "rm -f /persist/home/yi/.bash_history /persist/root/.bash_history"
        " /persist/var/lib/systemd/random-seed"
        " && : > /persist/home/yi/.bash_history"
        " && : > /persist/root/.bash_history"
        " && : > /persist/var/lib/systemd/random-seed"
    )
    machine.succeed("systemctl restart 'persist-persist-*' systemd-random-seed.service")
    machine.succeed("systemctl reset-failed || true")

    # Prove R /persist/persist removes legacy nested keys without touching
    # active /persist/keys, and logrotate writes its persisted status cleanly.
    machine.succeed(
        "mkdir -p /persist/persist/keys /persist/keys"
        " && touch /persist/persist/keys/legacy /persist/keys/active-canary"
        " && : > /persist/var/lib/logrotate.status"
        " && systemctl restart systemd-tmpfiles-resetup.service"
    )
    machine.fail("test -e /persist/persist")
    machine.fail("test -e /persist/var/lib/logrotate.status")
    machine.succeed("test -f /persist/keys/active-canary")
    machine.succeed("systemctl start logrotate.service")

    # Canary baseline: one per persistence lane plus one volatile file.
    machine.succeed(
        "touch /persist/persistent-canary /root/volatile-canary"
        " /var/log/persistent-log-canary /var/lib/private/canary"
        " /var/lib/ai-ssh/canary"
    )
    machine.succeed("mkdir -p /home/yi/.ssh && echo key > /home/yi/.ssh/canary")
    machine.succeed(
        "mkdir -p /home/yi/.config/google-authenticator"
        " && echo totp > /home/yi/.config/google-authenticator/secret"
    )
    machine_id = machine.succeed("cat /etc/machine-id").strip()
    assert len(machine_id) == 32 and machine_id != "uninitialized", machine_id

    # Two reboots: volatility, persistence, modes, bound machine-id, single-ID
    # journald continuity, logrotate state renames, and a clean unit state must
    # hold every time.
    for cycle in range(2):
        machine.reboot()
        machine.wait_for_unit("multi-user.target")
        assert_layout()
        assert_persistence(machine_id, expected_boots=cycle + 2)
        machine.succeed("touch /root/volatile-canary")
  '';
}
