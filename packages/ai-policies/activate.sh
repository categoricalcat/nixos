#!/usr/bin/env bash
set -euo pipefail

phase=$1
new=$2
old=$3
home=$(realpath -e -- "$HOME")
sources=$(realpath -e -- "$new/home-files")
store_dir=${sources%/*}
mapfile -t current <"$new/ai-policy-paths"

# Frozen allowlist for the last generation without a policy manifest.
legacy_paths() {
  local root
  printf '%s\n' .{agents,claude,gemini/config}/rules/{code-quality,etiquette,verbosity}.md \
    .cursor/rules/{code-quality,etiquette,verbosity}.mdc \
    .config/{opencode,zed}/AGENTS.md .dsh/AGENTS.md
  for root in .agents .claude .cursor .gemini/config .opencode; do
    printf '%s\n' "$root"/skills/{code-quality,etiquette,fp-check,nixos,verbosity}/SKILL.md \
      "$root"/skills/fp-check/references/{category-theory,haskell,verification}.md \
      "$root"/skills/nixos/references/{module-patterns,packaging-and-shell,review-checklist}.md
  done
}

conflict() {
  printf 'ai-policies: refusing to replace %s; verify ownership before retrying\n' "$1" >&2
  exit 1
}

declare -A previous=() active=()
if [[ -n $old && -d $old/home-files ]]; then
  old_files=$(realpath -e -- "$old/home-files")
  if [[ -f $old/ai-policy-paths ]]; then
    mapfile -t paths <"$old/ai-policy-paths"
  else
    mapfile -t paths < <(legacy_paths)
  fi
  for rel in "${paths[@]}"; do
    if [[ -f $old_files/$rel ]]; then
      previous[$rel]=$old_files/$rel
    fi
  done
fi

keep_retired() {
  printf 'ai-policies: keeping unowned retired policy %s\n' "$1" >&2
}

# Symlinks into another Home Manager generation (e.g. left when a later
# activation hook aborts between linkGeneration and realizeAgentPolicies).
is_hm_policy_link() {
  local rel=$1 link=$2 prefix
  prefix=${link%"/$rel"}
  [[ $prefix != "$link" && $prefix == "$store_dir/"* ]] &&
    [[ ${prefix#"$store_dir/"} =~ ^[0-9a-df-np-sv-z]{32}-home-manager-files$ ]]
}

prepare() {
  local rel=$1 target=$home/$1 prior=${previous[$1]-}
  [[ ! -e $target && ! -L $target ]] && return 0
  if [[ -L $target ]]; then
    local link
    link=$(readlink -- "$target")
    if [[ $link == "$prior" || $link == "$sources/$rel" ]] || is_hm_policy_link "$rel" "$link"; then
      return 0
    fi
    [[ ! -v active[$rel] ]] || conflict "$target"
    keep_retired "$target"
    return 0
  fi
  if [[ -n $prior && -f $target && -O $target && $(stat -c %a -- "$target") == 444 ]] &&
    cmp -s -- "$prior" "$target"; then
    # Return verified copies to HM as links so its backup step never sees a regular file.
    if [[ $phase == release ]]; then
      ln -sfnT -- "$prior" "$target"
    fi
    return 0
  fi
  # Adopt owned 0444 files already byte-identical to the target generation (e.g. left
  # behind after a rollback to a pre-manifest generation) and empty 0-byte runner
  # placeholders (e.g. ~/.gemini/GEMINI.md).
  if [[ -v active[$rel] && -f $target && -O $target ]] &&
    { [[ ! -s $target ]] || { [[ $(stat -c %a -- "$target") == 444 ]] && cmp -s -- "$sources/$rel" "$target"; }; }; then
    if [[ $phase == release ]]; then
      rm -f -- "$target"
    fi
    return 0
  fi
  [[ ! -v active[$rel] ]] || conflict "$target"
  keep_retired "$target"
}

for rel in "${current[@]}"; do
  active[$rel]=1
  previous[$rel]=${previous[$rel]-}
done
for rel in "${!previous[@]}"; do
  [[ $rel == .*/* ]] || conflict "$home/$rel"
  parent=$home/${rel%/*}
  resolved=$(realpath -m -- "$parent")
  if [[ $resolved != "$parent" ]]; then
    if [[ -v active[$rel] ]]; then
      conflict "$parent (resolves to $resolved)"
    fi
    [[ ! -e $home/$rel && ! -L $home/$rel ]] || keep_retired "$home/$rel"
    continue
  fi
  if [[ $phase != realize ]]; then
    prepare "$rel"
  elif [[ -v active[$rel] ]]; then
    target=$home/$rel
    [[ -L $target && $(readlink -- "$target") == "$sources/$rel" ]] || conflict "$target"
    install -m 0444 -T -- "$sources/$rel" "$target"
  fi
done
