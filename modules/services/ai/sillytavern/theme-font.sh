#!/usr/bin/env bash
# Prepend the Nix theme-font block to SillyTavern's mutable user.css.
# A previous block is replaced; every other line is kept.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  printf 'usage: %s <user.css> <block.css>\n' "$0" >&2
  exit 2
fi

target="$1"
block="$2"
target_dir="$(dirname "$target")"

tmp_file=""
cleanup() {
  if [ "$tmp_file" != "" ] && [ -e "$tmp_file" ]; then
    rm -f "$tmp_file"
  fi
}
trap cleanup EXIT

install -d -m 0700 "$target_dir"
tmp_file="$(mktemp "${target_dir}/.user.css.XXXXXX")"
chmod 0600 "$tmp_file"

{
  cat "$block"
  if [ -f "$target" ]; then
    # The generated block's first and last lines define its delimiters.
    awk '
      ARGIND == 1 {
        if (FNR == 1) start = $0
        end = $0
        next
      }
      $0 == start {
        if (skip) exit 1
        skip = 1
        next
      }
      skip && $0 == end { skip = 0; next }
      !skip
      END { if (skip) exit 1 }
    ' "$block" "$target" || {
      printf 'sillytavern-theme-font: refusing to replace an incomplete block in %s\n' "$target" >&2
      exit 1
    }
  else
    printf '/* Put custom styles here. */\n'
  fi
} >"$tmp_file"

mv -f "$tmp_file" "$target"
tmp_file=""
