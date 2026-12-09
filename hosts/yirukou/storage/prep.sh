#!/usr/bin/env bash
set -euo pipefail

# Pre-cutover verification, idempotent /keys staging, and non-secret baseline
# logging for yirukou's impermanence migration (Deploy 1). Must only run while
# "/" is still the persistent Ext4 partition (guarded by ConditionPathIsMountPoint).

root_device="${1:?missing root device path}"
expected_dev=$(readlink -f "$root_device")
if [[ ! -b "$expected_dev" ]]; then
  echo "ABORT: root device not a block device: $root_device -> $expected_dev" >&2
  exit 1
fi

root_fs=$(findmnt -no FSTYPE,SOURCE /)
if [[ "$root_fs" != "ext4 $expected_dev" ]]; then
  echo "ABORT: unexpected root mount: $root_fs (expected ext4 $expected_dev)" >&2
  exit 1
fi

store_fs=$(findmnt -no FSTYPE,SOURCE /nix/store)
if [[ "$store_fs" != "ext4 $expected_dev"* ]]; then
  echo "ABORT: /nix/store not on $expected_dev: $store_fs" >&2
  exit 1
fi

if [[ ! -f /nix/var/nix/db/db.sqlite ]]; then
  echo "ABORT: missing /nix/var/nix/db/db.sqlite" >&2
  exit 1
fi
echo "store-db-ok"

for svc in AdGuardHome kea vector; do
  path="/var/lib/$svc"
  if [[ ! -L "$path" || ! -d "$path" ]]; then
    echo "ABORT: $path is not a live symlink into private/ — update storage/default.nix before cutover" >&2
    exit 1
  fi
  target=$(readlink "$path")
  if [[ "$target" != private/* && "$target" != /var/lib/private/* ]]; then
    echo "ABORT: $path points outside private/: $target" >&2
    exit 1
  fi
  echo "dynamic-user: $path -> $target"
done

required_key_dirs=(
  /persist/keys/ssh
  /persist/keys/sops
)
required_persisted_dirs=(
  /var/lib/acme
  /var/lib/tailscale
  /var/lib/private
  /var/lib/unbound
  /var/lib/redis
  /var/lib/goaccess
  /var/lib/chrony
  /var/lib/systemd/coredump
  /var/lib/systemd/timers
  /var/lib/prometheus-node-exporter
  /var/cache/vulnix
)
for dir in "${required_key_dirs[@]}" "${required_persisted_dirs[@]}"; do
  if [[ ! -d "$dir" ]]; then
    echo "ABORT: missing persisted directory: $dir" >&2
    exit 1
  fi
done

required_files=(
  /etc/machine-id
  /var/lib/logrotate.status
  /var/lib/systemd/random-seed
  /root/.bash_history
  /home/yi/.bash_history
)
for file in "${required_files[@]}"; do
  if [[ ! -f "$file" ]]; then
    echo "ABORT: missing persisted file: $file" >&2
    exit 1
  fi
done

# Copy (never move): live persistent-root services and N-1 rollback read
# <disk>/persist/keys; Deploy 2 mounts <disk> at /persist so <disk>/keys
# becomes /persist/keys.
install -d -m 0755 -o root -g root /keys
rsync -a --delete /persist/keys/ /keys/
if ! diff -rq /persist/keys /keys >/dev/null; then
  echo "ABORT: /keys does not match /persist/keys after rsync" >&2
  exit 1
fi
echo "keys-sync-ok"

echo "== baseline: key dirs =="
for kdir in /keys /keys/ssh /keys/sops /keys/mtls; do
  if [[ -d "$kdir" ]]; then
    ls -ld "$kdir"
  fi
done

echo "== baseline: persisted paths =="
ls -ld "${required_persisted_dirs[@]}" "${required_files[@]}"

echo "== baseline: storage =="
df -h /
du -sh /nix /var/cache/vulnix /var/log

echo "== baseline: identity =="
printf 'machine-id: %s\n' "$(cat /etc/machine-id)"
ts_id=$(tailscale status --json 2>/dev/null | jq -r '.Self.ID // "unavailable"' || echo "unavailable")
printf 'tailscale-id: %s\n' "$ts_id"

echo "== baseline: textfiles =="
ls -1 /var/lib/prometheus-node-exporter/textfile
