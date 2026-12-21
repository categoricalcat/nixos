#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: update-hashes [options] [targets...]

Concurrently update pinned upstream sources and hashes across this NixOS flake.

Options:
  --flake            Run `nix flake update` first
  --rehash           Recompute hashes without bumping versions/revs
  --include-static   Also refresh vendor CDN / static archives
  --list             List all declarative targets and exit
  --repo <path>      Path to flake root (default: auto-detect)
  -v, --verbose      Show full logs for every job
  -h, --help         Show this help text
EOF
}

find_repo_root() {
  local dir="${1:-$PWD}"
  dir=$(realpath "$dir")
  while [[ "$dir" != "/" ]]; do
    if [[ -f "$dir/flake.nix" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
    dir=$(dirname "$dir")
  done
  echo "Could not find flake.nix in current directory or any parent" >&2
  return 1
}

load_nvfetcher_targets() {
  local json
  json=$(UPDATE_HASHES_FILE="$repo/nix/nvfetcher.toml" nix eval \
    --extra-experimental-features nix-command --impure --json \
    --expr '
      let
        t = builtins.fromTOML (builtins.readFile (builtins.getEnv "UPDATE_HASHES_FILE"));
        names = builtins.attrNames t;
      in {
        all = names;
        manual = builtins.filter (k: (builtins.getAttr k t).src ? manual) names;
        docker = builtins.filter (k: (builtins.getAttr k t).fetch ? docker) names;
      }
    ')
  mapfile -t nv_targets < <(jq -r '.all[]' <<<"$json")
  mapfile -t nv_static < <(jq -r '.manual[]' <<<"$json")
  mapfile -t nv_docker < <(jq -r '.docker[]' <<<"$json")
}

build_force_toml() {
  local src_toml="$1" dst_toml="$2"
  shift 2
  local force_list
  force_list=$(printf '%s\n' "$@")
  awk -v list="$force_list" '
    BEGIN {
      n = split(list, arr, "\n")
      for (i = 1; i <= n; i++) if (arr[i] != "") force[arr[i]] = 1
    }
    /^\[[^]]+\][[:space:]]*$/ {
      sec = $0
      sub(/^\[/, "", sec)
      sub(/\][[:space:]]*$/, "", sec)
      in_forced = (sec in force)
      print
      if (in_forced) print "fetch.force = true"
      next
    }
    in_forced && /^[[:space:]]*fetch\.force[[:space:]]*=/ { next }
    { print }
  ' "$src_toml" >"$dst_toml"
}

escape_ere() {
  awk '{ gsub(/[][\\.^$*+?(){}|]/, "\\\\&"); print }' <<<"$1"
}

summarize_ok() {
  local name="$1" log="$2"
  case "$name" in
  nvfetcher)
    awk '
      /^Changes:/ { found = 1; next }
      found && NF { print "  " $0 }
      /^Up to date$/ { up = 1 }
      END { if (!found && up) print "  up to date" }
    ' "$log"
    ;;
  noobai-models)
    awk 'NF { print "  " $0 }' "$log"
    ;;
  *)
    awk '
      /^(Update |Not updating )/ { print "  " $0; found = 1 }
      END { if (!found) print "  ok" }
    ' "$log"
    ;;
  esac
}

