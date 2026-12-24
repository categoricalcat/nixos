#!/usr/bin/env bash
set -euo pipefail

BIN=/run/current-system/sw/bin

# Read-only gate for the `ai` user. Dispatch on the first argument, pass the
# remaining args verbatim via "$@" (no eval). A hostile key can only run the
# whitelisted reads below; everything else is rejected.
#
# Whitelisted: hostname, ip (read-only), networkctl, ping, systemctl,
# systemd-analyze (read-only), journalctl, and cat/ls/readlink over the path
# allowlist.

# Path roots read-only commands may touch. /proc and /run stay tiny so
# environ, fd, and runtime sockets outside current-system stay closed.
ALLOWED_ROOTS=(/etc /proc/version /proc/uptime /proc/loadavg /proc/meminfo /proc/cmdline /sys/class/drm /var/log /nix/var/nix/profiles /nix/store /run/current-system)

deny() {
  echo "ai-gate: denied: $*" >&2
  exit 1
}

path_ok() {
  local p="$1" rp lex root
  case "$p" in
  /*) ;;
  *) deny "path not absolute: $p" ;;
  esac
  rp=$("$BIN"/realpath -m "$p")
  case "$rp" in
  */secrets* | */keys* | *id_*ed25519* | *ssh_host* | */.ssh/*)
    deny "path is protected/secret: $p"
    ;;
  esac
  for root in "${ALLOWED_ROOTS[@]}"; do
    case "$rp" in
    "$root" | "$root"/*) return 0 ;;
    esac
  done
  # DRM class entries are symlinks into /sys/devices/.../drm/.
  lex=$("$BIN"/realpath -ms "$p")
  case "$lex" in
  /sys/class/drm | /sys/class/drm/*)
    case "$rp" in
    /sys/devices/*) return 0 ;;
    esac
    ;;
  esac
  deny "path outside allowlist: $p"
}

# Reconstruct argv from the ai-ssh protocol: "v1" then one base64 token per
# argument. Tokens are base64 (no whitespace) so word-splitting is safe, and
# each is decoded verbatim (no eval), preserving spaces/quotes.
if [ "$#" -eq 0 ]; then
  if [ "${SSH_ORIGINAL_COMMAND:-}" = "" ]; then
    deny "no command provided"
  fi
  read -r -a TOK <<<"$SSH_ORIGINAL_COMMAND"
  if [ "${TOK[0]:-}" != "v1" ]; then
    deny "unrecognized command protocol"
  fi
  ARGS=()
  for t in "${TOK[@]:1}"; do
    d=$(printf '%s' "$t" | "$BIN"/base64 -d 2>/dev/null) || deny "bad argument encoding"
    ARGS+=("$d")
  done
  if [ "${#ARGS[@]}" -eq 0 ]; then
    deny "empty command"
  fi
  set -- "${ARGS[@]}"
fi

case "${1:-}" in
hostname)
  shift
  exec "$BIN/hostname" "$@"
  ;;
ip)
  shift
  subargs=()
  for a in "$@"; do
    case "$a" in
    -*) ;; # skip flags
    *) subargs+=("$a") ;;
    esac
  done
  subcmd="${subargs[0]:-}"
  action="${subargs[1]:-show}"
  case "$subcmd" in
  route | r | addr | a | link | l | neighbor | neigh | n | rule | ru | mroute | maddr)
    case "$action" in
    show | list | lst | ls | sh | "")
      exec "$BIN/ip" "$@"
      ;;
    *) deny "ip: write action not allowed: $action" ;;
    esac
    ;;
  *) deny "ip: bad subcommand: $subcmd" ;;
  esac
  ;;
networkctl)
  shift
  case "${1:-status}" in
  status | list | lldp | label | dhcp-lease)
    exec "$BIN/networkctl" "$@"
    ;;
  *) deny "networkctl: bad subcommand: ${1:-}" ;;
  esac
  ;;
ping)
  shift
  exec "$BIN/ping" "$@"
  ;;
systemctl)
  shift
  case "${1:-}" in
  status | is-active | is-failed | is-enabled | show | list-units | list-timers | list-sockets)
    exec "$BIN/systemctl" "$@"
    ;;
  *) deny "systemctl: bad subcommand: ${1:-}" ;;
  esac
  ;;
systemd-analyze)
  shift
  subargs=()
  for a in "$@"; do
    case "$a" in
    --root | --root=* | --image | --image=* | --host | --host=* | -H | -H?* | --machine | --machine=* | -M | -M?* | --generators | --generators=*)
      deny "systemd-analyze: flag not allowed: $a"
      ;;
    -*) ;;
    *) subargs+=("$a") ;;
    esac
  done
  case "${subargs[0]:-time}" in
  time | blame | critical-chain | plot | dot | dump | unit-files | unit-paths | exit-status | capability | syscall-filter | filesystems | architectures | smbios11 | chid | transient-settings | condition | compare-versions | image-policy | calendar | timestamp | timespan | security | has-tpm2 | identify-tpm2 | pcrs | nvpcrs)
    exec "$BIN/systemd-analyze" --no-pager "$@"
    ;;
  *) deny "systemd-analyze: bad subcommand: ${subargs[0]:-}" ;;
  esac
  ;;
journalctl)
  shift
  # Reject follow in every form: --follow, --follow=..., and any short-option
  # cluster containing f (-f, -fu, -uf).
  for a in "$@"; do
    case "$a" in
    --follow | --follow=*) deny "journalctl: follow is not allowed" ;;
    --*) : ;;
    -*f*) deny "journalctl: follow is not allowed" ;;
    esac
  done
  exec "$BIN/journalctl" --no-pager "$@"
  ;;
cat | ls | readlink)
  cmd="$1"
  shift
  for a in "$@"; do
    case "$a" in
    -*) : ;;
    *) path_ok "$a" ;;
    esac
  done
  exec "$BIN/$cmd" "$@"
  ;;
*)
  deny "unknown command: ${1:-}"
  ;;
esac
