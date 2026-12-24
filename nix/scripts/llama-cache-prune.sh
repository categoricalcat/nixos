#!/usr/bin/env bash
# Prune unused Hugging Face model caches for a host's active llama.cpp presets.
# Dry run by default; `--delete` removes unused entries and restarts llama-cpp.service.
# Packaged as `llama-cache-prune` by modules/services/ai/llama-cpp.nix.
set -euo pipefail

delete=0
if (($# == 1)) && [[ $1 == "--delete" ]]; then
  delete=1
elif (($# != 0)); then
  echo "usage: llama-cache-prune [--delete]" >&2
  exit 2
fi

repos_file="${LLAMA_CACHE_REPOS_FILE:-}"
if [[ -z $repos_file || ! -r $repos_file ]]; then
  echo "llama-cache-prune: LLAMA_CACHE_REPOS_FILE missing or unreadable (run the packaged llama-cache-prune command)" >&2
  exit 2
fi

repos=()
while IFS= read -r repo; do
  if [[ -n $repo ]]; then
    repos+=("$repo")
  fi
done <"$repos_file"

if ((${#repos[@]} == 0)); then
  echo "llama-cache-prune: active repo list is empty; refusing" >&2
  exit 1
fi

cache_arg="${LLAMA_CACHE:-/var/cache/llama-cpp}"
cache=$(readlink -f -- "$cache_arg")
if [[ ! -d $cache || ! -r $cache || ! -x $cache ]]; then
  echo "llama-cache-prune: cache directory not found or unreadable: $cache_arg (run with sudo)" >&2
  exit 1
fi

classify() {
  local name=$1 repo
  # Preserve internal dirs/files (.cache for Mesa/RADV, .locks for HF).
  if [[ $name == .* ]]; then
    echo "skip"
    return 0
  fi

  if [[ $name == models--* ]]; then
    for repo in "${repos[@]}"; do
      if [[ $name == "models--${repo//\//--}" ]]; then
        echo "keep"
        return 0
      fi
    done
    echo "unused"
  elif [[ $name == *.gguf || $name == *.gguf.etag || $name == manifest=*.json ]]; then
    for repo in "${repos[@]}"; do
      if [[ $name == "${repo//\//_}_"* || $name == "manifest=${repo//\//=}"=* ]]; then
        echo "keep"
        return 0
      fi
    done
    echo "unused"
  else
    echo "skip"
  fi
}

deleted=0
while IFS= read -r -d "" path; do
  name=$(basename -- "$path")
  case "$(classify "$name")" in
  keep) printf 'keep       %s\n' "$name" ;;
  skip) printf 'skip       %s\n' "$name" ;;
  unused)
    size=$(du -sh -- "$path" 2>/dev/null | cut -f1 || echo "?")
    if ((delete)); then
      printf 'delete     %s (%s)\n' "$name" "$size"
      rm -rf -- "$path"
      deleted=$((deleted + 1))
    else
      printf 'would rm   %s (%s)\n' "$name" "$size"
    fi
    ;;
  esac
done < <(find "$cache" -mindepth 1 -maxdepth 1 -print0 | LC_ALL=C sort -z)

if ((delete && deleted > 0)) && [[ -z ${LLAMA_CACHE:-} ]] && systemctl is-active --quiet llama-cpp.service; then
  systemctl restart llama-cpp.service
  printf 'restarted  llama-cpp.service\n'
fi
