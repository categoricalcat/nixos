#!/usr/bin/env bash
# Mint and ingest Hydra CI + isolated Harmonia cache secrets into SOPS.
# Idempotent: preserves existing keys unless --rotate is passed.
# Never prints secret values; writes only the Ed25519 cache public key to
# secrets/keys/nix-cache.pub and syncs /persist/keys/sops/secrets.yaml.
#
# Usage (as root on yifuwuqi from repo root):
#   bash secrets/scripts/ensure-hydra-keys.sh [--rotate] [--forgejo-status-token]
set -euo pipefail

HYDRA_HOST="${HYDRA_HOST:-yifuwuqi}"
CACHE_KEY_NAME="${CACHE_KEY_NAME:-nix-cache.aset.love-1}"
SOPS_FILE="secrets/secrets.yaml"
PUB_OUT="secrets/keys/nix-cache.pub"

rotate=false
prompt_forgejo_token=false
for arg in "$@"; do
  case "$arg" in
  --rotate) rotate=true ;;
  --forgejo-status-token) prompt_forgejo_token=true ;;
  -h | --help)
    echo "Usage: $0 [--rotate] [--forgejo-status-token]" >&2
    exit 0
    ;;
  *)
    echo "Unknown argument: $arg" >&2
    exit 2
    ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "-> refused: run as root (needs /persist/keys/sops/age-pq.key)" >&2
  exit 1
fi

host=$(hostname)
if [ "$host" != "$HYDRA_HOST" ]; then
  echo "-> refused: Hydra secrets must be minted on $HYDRA_HOST (current host: $host)" >&2
  exit 1
fi

if [ ! -f "$SOPS_FILE" ]; then
  echo "-> refused: $SOPS_FILE not found (run from repo root)" >&2
  exit 1
fi

if [ ! -r /persist/keys/sops/age-pq.key ]; then
  echo "-> refused: /persist/keys/sops/age-pq.key is not readable" >&2
  exit 1
fi

export SOPS_AGE_KEY_FILE=/persist/keys/sops/age-pq.key
unset SOPS_AGE_KEY

tmp_dir="/run/hydra-keys"
cleanup() {
  if [ -d "$tmp_dir" ]; then
    local f
    for f in "$tmp_dir"/*; do
      [ -f "$f" ] && shred -u "$f" 2>/dev/null || true
    done
    rm -rf "$tmp_dir"
  fi
}
trap cleanup EXIT

mkdir -p "$tmp_dir"
chmod 0700 "$tmp_dir"
chown root:root "$tmp_dir"

has_secret() {
  sops -d --extract "$1" "$SOPS_FILE" >/dev/null 2>&1
}

set_secret_from_file() {
  local extract="$1" file="$2"
  sops set "$SOPS_FILE" "$extract" "$(jq -Rs 'sub("\r?\n$"; "")' <"$file")"
}

ensure_token() {
  local name="$1" mode="$2" extract="[\"tokens\"][\"$1\"]"
  if [ "$rotate" = "false" ] && has_secret "$extract"; then
    echo "-> tokens/$name ok (already present)"
    return 0
  fi
  local f="$tmp_dir/$name"
  umask 077
  case "$mode" in
  hex32) openssl rand -hex 32 >"$f" ;;
  pw24) openssl rand -base64 24 | tr '+/' '-_' | tr -d '=\n' >"$f" ;;
  *)
    echo "unknown token mode: $mode" >&2
    exit 1
    ;;
  esac
  echo "-> ingesting tokens/$name into $SOPS_FILE"
  set_secret_from_file "$extract" "$f"
}

ensure_token "hydra-builder" "hex32"
ensure_token "hydra-webhook" "hex32"
ensure_token "hydra-admin-password" "pw24"
ensure_token "hydra-trigger-password" "pw24"

cache_extract='["keys"]["nix-cache-signing"]'
cache_priv="$tmp_dir/nix-cache-signing"
cache_pub="$tmp_dir/nix-cache.pub"
umask 077
if [ "$rotate" = "false" ] && has_secret "$cache_extract"; then
  echo "-> keys/nix-cache-signing ok (already present)"
  sops -d --extract "$cache_extract" "$SOPS_FILE" >"$cache_priv"
else
  echo "-> minting Ed25519 cache signing key ($CACHE_KEY_NAME)"
  nix key generate-secret --key-name "$CACHE_KEY_NAME" >"$cache_priv"
  echo "-> ingesting keys/nix-cache-signing into $SOPS_FILE"
  set_secret_from_file "$cache_extract" "$cache_priv"
fi

nix key convert-secret-to-public <"$cache_priv" >"$cache_pub"
pub_value=$(tr -d '\r\n' <"$cache_pub")
install -d -m 0755 -o yi -g yi "$(dirname "$PUB_OUT")"
printf '%s\n' "$pub_value" | install -m 0644 -o yi -g yi /dev/stdin "$PUB_OUT"
echo "-> wrote public cache key to $PUB_OUT:"
echo "   $pub_value"

if [ "$prompt_forgejo_token" = "true" ]; then
  fj_extract='["tokens"]["hydra-forgejo-status"]'
  fj_file="$tmp_dir/hydra-forgejo-status"
  printf 'Enter Forgejo status API token (write:repository scope, hidden): ' >&2
  IFS= read -r -s fj_token
  printf '\n' >&2
  if [ "$fj_token" = "" ]; then
    echo "-> refused: empty Forgejo token" >&2
    exit 1
  fi
  printf '%s' "$fj_token" >"$fj_file"
  unset fj_token
  echo "-> ingesting tokens/hydra-forgejo-status into $SOPS_FILE"
  set_secret_from_file "$fj_extract" "$fj_file"
fi

echo "-> syncing $SOPS_FILE to /persist/keys/sops/secrets.yaml"
install -d -m 0700 -o root -g root /persist/keys/sops
install -m 0600 -o root -g root "$SOPS_FILE" /persist/keys/sops/secrets.yaml

echo "-> done. Before enabling yi.services.hydra.builder on yitaishi, sync secrets.yaml to yitaishi:"
echo "   ssh -p 24212 root@100.69.0.4 'install -m 0600 -o root -g root /dev/stdin /persist/keys/sops/secrets.yaml' < $SOPS_FILE"
