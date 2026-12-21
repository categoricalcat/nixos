#!/usr/bin/env bash
# Hybrid ML-KEM-768 + X25519 age identity. An existing file is kept:
# replacing it would orphan a recipient already recorded in keys.nix.
# usage: ensure-age-pq-key
# stdout: the age1pq1 recipient, one line
set -euo pipefail

key="/persist/keys/sops/age-pq.key"

mkdir -p "$(dirname "$key")"
if [ ! -f "$key" ]; then
  echo "-> Generating age-pq identity..." >&2
  age-keygen -pq -o "$key"
else
  echo "-> age-pq key ok" >&2
fi

chown root:root "$key"
chmod 0600 "$key"
age-keygen -y "$key"
