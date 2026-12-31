#!/usr/bin/env bash
set +x
set -euo pipefail

changes=()
while (($#)); do
  user=$1
  mapfile -t lines <"$2"
  shift 2
  if ((${#lines[@]} != 1)) || [[ ! ${lines[0]} =~ ^\$(y|6|5)\$[./a-zA-Z0-9=$]+\$[./a-zA-Z0-9]{43,86}$ ]]; then
    printf 'Invalid password hash for %s\n' "$user" >&2
    exit 1
  fi
  entry=$(getent shadow "$user")
  IFS=: read -r _ current _ <<<"$entry"
  if [[ $current != "${lines[0]}" ]]; then
    changes+=("$user:${lines[0]}")
  fi
done

if ((${#changes[@]})); then
  printf '%s\n' "${changes[@]}" | chpasswd --encrypted
fi
