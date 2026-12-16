#!/usr/bin/env bash
# Dry run by default; `--delete` removes cached models whose repo is not in models.nix.
# Run as root: the cache is owned by the llama-cpp user.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
cache=$(readlink -f "${LLAMA_CACHE:-/var/cache/llama-cpp}")
registry="$root/modules/services/ai/models.nix"

mapfile -t repos < <(grep -oP 'hfRepo = "\K[^"]+' "$registry" | sort -u)
((${#repos[@]})) || {
  echo "no hfRepo entries in $registry; refusing" >&2; exit 1
}

keep() {
  local name=$1 repo
  for repo in "${repos[@]}"; do
    [[ $name == *"${repo//\//_}"* || $name == *"${repo//\//=}"* ]] && return 0
  done
  return 1
}

find "$cache" -mindepth 1 -maxdepth 1 -print0 | while IFS= read -r -d '' path; do
  name=$(basename "$path")
  if keep "$name"; then
    echo "keep       $name"
  elif [[ ${1:-} == --delete ]]; then
    echo "delete     $name"
    rm -rf -- "$path"
  else
    echo "would rm   $name"
  fi
done
