# shellcheck shell=bash
# Sourced by ci/build.sh and ci/deploy.sh.

case "${NIX_CONFIG:-}" in
*log-format*) ;;
*) export NIX_CONFIG="log-format = raw-with-logs"$'\n'"${NIX_CONFIG:-}" ;;
esac

ATTIC_INTERNAL_URL="${ATTIC_INTERNAL_URL:-http://127.0.0.1:24203}"
ATTIC_CACHE_NAME="${ATTIC_CACHE_NAME:-yi}"

ci_state_base() {
  printf '%s\n' "${CI_STATE_DIR:-/var/lib/nix-builder}"
}

ci_ssh_key() {
  if [ "${SSH_KEY:-}" != "" ]; then
    if [ ! -r "$SSH_KEY" ]; then
      echo "::error::SSH_KEY '$SSH_KEY' is not readable" >&2
      return 1
    fi
    printf '%s\n' "$SSH_KEY"
  elif [ "${GITHUB_EVENT_NAME:-}" != "pull_request" ] && [ -r /var/lib/nix-builder/.ssh/id_deploy ]; then
    # The sops-rendered deploy key (keys.paths.ciDeployKey in
    # secrets/keys.nix); any other filename here would be a stale file.
    printf '%s\n' "/var/lib/nix-builder/.ssh/id_deploy"
  fi
}

ci_tint() {
  printf '\033[%sm%s\033[0m' "$1" "$2"
}

ci_ok() {
  printf '\033[1;32m✔ %s\033[0m%s\n' "$1" "${2:+ $2}"
}

ci_dim() {
  printf '\033[2m• %s\033[0m\n' "$*"
}

ci_err() {
  printf '\033[1;31m✘ %s\033[0m%s\n' "$1" "${2:+ $2}"
}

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