# shellcheck disable=SC2329 # invoked indirectly via launch
update_hf_lfs() {
  local lfs_file="$repo/nix/hf-lfs.json"
  local specs updated tmp_out="" key hf_repo file_path oid
  trap 'rm -f "${tmp_out:-}"' EXIT

  specs=$(UPDATE_HASHES_REPO="$repo" nix eval \
    --extra-experimental-features nix-command --impure --json \
    --expr '
      let
        repo = builtins.getEnv "UPDATE_HASHES_REPO";
        lock = builtins.fromJSON (builtins.readFile (repo + "/flake.lock"));
        np = (builtins.getAttr lock.root lock.nodes).inputs.nixpkgs;
        npNode = builtins.getAttr np lock.nodes;
        lib = import ((builtins.fetchTree npNode.locked) + "/lib");
        models = (import (repo + "/modules/services/ai/models.nix") { inherit lib; }).imageModels;
      in lib.concatMap (
        m: lib.mapAttrsToList (_: f: { inherit (f) hfRepo file; }) m.files
      ) (lib.attrValues models)
    ')
  if [[ "$(jq 'length' <<<"$specs")" -eq 0 ]]; then
    echo "noobai-models: no image model files found in modules/services/ai/models.nix" >&2
    return 1
  fi

  updated="{}"
  while IFS=$'\t' read -r hf_repo file_path; do
    key="$hf_repo/$file_path"
    oid=$(
      curl -fsSL \
        -H "Accept: application/json" \
        -H "Content-Type: application/json" \
        -H "User-Agent: nixos-update-hashes/2.0" \
        --data "$(jq -cn --arg p "$file_path" '{paths: [$p]}')" \
        "https://huggingface.co/api/models/$hf_repo/paths-info/main" |
        jq -er '.[0].lfs.oid | ascii_downcase | select(test("^[0-9a-f]{64}$"))'
    )
    updated=$(jq --arg k "$key" --arg v "$oid" '.[$k] = $v' <<<"$updated")
  done < <(jq -r '.[] | [.hfRepo, .file] | @tsv' <<<"$specs")

  tmp_out=$(mktemp "$repo/nix/.hf-lfs.XXXXXX")
  jq -S '.' <<<"$updated" >"$tmp_out"
  if [[ -f "$lfs_file" ]] && cmp -s "$tmp_out" "$lfs_file"; then
    rm -f "$tmp_out"
    tmp_out=""
    echo "current noobai-models"
  else
    mv "$tmp_out" "$lfs_file"
    tmp_out=""
    echo "updated noobai-models"
  fi
}

run_flake=0
rehash=0
include_static=0
list_only=0
verbose=0
repo_arg=""
targets=()

while (($# > 0)); do
  case "$1" in
  --flake) run_flake=1 ;;
  --rehash) rehash=1 ;;
  --include-static) include_static=1 ;;
  --list) list_only=1 ;;
  -v | --verbose) verbose=1 ;;
  --repo)
    shift
    repo_arg="${1:?"--repo requires a path"}"
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  --)
    shift
    targets+=("$@")
    break
    ;;
  -*)
    echo "Unknown option: $1" >&2
    usage >&2
    exit 2
    ;;
  *) targets+=("$1") ;;
  esac
  shift
done

repo=$(find_repo_root "$repo_arg")
cd "$repo"

nv_targets=()
nv_static=()
nv_docker=()
load_nvfetcher_targets

declare -A is_static=() is_known=() is_docker=()
for t in "${nv_targets[@]}"; do
  is_known["$t"]=1
done
for t in "${nv_static[@]}"; do
  is_static["$t"]=1
done
for t in "${nv_docker[@]}"; do
  is_docker["$t"]=1
  # Floating tags keep a manual version; still refresh the digest by default.
  unset "is_static[$t]"
done

nix_update_targets=(eslint-env torrent-indexer sdcpp-webui tpm-fido2 adguard-exporter amplitube)
for t in "${nix_update_targets[@]}"; do
  is_known["$t"]=1
done
is_static["amplitube"]=1
is_known["noobai-models"]=1

if ((list_only)); then
  for t in "${nv_targets[@]}"; do
    printf '%-22s nvfetcher%s%s\n' "$t" "${is_static["$t"]:+ [static]}" "${is_docker["$t"]:+ [docker]}"
  done
  for t in "${nix_update_targets[@]}"; do
    printf '%-22s nix-update%s\n' "$t" "${is_static["$t"]:+ [static]}"
  done
  printf '%-22s hf-lfs\n' "noobai-models"
  exit 0
fi

