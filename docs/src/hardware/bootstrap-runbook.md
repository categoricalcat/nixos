# Gang Host Provisioning & Bootstrap Runbook

This runbook provides the definitive, step-by-step procedure for onboarding a new machine into the NixOS gang.

______________________________________________________________________

## 1. Overview of the Bootstrap Workflow

```text
┌─────────────────────────────────────────────────────────────┐
│ 1. Partition & Mount Disks (Ext4 / Btrfs + /persist tree)   │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│ 2. Run nix run .#secrets -- <hostname> (as root)            │
│    ├── Host ED25519 SSH Key -> /persist/keys/ssh            │
│    ├── User Mesh Key        -> ~/.ssh/id_ed25519            │
│    ├── User Git Key         -> ~/.ssh/id_git_ed25519        │
│    └── AI Restricted Key    -> ~/.ssh/id_ai_ed25519         │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│ 3. Register Public Keys in secrets/keys.nix                 │
│    └── Map addresses & roles in modules/addresses/hosts.nix │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│ 4. Re-generate .sops.yaml, Rekey & Sync Secrets (as root)   │
│    nix run .#secrets && sops updatekeys -y ...              │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│ 5. Deploy Initial NixOS System Closure (as root)            │
│    nh os switch (local) or deploy .#<hostname> (remote)     │
└──────────────────────────────┬──────────────────────────────┘
                               │
┌──────────────────────────────▼──────────────────────────────┐
│ 6. Execute Post-Deploy Service Initializations              │
│    (Forgejo, Tailscale)                        │
└─────────────────────────────────────────────────────────────┘
```

______________________________________________________________________

## 2. Step 1: Disk Partitioning & Filesystem Layout

### 2.1 Standard Server / Laptop Layout (Ext4)

`bootstrap-disk` (from the `secrets` package, `secrets/scripts/disk/bootstrap-disk.sh`)
applies the standard layout: GPT with a 1 GiB ESP (`BOOT`), 32 GiB swap
(`SWAP`), and an ext4 root (`ROOT`) carrying `boot/` and `persist/` inside it.
It refuses any disk with a mounted filesystem in its topology — partitions and
LUKS/LVM layers included — which covers the running-root disk. Run it as root
from the repo checkout:

```bash
nix shell .#secrets -c bootstrap-disk /dev/nvme0n1        # mounts root at /mnt
nix shell .#secrets -c bootstrap-disk /dev/nvme0n1 /mnt   # explicit mountpoint
```

The live ISO does not enable flakes: add
`--extra-experimental-features 'nix-command flakes'` after `nix`. Offline,
`bash secrets/scripts/disk/bootstrap-disk.sh /dev/nvme0n1` runs the same script with
the ISO's own tools.

The disaster-recovery drill (`secrets/test.nix`, flake check `dr-recovery`)
runs this exact command on a clean VM disk, so runbook and rehearsal cannot
drift.

#### 2.1.1 Optional LUKS2 encryption (`--encrypt`, plan Stage 6b)

```bash
nix shell .#secrets -c bootstrap-disk --encrypt /dev/nvme0n1
```

`--encrypt` wraps SWAP and ROOT in LUKS2 — `aes-xts-plain64`, 512-bit keys,
`sha512`, `argon2id` with 1 GiB memory and 4 lanes — prompting for one
passphrase (min 8 chars) that opens both containers. The ESP stays
unencrypted (`systemd-boot` reads kernels from it); encrypted swap rules out
hibernation. After the first boot, enroll the TPM2 as an unlocker so only a
PIN is asked (TPM2 machines, e.g. `yixiaoqing`):

```bash
systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=yes /dev/nvme0n1p3
systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=yes /dev/nvme0n1p2   # swap
```

The FIDO2 security key is the hardware fallback (recovery when the TPM is
cleared or the disk moves hosts):

```bash
systemd-cryptenroll --fido2-device=auto /dev/nvme0n1p3
systemd-cryptenroll --fido2-device=auto /dev/nvme0n1p2
```

The passphrase slot stays enrolled as the last resort; `luksDump` lists slots.
The DR drill exercises only the plain positional command, so `--encrypt`
never affects rehearsal.

### 2.2 Workstation Layout (Btrfs with Subvolumes on `yitaishi`)

```bash
mkfs.btrfs -L ROOT /dev/nvme0n1p3
mount /dev/nvme0n1p3 /mnt
btrfs subvolume create /mnt/@
btrfs subvolume create /mnt/@home
umount /mnt

mount -o subvol=@,noatime,compress=zstd /dev/nvme0n1p3 /mnt
mkdir -p /mnt/{boot,home,persist}
mount -o subvol=@home,noatime,compress=zstd /dev/nvme0n1p3 /mnt/home
mount /dev/nvme0n1p1 /mnt/boot
```

______________________________________________________________________

## 3. Step 2: Key & Root Password Provisioning (`setup-sops`)

Run the automated key provisioning script as `root` (`su -`):

```bash
# Clone the repository
git clone https://github.com/categoricalcat/nixos /mnt/home/yi/the.files/nixos

# Run key generator for the target host (as root)
cd /mnt/home/yi/the.files/nixos
nix run .#secrets -- <hostname>
```

This script deterministically generates:

