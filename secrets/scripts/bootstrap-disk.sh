#!/usr/bin/env bash
# Standard server/laptop disk layout (bootstrap-runbook.md §2.1): GPT with a
# 1 GiB ESP (BOOT), 32 GiB swap (SWAP), and an ext4 root (ROOT) carrying
# boot/ and persist/ inside it. Destructive: erases <device> wholesale; it
# refuses non-whole-disk nodes and any disk with a mounted filesystem or
# active swap in its topology (partitions and LUKS/LVM layers included, so
# the running-root disk is always refused).
# --encrypt (plan Stage 6b) wraps SWAP and ROOT in LUKS2 (aes-xts-plain64
# 512-bit, sha512, argon2id 1 GiB / p4) with one passphrase prompted once
# and piped to both formats — it never appears in argv. The ESP stays
# unencrypted (systemd-boot); at boot both containers ask for the
# passphrase until systemd-cryptenroll adds TPM2/FIDO2 unlock (runbook
# §2.1.1). Encrypted swap rules out hibernation.
# The DR drill (secrets/test.nix) runs this exact command, so runbook and
# rehearsal cannot drift.
# usage: bootstrap-disk [--encrypt] <device> [mountpoint=/mnt]
set -euo pipefail

encrypt=0
if [ "${1:-}" = "--encrypt" ]; then
  encrypt=1
  shift
fi

device="${1:-}"
mountpoint="${2:-/mnt}"

if [ "$EUID" -ne 0 ]; then
  echo "Error: this script must be run as root (su -)." >&2
  exit 1
fi

if [ "$device" = "" ] || [ ! -b "$device" ]; then
  echo "Usage: bootstrap-disk [--encrypt] <device> [mountpoint=/mnt] — <device> must be a block device." >&2
  exit 1
fi

# /dev/disk/by-* symlinks name partitions `-partN`; derive them from the kernel name.
device="$(readlink -f "$device")"

if [ "$(lsblk -dn -o TYPE "$device")" != "disk" ]; then
  echo "Error: refusing to touch $device (must be a whole disk, not a partition/mapper/loop/raid node)." >&2
  exit 1
fi

if [ "$mountpoint" = "" ] || [ "$mountpoint" = "/" ] || { [ -e "$mountpoint" ] && mountpoint -q "$mountpoint"; }; then
  echo "Error: refusing mountpoint '$mountpoint' (must not be / or already mounted)." >&2
  exit 1
fi

# Refuse if any filesystem or swap anywhere in <device>'s topology is active —
# partitions and LUKS/LVM layers included (lsblk walks the whole stack).
# The running root is always mounted, so its disk is always refused here.
if lsblk -rn -o MOUNTPOINTS "$device" | grep -q .; then
  echo "Error: $device or a partition/layer of it is mounted or active swap." >&2
  exit 1
fi

# nvme/mmcblk-style devices need the p separator before the partition number.
case "$device" in
*[0-9]) parts="${device}p" ;;
*) parts="$device" ;;
esac
boot_part="${parts}1"
swap_part="${parts}2"
root_part="${parts}3"

sgdisk -Z \
  -n 1:0:+1G -t 1:ef00 -c 1:BOOT \
  -n 2:0:+32G -t 2:8200 -c 2:SWAP \
  -n 3:0:0 -t 3:8300 -c 3:ROOT \
  "$device"
udevadm settle

mkfs.vfat -F 32 -n BOOT "$boot_part"

# LUKS2 profile (plan Stage 6b): aes-xts-plain64 512-bit keys (256-bit
# security + AES-XTS two-key split), sha512 PBKDF digest, argon2id with
# 1 GiB memory and 4 lanes — the low end of the OWASP recommendation, still
# seconds on this fleet's hardware. The passphrase is read once, piped to
# both luksFormat/open calls without a trailing newline so format and open
# see identical key material, and unset immediately after.
root_src="$root_part"
swap_src="$swap_part"
if [ "$encrypt" = 1 ]; then
  read -rsp "LUKS2 passphrase (swap + root): " passphrase
  echo
  [ "${#passphrase}" -ge 8 ] || {
    echo "Error: passphrase must be at least 8 characters." >&2
    exit 1
  }
  luks_args=(
    luksFormat --type luks2
    --cipher aes-xts-plain64 --key-size 512 --hash sha512
    --pbkdf argon2id --pbkdf-memory 1048576 --pbkdf-parallel 4
    --key-file=- --batch-mode
  )
  printf '%s' "$passphrase" | cryptsetup "${luks_args[@]}" "$root_part"
  printf '%s' "$passphrase" | cryptsetup open --type luks2 --key-file=- "$root_part" root
  printf '%s' "$passphrase" | cryptsetup "${luks_args[@]}" "$swap_part"
  printf '%s' "$passphrase" | cryptsetup open --type luks2 --key-file=- "$swap_part" swap
  unset passphrase
  root_src="/dev/mapper/root"
  swap_src="/dev/mapper/swap"
fi

mkswap -L SWAP "$swap_src"
mkfs.ext4 -F -L ROOT "$root_src"

mkdir -p "$mountpoint"
mount "$root_src" "$mountpoint"
mkdir -p "$mountpoint/boot" "$mountpoint/persist"
mount "$boot_part" "$mountpoint/boot"
swapon "$swap_src"
