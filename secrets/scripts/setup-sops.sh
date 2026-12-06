#!/usr/bin/env bash
set -euo pipefail

if [ "$EUID" -ne 0 ]; then
  echo "Error: this script must be run as root (su -)." >&2
  exit 1
fi

if [ ! -f secrets/keys.nix ]; then
  echo "Error: run from the repo root (nix run .#secrets)." >&2
  exit 1
fi

ROTATE=false
TARGET_HOST=""

for arg in "$@"; do
  case "$arg" in
  --rotate)
    ROTATE=true
    ;;
  -*)
    echo "Unknown option: $arg" >&2
    exit 1
    ;;
  *)
    if [ "$TARGET_HOST" = "" ]; then
      TARGET_HOST="$arg"
    else
      echo "Unexpected extra positional argument: $arg" >&2
      exit 1
    fi
    ;;
  esac
done

HOSTNAME=${TARGET_HOST:-${HOST:-$(hostname)}}

if [ "$HOSTNAME" = "" ]; then
  echo "Usage: setup-sops [hostname] [--rotate]" >&2
  exit 1
fi

USER_HOME="/home/yi"
HOST_KEY="/persist/keys/ssh/ssh_host_ed25519_key"
HOST_PQ_KEY="/persist/keys/ssh/ssh_host_mldsa44_ed25519_key"
MESH_KEY="$USER_HOME/.ssh/id_ed25519"
GIT_KEY="$USER_HOME/.ssh/id_git_ed25519"
AI_KEY="$USER_HOME/.ssh/id_ai_ed25519"
AI_PQ_KEY="/var/lib/ai-ssh/id_ai_mldsa44_ed25519"

echo "=== setup for $HOSTNAME ==="

ensure-host-key "$HOST_KEY" "$HOSTNAME"
ensure-host-key "$HOST_PQ_KEY" "$HOSTNAME" mldsa44-ed25519

ensure-user-key yi yi "$MESH_KEY" "yi@$HOSTNAME"
ensure-user-key yi yi "$GIT_KEY" "yi@$HOSTNAME-git"
ensure-user-key yi yi "$AI_KEY" "ai@$HOSTNAME"
install -d -o yi -g yi -m 0700 /var/lib/ai-ssh
ensure-user-key yi yi "$AI_PQ_KEY" "ai@$HOSTNAME" mldsa44-ed25519

chown yi:yi "$USER_HOME/.ssh"
chmod 0700 "$USER_HOME/.ssh"

rm -f "$USER_HOME/.config/sops/age/keys.txt"

echo "-> generate sops age identity for root"
derive-age-key "$HOST_KEY" "/root/.config/sops/age/keys.txt" "root:root"
HOST_AGE_PQ=$(ensure-age-pq-key)

HOST_PUB=$(cat "$HOST_KEY.pub")
HOST_PQ_PUB=$(cat "$HOST_PQ_KEY.pub")
MESH_PUB=$(cat "$MESH_KEY.pub")
AI_PUB=$(cat "$AI_KEY.pub")
AI_PQ_PUB=$(cat "$AI_PQ_KEY.pub")
HOST_AGE=$(ssh-pub-to-age "$HOST_PUB")

NEEDS_INSTRUCTIONS=false
if ! grep -Fq "$HOST_PUB" secrets/keys.nix 2>/dev/null; then
  NEEDS_INSTRUCTIONS=true
fi
if ! grep -Fq "$MESH_PUB" secrets/keys.nix 2>/dev/null; then
  NEEDS_INSTRUCTIONS=true
fi
if ! grep -Fq "$AI_PUB" secrets/keys.nix 2>/dev/null; then
  NEEDS_INSTRUCTIONS=true
fi

if [ "$NEEDS_INSTRUCTIONS" = "true" ]; then
  echo "-> Converting public keys to age recipients..."

  echo ""
  echo "=========================================="
  echo "   Add to secrets/keys.nix (machines)     "
  echo "=========================================="
  printf '    %s = {\n      host = {\n        ssh = "%s";\n        age = "%s";\n      };\n      yi.ssh = "%s";\n      ai.ssh = "%s";\n      allow = {\n        root = rootAdmins;\n        yi = [ ];\n        ai = aiAgent;\n      };\n    };\n' \
    "$HOSTNAME" "$HOST_PUB" "$HOST_AGE" "$MESH_PUB" "$AI_PUB"
  echo "-> Add \"$HOSTNAME\" to the keyed machine list."
fi

ensure-ci-key "$HOSTNAME" "$ROTATE"

echo ""
echo "=========================================="
echo "                  keys                    "
echo "=========================================="
GIT_PUB=$(cat "$GIT_KEY.pub")
echo "-> host age:    $HOST_AGE"
echo "-> host agePq:  $HOST_AGE_PQ"
echo "-> host pkey:   $HOST_PUB"
echo "-> host sshPq:  $HOST_PQ_PUB"
echo "-> mesh pkey:   $MESH_PUB"
echo "-> git pkey:    $GIT_PUB"
echo "-> ai pkey:     $AI_PUB"
echo "-> ai sshPq:   $AI_PQ_PUB"
if [ -f "/run/ci-deploy-key/keys/deploy.pub" ]; then
  CI_PUB=$(cat "/run/ci-deploy-key/keys/deploy.pub")
else
  CI_PUB=$(grep -oE 'deployPublicKey\s*=\s*"[^"]+' secrets/keys.nix 2>/dev/null | sed 's/.*"//' || true)
fi
if [ "$CI_PUB" != "" ]; then
  echo "-> ci pkey:     $CI_PUB"
fi
echo ""

sync-secrets

# Chained without arguments: converges this host's mTLS pair and, on the CA
# host, every peer's copy — minting what is missing and pushing only what
# differs, so this stays safe before every switch.
mtls-pki-generate