1. `/persist/keys/ssh/ssh_host_ed25519_key` (The host's SSH and SOPS age identity, `0600 root:root`)
1. `/root/.config/sops/age/keys.txt` (Derived host age private key for `root`)
1. `~yi/.ssh/id_ed25519` (User inter-host mesh SSH key, passphrase-less)
1. `~yi/.ssh/id_git_ed25519` (Git signing & commit key)
1. `~yi/.ssh/id_ai_ed25519` (Restricted `ai-ssh` read-only key)

### Client Root Password Seed (`yitaishi` / `yixiaoqing`)

Because `sudo` is disabled gang-wide and `yi` is not in `wheel`, interactive client machines (`yitaishi`, `yixiaoqing`) elevate locally via `su -` backed by `/persist/keys/passwords/root` (while servers lock local root passwords and accept key-based `ssh root@<server>` from client root). On a new client host, seed `/persist/keys/passwords/root` as `root`:

```bash
install -d -m 0700 -o root -g root /persist/keys/passwords
mkpasswd -m yescrypt > /persist/keys/passwords/root
chmod 0600 /persist/keys/passwords/root
```

*(User passwords for `yi` and `workd` are mutable in `/etc/shadow`; set them after boot with `passwd yi` as root.)*

______________________________________________________________________

## 4. Step 3: Registering Keys & Addresses

Public keys live in the committed store `secrets/keys/<host>/`. `secrets/keys.nix`
reads those files through `pub`; do not paste key strings into `keys.nix`.

1. Run `nix run .#secrets -- <hostname>` as root so the minted pubs land in
   `secrets/keys/`.
1. Add the hostname to `keyed` in `secrets/keys.nix` and set `allow` policy.
   Host identity uses the PQ pubs (`sshPq`, `agePq`) plus the classical `age`
   recipient the tree still reads.
1. Open `modules/addresses/hosts.nix` and add the host's networking parameters
   (IPs, `mkSsh` listen addresses, `mkNixBuild` specs). `yichuang` stays out of
   that registry.

Ciphertext: gang hosts receive `secrets/secrets.yaml`. `yixiaoqing` keeps a
locally minted file under `/persist/keys/sops/secrets.yaml`.

______________________________________________________________________

## 5. Step 4: Rekeying Secrets

As `root` (`su -`) on an existing configured host, regenerate `.sops.yaml` with the new host's age recipient, rekey `secrets/secrets.yaml`, and sync `/persist/keys/sops/secrets.yaml`:

```bash
su -
cd /home/yi/the.files/nixos

# 1. Regenerate .sops.yaml from secrets/keys.nix
nix run .#secrets

# 2. Rekey the encrypted secrets file for all host age recipients
sops updatekeys -y secrets/secrets.yaml

# 3. Sync the rekeyed file to /persist/keys/sops/secrets.yaml (0600 root:root)
nix run .#secrets
```

**On a rebuilt machine**, `sops-install-secrets.service` has already failed at
first boot (no identity at `/persist` yet), and it does not retry on its own:
after the rekeyed `secrets.yaml` and any backed-up data have landed, re-render
the secrets and restart the units that consume them:

```bash
systemctl restart sops-install-secrets.service
systemctl restart harmonia.service      # every unit that wants a sops secret
```

The clean-VM drill (`secrets/test.nix`) rehearses exactly this
sequence — identity regeneration, survivor rekey, restore, re-activation — on
synthetic keys; run it with `nix build .#checks.x86_64-linux.dr-recovery`.

______________________________________________________________________

## 6. Step 5: Initial Installation & Deployment

```bash
# On a fresh installation (as root):
nixos-install --flake .#<hostname> --root /mnt

# On an existing client system (as root via su -):
su -
nh os switch /home/yi/the.files/nixos

# Remote deployment to a server (as root via su -):
su -
cd /home/yi/the.files/nixos
deploy .#<hostname>
```

______________________________________________________________________

## 7. Step 6: Post-Deployment Service Initialization

### 7.1 Hydra CI & Signed Binary Cache (on `yifuwuqi`)

```bash
# 1. Mint & ingest Hydra/Harmonia credentials (as root from repo root)
bash secrets/scripts/ci/ensure-hydra-keys.sh

# 2. Verify coordinator, local builder, and Harmonia units
systemctl status hydra-server hydra-evaluator hydra-queue-runner hydra-builder harmonia hydra-cache-sync.timer

# 3. Verify signed cache endpoint
curl -sf http://127.0.0.1:24209/nix-cache-info
```

### 7.2 Forgejo Git Server (on `yifuwuqi`, as `root`)

```bash
# 1. Create the primary admin account
runuser -u forgejo -- forgejo admin user create \
  --admin \
  --username yi \
  --email catufuzgu@gmail.com \
  --password <temporary-password>

# 2. Create the Forgejo Actions runner token
# Place token into SOPS (as root): sops set secrets/secrets.yaml '["tokens"]["forgejo-runner"]' "<token>"
```

### 7.3 Tailscale Network Authentication (as `root`)

```bash
# Authenticate node to tailnet
tailscale-up
```

______________________________________________________________________

## 8. Source Files

- `secrets/default.nix` (`secrets` package: `setup-sops`, `bootstrap-disk`, the two `mtls-pki-*` commands, and their steps in `secrets/scripts/`)
- `secrets/keys.nix` (`sopsYamlFor`, `sopsYaml`)
- `modules/addresses.nix` (`modules/addresses/*.nix`)
- `secrets/test.nix` (disaster-recovery drill)