declare -A selected=() explicit_static=()
unknown=()
if ((${#targets[@]} == 0)); then
  for t in "${nv_targets[@]}"; do
    selected["$t"]=1
  done
  for t in "${nix_update_targets[@]}"; do
    if [[ -z "${is_static["$t"]:-}" ]] || ((include_static || rehash)); then
      selected["$t"]=1
    fi
  done
  selected["noobai-models"]=1
else
  for t in "${targets[@]}"; do
    case "$t" in
    nvfetcher)
      for nv in "${nv_targets[@]}"; do
        selected["$nv"]=1
      done
      ;;
    rustortion)
      selected["rustortion-standalone"]=1
      selected["rustortion-plugin"]=1
      ;;
    *)
      if [[ -n "${is_known["$t"]:-}" ]]; then
        selected["$t"]=1
        if [[ -n "${is_static["$t"]:-}" ]]; then
          explicit_static["$t"]=1
        fi
      else
        unknown+=("$t")
      fi
      ;;
    esac
  done
  if ((${#unknown[@]} > 0)); then
    echo "Unknown target(s): ${unknown[*]}" >&2
    exit 2
  fi
fi

if ((run_flake)); then
  echo "Running nix flake update..."
  nix flake update
fi

tmpdir=$(mktemp -d)
declare -a pids=() names=() logs=()

trap 'rm -rf "$tmpdir"' EXIT
trap 'if ((${#pids[@]} > 0)); then kill "${pids[@]}" 2>/dev/null || true; fi; exit 130' INT TERM

if [[ -z "${GITHUB_TOKEN:-}" ]] && command -v gh >/dev/null 2>&1; then
  GITHUB_TOKEN=$(gh auth token 2>/dev/null || true)
fi
nv_key_args=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  export GITHUB_TOKEN
  keyfile="$tmpdir/keyfile.toml"
  (
    umask 077
    jq -rn --arg token "$GITHUB_TOKEN" '"[keys]\ngithub = " + ($token | tojson)' >"$keyfile"
  )
  nv_key_args=(-k "$keyfile")
fi

launch() {
  local name="$1"
  shift
  local log="$tmpdir/${#pids[@]}.log"
  names+=("$name")
  logs+=("$log")
  ("$@" >"$log" 2>&1) &
  pids+=("$!")
}

selected_nv=()
force_nv=()
for t in "${nv_targets[@]}"; do
  if [[ -n "${selected["$t"]:-}" ]]; then
    selected_nv+=("$t")
    if ((rehash)); then
      force_nv+=("$t")
    elif [[ -n "${is_static["$t"]:-}" ]] && { ((include_static)) || [[ -n "${explicit_static["$t"]:-}" ]]; }; then
      force_nv+=("$t")
    fi
  fi
done

if ((${#selected_nv[@]} > 0)); then
  nv_toml="$repo/nix/nvfetcher.toml"
  if ((${#force_nv[@]} > 0)); then
    nv_toml="$tmpdir/nvfetcher.toml"
    build_force_toml "$repo/nix/nvfetcher.toml" "$nv_toml" "${force_nv[@]}"
  fi
  nv_args=(-j 4 -c "$nv_toml" -o "$repo/nix/sources" "${nv_key_args[@]}")
  if ((rehash)); then
    nv_args+=(-f '^$')
  elif ((${#targets[@]} > 0)); then
    nv_filter=""
    for t in "${selected_nv[@]}"; do
      escaped=$(escape_ere "$t")
      nv_filter+="${nv_filter:+|}^${escaped}$"
    done
    nv_args+=(-f "$nv_filter")
  fi
  launch "nvfetcher" nvfetcher "${nv_args[@]}"
fi

ver_flag=()
if ((rehash)); then
  ver_flag=(--version=skip)
fi

if [[ -n "${selected["eslint-env"]:-}" ]]; then
  eslint_flags=(--version=skip)
  if ((! rehash)); then
    eslint_flags+=(--generate-lockfile)
  fi
  launch "eslint-env" nix-update -f "$repo/nix/update-pkgs.nix" "${eslint_flags[@]}" eslint-env
fi

if [[ -n "${selected["torrent-indexer"]:-}" ]]; then
  launch "torrent-indexer" nix-update -f "$repo/nix/update-pkgs.nix" --use-github-releases "${ver_flag[@]}" torrent-indexer
fi

if [[ -n "${selected["sdcpp-webui"]:-}" ]]; then
  launch "sdcpp-webui" nix-update -f "$repo/nix/update-pkgs.nix" --version=skip sdcpp-webui
fi

branch_flag=(--version=branch)
if ((rehash)); then
  branch_flag=(--version=skip)
fi

for go_pkg in tpm-fido2 adguard-exporter; do
  if [[ -n "${selected["$go_pkg"]:-}" ]]; then
    launch "$go_pkg" nix-update -f "$repo/nix/update-pkgs.nix" "${branch_flag[@]}" "$go_pkg"
  fi
done

if [[ -n "${selected["amplitube"]:-}" ]]; then
  launch "amplitube" nix-update -f "$repo/nix/update-pkgs.nix" --version=skip amplitube
fi

if [[ -n "${selected["noobai-models"]:-}" ]]; then
  launch "noobai-models" update_hf_lfs
fi

ok_indices=()
err_indices=()
for i in "${!pids[@]}"; do
  if wait "${pids[$i]}"; then
    ok_indices+=("$i")
  else
    err_indices+=("$i")
  fi
done

for i in "${ok_indices[@]}"; do
  echo "[ok] ${names[$i]}"
  if ((verbose)); then
    cat "${logs[$i]}"
  else
    summarize_ok "${names[$i]}" "${logs[$i]}"
  fi
done

for i in "${err_indices[@]}"; do
  echo "=== [error] ${names[$i]} ===" >&2
  if ((verbose)); then
    cat "${logs[$i]}" >&2
  else
    tail -n 30 "${logs[$i]}" >&2
  fi
done

exit $((${#err_indices[@]} > 0 ? 1 : 0))
