#!/usr/bin/env bash
set -euo pipefail

fixture="$TMPDIR/fixture"
mkdir -p "$fixture/nix"
touch "$fixture/flake.nix"
cp "$2" "$fixture/nix/nvfetcher.toml"
export HOME="$TMPDIR" NIX_STATE_DIR="$TMPDIR/nix"
run=(timeout 10 "$1" --repo "$fixture")
events="$fixture/events"
trap 'echo "check failed: $BASH_COMMAND" >&2; cat "$events" >&2' ERR

expect_exit() {
  local expected=$1 rc=0
  shift
  "${run[@]}" "$@" >"$events" 2>&1 || rc=$?
  [[ $rc == "$expected" ]]
}

# Exported functions take precedence over the packaged runtime PATH.
nix() {
  if [[ $1 == flake ]]; then
    return "${flake_rc:-0}"
  fi
  command nix --offline "$@"
}
nvfetcher() {
  echo fetching >&2
  read -r -t 5 _ <&3 || return 99
  echo "Up to date"
}
sleep() { exec sleep 0.1; }
nix-update() {
  case "${!#}" in
  torrent-indexer)
    echo failed >&2
    return 7
    ;;
  eslint-env)
    trap 'touch cancelled; exit 143' TERM
    kill -TERM "$$"
    read -r -t 5 _ <&3
    ;;
  *) echo "Update ${!#}" ;;
  esac
}
export -f nix sleep nvfetcher nix-update

expect_exit 0 --help
expect_exit 2 --bogus-flag
expect_exit 2 soularr unknown-target
list_out=$("${run[@]}" --list 2>"$events")
test ! -s "$events"
grep -q '^unitypy ' <<<"$list_out"
grep -q '^amp-locker .*\[static\]$' <<<"$list_out"
grep -q '^amplitube .*\[static\]$' <<<"$list_out"
grep -q '^noobai-models ' <<<"$list_out"

# Already-finished jobs must not wait for the real 30-second timer.
(
  unset -f sleep
  expect_exit 0 sdcpp-webui tpm-fido2 adguard-exporter amplitube
)
test "$(grep -c '^\[ok\]' "$events")" -eq 4

# Only release the first job after observing progress from the CLI.
mkfifo "$fixture/gate"
exec 3<>"$fixture/gate"
live() {
  local trigger=$1
  shift
  "${run[@]}" nvfetcher "$@" 2>&1 | while IFS= read -r line; do
    echo "$line"
    if [[ $line == "$trigger"* ]]; then
      echo proceed >&3
    fi
  done >"$events"
}
live '[running] nvfetcher (' --flake --include-static amplitube
grep -q '^\[time\] flake .* (exit 0)$' "$events"
grep -q '^\[time\] total .* (exit 0)$' "$events"
awk '/^\[ok\] amplitube$/ { seen = 1 } /^  up to date$/ { ok = seen } END { exit !ok }' "$events"
live '[nvfetcher] fetching' --verbose
test "$(grep -c 'fetching' "$events")" -eq 1

expect_exit 1 --verbose torrent-indexer amplitube
grep -q '^\[torrent-indexer\] failed$' "$events"
grep -q '^\[ok\] amplitube$' "$events"

flake_rc=8 expect_exit 8 --flake amplitube
if grep -q 'amplitube' "$events"; then exit 1; fi

expect_exit 130 eslint-env
test -f "$fixture/cancelled"
