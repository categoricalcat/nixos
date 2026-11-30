# shellcheck shell=bash disable=SC2034
# Sourced by ci/build.sh and ci/deploy.sh.

case "${NIX_CONFIG:-}" in
*log-format*) ;;
*) export NIX_CONFIG="log-format = raw-with-logs"$'\n'"${NIX_CONFIG:-}" ;;
esac

GREEN=$'\033[1;32m'
RED=$'\033[1;31m'
CYAN=$'\033[1;36m'
DIM=$'\033[2m'
RESET=$'\033[0m'

STATE_BASE="${CI_STATE_DIR:-/var/lib/nix-builder}"
ATTIC_INTERNAL_URL="${ATTIC_INTERNAL_URL:-http://127.0.0.1:24203}"
ATTIC_CACHE_NAME="${ATTIC_CACHE_NAME:-yi}"
if [ "${SSH_KEY:-}" != "" ]; then
  if [ ! -r "$SSH_KEY" ]; then
    echo "::error::SSH_KEY '$SSH_KEY' is not readable" >&2
    exit 1
  fi
elif [ -r /var/lib/nix-builder/.ssh/id_ed25519 ]; then
  SSH_KEY="/var/lib/nix-builder/.ssh/id_ed25519"
else
  SSH_KEY=""
fi

in_attic() {
  local name="${1%/}"
  name="${name##*/}"
  local hash="${name%%-*}"
  [ "$hash" != "" ] && curl -sf -o /dev/null "$ATTIC_INTERNAL_URL/$ATTIC_CACHE_NAME/$hash.narinfo"
}

# Forgejo returns 404 on UpdateStepSummary and prints a discard warning; skip it there.
can_write_summary() {
  [ "${GITHUB_STEP_SUMMARY:-}" != "" ] && [ "${FORGEJO_ACTIONS:-}" != "true" ] && [ "${GITEA_ACTIONS:-}" != "true" ]
}
