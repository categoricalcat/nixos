# VM proof for the yirukou storage layout (impermanence plan, Decisions 2
# and 8): the initrd-critical binds declared as `fileSystems` must order
# against /persist inside the initrd, and impermanence's persistence must
# survive reboots with the declared modes, a stable bound machine-id, and
# uninterrupted persistent journald history (Open Question Q1). The VM's
# root disk plays the router's ext4: the runtime disk is a CoW overlay of
# the full-install system image (closure and all) and mounts at /persist
# wholesale, mirroring the in-place cutover, so the /nix bind carries a
# real store exactly like the router will.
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

      # Match yirukou (modules/server-settings.nix) so the VM verifies
      # persistent journald continuity across reboots under one machine-id.
      services.journald.settings.Journal.Storage = "persistent";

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
        machine.succeed('test "$(stat -c %a /var/lib/private)" = 700')
        machine.succeed('test "$(stat -c %a:%U:%G /var/lib/ai-ssh)" = 700:yi:yi')
        assert machine.succeed("cat /etc/machine-id").strip() == machine_id
        for bound_file in ["/etc/machine-id", "/var/lib/logrotate.status"]:
            assert machine.succeed(f"findmnt -no FSTYPE {bound_file}").strip() == "ext4"
        journal_dirs = machine.succeed("ls -1 /var/log/journal").strip().splitlines()
        assert journal_dirs == [machine_id], journal_dirs
        boots = json.loads(machine.succeed("journalctl --list-boots -o json --no-pager"))
        assert len(boots) == expected_boots, boots
        assert_clean_boot()

    assert_layout()

    # Bootstrap state the router's live disk already carries (or Deploy 1
    # pre-creates) that the freshly built image lacks. Building the image ran
    # the node's own impermanence activation, which left self-symlinks where
    # the persisted state files belong; replace them here and let the file
    # units re-run (mount-file.bash only binds or links, it never creates a
    # missing source).
    machine.succeed(
        "rm -f /persist/home/yi/.bash_history /persist/root/.bash_history"
        " /persist/var/lib/logrotate.status /persist/var/lib/systemd/random-seed"
        " && : > /persist/home/yi/.bash_history"
        " && : > /persist/root/.bash_history"
        " && : > /persist/var/lib/logrotate.status"
        " && : > /persist/var/lib/systemd/random-seed"
    )
    machine.succeed("systemctl restart 'persist-persist-*' systemd-random-seed.service")
    machine.succeed("systemctl reset-failed || true")

    # Canary baseline: one per persistence lane plus one volatile file.
    machine.succeed(
        "touch /persist/persistent-canary /root/volatile-canary"
        " /var/log/persistent-log-canary /var/lib/private/canary"
        " /var/lib/ai-ssh/canary"
    )
    machine.succeed("mkdir -p /home/yi/.ssh && echo key > /home/yi/.ssh/canary")
    machine_id = machine.succeed("cat /etc/machine-id").strip()
    assert len(machine_id) == 32 and machine_id != "uninitialized", machine_id

    # Two reboots (Deploy 2 discipline: one boot cannot distinguish a correct
    # bind order from a lucky one). Volatility, persistence, modes, bound
    # machine-id, single-ID journald continuity, and a clean unit state must
    # hold every time.
    for cycle in range(2):
        machine.reboot()
        machine.wait_for_unit("multi-user.target")
        assert_layout()
        assert_persistence(machine_id, expected_boots=cycle + 2)
        machine.succeed("touch /root/volatile-canary")
  '';
}
