#!/usr/bin/env bash
set -euo pipefail

app_image="@pinnedAppImage@"
flags=()
flags_file="${XDG_CONFIG_HOME:-$HOME/.config}/fluxer-flags.conf"
fallback_flags_file="$HOME/.var/app/app.fluxer.Fluxer/config/fluxer-flags.conf"

target_flags=""
if [[ -f $flags_file ]]; then
  target_flags="$flags_file"
elif [[ -f $fallback_flags_file ]]; then
  target_flags="$fallback_flags_file"
fi

if [[ $target_flags != "" ]]; then
  while IFS= read -r line || [[ $line != "" ]]; do
    line="$(echo "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [[ -z $line || $line =~ ^# ]] && continue
    flags+=("$line")
  done <"$target_flags"
fi

exec "@appimageRun@" "$app_image" "${flags[@]}" "$@"
