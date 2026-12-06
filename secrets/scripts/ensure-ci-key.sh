#!/usr/bin/env bash
# Dedicated CI/CD Deployment Key Management
# Mints a deployment keypair in tmpfs when the pub is missing from the committed
# key store (or on --rotate), ingests the private key into SOPS and installs the
# pub via register-keys.
# usage (from the repo root): ensure-ci-key <hostname> <rotate: true|false>
set -euo pipefail

hostname="$1"
rotate="$2"
# Baked in by the package from secrets/keys.nix (registry.ci.deployHost).
CI_HOST="${CI_HOST:?run the wrapped build: nix run .#secrets}"

ci_dir="/run/ci-deploy-key"
ci_keys_dir="$ci_dir/keys"
ci_priv="$ci_keys_dir/deploy"
ci_pub="$ci_priv.pub"

is_registered=false
if [ -s secrets/keys/ci-deploy.pub ]; then
  is_registered=true
fi

# Minting or rotating writes the fleet ciphertext, so it may only happen
# on the runner host: sops set must decrypt the file there, and the
# keypair belongs to forgejo-runner (imported only on CI_HOST).
if [ "$hostname" != "$CI_HOST" ] && { [ "$rotate" = "true" ] || [ "$is_registered" = "false" ]; }; then
  echo "-> refused: the ci deploy key is minted on $CI_HOST (forgejo-runner host); rerun --rotate there" >&2
  exit 1
fi

if [ "$is_registered" = "false" ] || [ "$rotate" = "true" ]; then
  mkdir -p "$ci_keys_dir"
  chmod 0700 "$ci_dir" "$ci_keys_dir"
  chown -R root:root "$ci_dir"

  echo "-> Generating CI deployment key in tmpfs ($ci_priv)..."
  rm -f "$ci_priv" "$ci_pub"
  ssh-keygen -t mldsa44-ed25519 -N "" -f "$ci_priv" -C "nix-builder@$hostname"
  chmod 0600 "$ci_priv"
  chmod 0644 "$ci_pub"
  chown -R root:root "$ci_dir"

  ci_pub_content=$(cat "$ci_pub")

  echo "-> Ingesting the private key into SOPS (keys/deploy)..."
  sops set secrets/secrets.yaml '["keys"]["deploy"]' "$(jq -Rs . <"$ci_priv")"
  register-keys "$hostname" --ci-pub "$ci_pub"
  shred -u "$ci_priv"
  rm -rf "$ci_dir"

  echo "-> CI deployment key rotated, ingested and registered:"
  echo "   $ci_pub_content"
else
  echo "-> ci key ok"
fi
