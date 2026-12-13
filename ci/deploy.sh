#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=ci/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

STATE_BASE=$(ci_state_base)
SSH_KEY=$(ci_ssh_key)

RUNNER_HOST="yifuwuqi"

OWN_STATE_FILE=0
if [ "${DEPLOY_STATE_FILE:-}" = "" ]; then
  DEPLOY_STATE_FILE=$(mktemp)
  OWN_STATE_FILE=1
  trap '[ "$OWN_STATE_FILE" -eq 1 ] && rm -f "$DEPLOY_STATE_FILE"' EXIT
fi

KNOWN_HOSTS=()
declare -A KNOWN_HOST_MAP=()
declare -A HOST_IP=()
SSH_PORT=""

# Pure-builtins read of modules/addresses.nix (~50ms, zero flake/nixpkgs eval).
# nix/checks/contracts/fleet.nix contracts `deploy-registry` and `deploy-ssh-port` pin parity
# with flake.deploy.nodes and the shared SSH port across deployable hosts.
ensure_registry() {
  if [ "${#KNOWN_HOSTS[@]}" -gt 0 ]; then
    return 0
  fi
  local reg_json h ip has_runner=0
  reg_json=$(nix eval --json --file modules/addresses.nix --apply 'a: {
    sshPort = a.hosts.yifuwuqi.ssh.listenPort;
    hosts = builtins.mapAttrs (_: h: {
      deploy = h.deploy;
      ip = h.network.tailscale.ipv4.host;
    }) a.hosts;
  }') || {
    echo "::error::cannot read deployable hosts from modules/addresses.nix" >&2
    exit 1
  }
  SSH_PORT=$(jq -r '.sshPort' <<<"$reg_json")
  while IFS=$'\t' read -r h ip; do
    HOST_IP[$h]="$ip"
    if [ "$h" = "$RUNNER_HOST" ]; then
      has_runner=1
    else
      KNOWN_HOSTS+=("$h")
    fi
  done < <(jq -r '.hosts | to_entries[] | select(.value.deploy) | [.key, .value.ip] | @tsv' <<<"$reg_json")
  if [ "$has_runner" -eq 1 ]; then
    KNOWN_HOSTS+=("$RUNNER_HOST")
  fi
  for h in "${KNOWN_HOSTS[@]}"; do KNOWN_HOST_MAP[$h]=1; done
}

usage() {
  echo "Usage: $0 <gate|dry|switch|boot|dry-activate|diff|deploy|1-diff|2-deploy> <host...>" >&2
  exit 1
}

if [ "$#" -eq 0 ]; then
  if ! [ -t 0 ] || ! command -v fzf >/dev/null 2>&1; then
    usage
  fi
  action="dry"
else
  action="$1"
  shift
fi

hosts=("$@")
if [ "${#hosts[@]}" -eq 0 ]; then
  if ! [ -t 0 ] || ! command -v fzf >/dev/null 2>&1; then
    usage
  fi
  ensure_registry
  selected=$(printf '%s\n' "${KNOWN_HOSTS[@]}" | fzf -m --prompt="Select host(s) to deploy (TAB to select multiple, Enter to confirm): ")
  [ "$selected" != "" ] || {
    echo "No hosts selected. Aborting." >&2
    exit 1
  }
  readarray -t hosts <<<"$selected"
fi

ensure_registry

expanded=()
for h in "${hosts[@]}"; do
  if [ "$h" = "all" ]; then
    expanded=("${KNOWN_HOSTS[@]}")
    break
  fi
  expanded+=("$h")
done

targets=()
has_runner=0
declare -A seen=()
for h in "${expanded[@]}"; do
  [ "${KNOWN_HOST_MAP[$h]:-}" != "" ] || {
    echo "::error::Unknown host '$h'. Valid hosts: ${KNOWN_HOSTS[*]}" >&2
    exit 1
  }
  [ "${seen[$h]:-}" = "" ] || continue
  seen[$h]=1
  if [ "$h" = "$RUNNER_HOST" ]; then
    has_runner=1
  else
    targets+=("$h")
  fi
done
if [ "$has_runner" -eq 1 ]; then
  targets+=("$RUNNER_HOST")
fi

SSH_KEY_ARGS=()
if [ "$SSH_KEY" != "" ]; then
  SSH_KEY_ARGS=(-i "$SSH_KEY")
fi
SSH_ROOT_OPTS=(-T -p "$SSH_PORT" -o StrictHostKeyChecking=accept-new)

# Resolve {toplevel, drvPath} once for all targets, preferring DEPLOY_STATE_FILE,
# then CI's clean-HEAD eval cache, and falling back to one batched `nix eval`.
resolve_targets() {
  local state="{}"
  if [ -s "$DEPLOY_STATE_FILE" ]; then
    state=$(<"$DEPLOY_STATE_FILE")
  fi

  local sha cache_file
  sha=$(git rev-parse HEAD 2>/dev/null || true)
  cache_file="$STATE_BASE/ci-eval-cache/${sha}.json"
  if [ "$sha" != "" ] && [ -r "$cache_file" ] && [ "$(git status --porcelain 2>/dev/null || true)" = "" ]; then
    state=$(jq -cn --argjson cur "$state" --slurpfile ci "$cache_file" '$ci[0] * $cur')
  fi

  local -a missing=()
  local t
  for t in "${targets[@]}"; do
    if ! jq -e --arg h "$t" '.[$h].toplevel != null and .[$h].drvPath != null' <<<"$state" >/dev/null 2>&1; then
      missing+=("$t")
    fi
  done

  if [ "${#missing[@]}" -gt 0 ]; then
    local list_nix="" evaluated
    for t in "${missing[@]}"; do
      list_nix+="\"$t\" "
    done
    evaluated=$(nix eval --json .#nixosConfigurations --apply "cfgs: builtins.listToAttrs (map (h: { name = h; value = let p = cfgs.\${h}.config.system.build.toplevel; in { toplevel = p.outPath; drvPath = p.drvPath; }; }) [ ${list_nix}])")
    state=$(jq -cn --argjson cur "$state" --argjson eval "$evaluated" '$cur * $eval')
  fi

  printf '%s\n' "$state" >"$DEPLOY_STATE_FILE"
}

target_field() {
  jq -er --arg h "$1" --arg f "$2" '.[$h][$f]' "$DEPLOY_STATE_FILE"
}

gate() {
  local target="$1" new_system
  echo "::group::Verify Attic cache for $target"
  new_system=$(target_field "$target" toplevel)
  if ! in_attic "$new_system"; then
    echo "::endgroup::"
    echo "::error::$new_system is not in attic; wait for CI on ${GITHUB_SHA:-HEAD}" >&2
    exit 1
  fi
  ci_ok "Attic cache hit" "for $(ci_tint '1;36' "$target") ($new_system)"
  echo "::endgroup::"
}

copy_to() {
  local target="$1" nix_ssh_opts="${SSH_ROOT_OPTS[*]}"
  shift
  if [ "${#SSH_KEY_ARGS[@]}" -gt 0 ]; then
    nix_ssh_opts+=" ${SSH_KEY_ARGS[*]}"
  fi
  NIX_SSHOPTS="$nix_ssh_opts" nix copy --substitute-on-destination --no-check-sigs \
    --to "ssh-ng://root@${HOST_IP[$target]}" "$@"
}

# Realise the Attic-cached toplevel on the runner (bypassing any 1h negative
# narinfo cached during CI's `nix-eval-jobs --check-cache-status`) and push it
# to remote targets instead of letting the target substitute alone. Skips
# deploy-rs's redundant flake evaluation.
dry_activate() {
  local target="$1" new_system
  echo "::group::Dry-activate $target"
  new_system=$(target_field "$target" toplevel)
  nix build --no-link --option narinfo-cache-negative-ttl 0 "$new_system"
  [ "$target" = "$(uname -n)" ] || copy_to "$target" "$new_system"
  ssh "${SSH_KEY_ARGS[@]}" "${SSH_ROOT_OPTS[@]}" root@"${HOST_IP[$target]}" \
    'IFS= read -r sys; export PATH="/run/current-system/sw/bin:$PATH"; "$sys/bin/switch-to-configuration" dry-activate' \
    <<<"$new_system"
  ci_ok "Dry-activation succeeded" "for $target"
  echo "::endgroup::"
}

diff_closure() {
  local target="$1" target_ip new_system current_system diff_out
  echo "::group::Diff package closures for $target"
  target_ip="${HOST_IP[$target]}"
  new_system=$(target_field "$target" toplevel)

  current_system=$(ssh "${SSH_KEY_ARGS[@]}" "${SSH_ROOT_OPTS[@]}" root@"$target_ip" \
    "readlink -f /run/current-system || echo unknown")

  diff_out=$(ssh "${SSH_KEY_ARGS[@]}" "${SSH_ROOT_OPTS[@]}" root@"$target_ip" \
    'IFS= read -r sys; export PATH="/run/current-system/sw/bin:$PATH"; if command -v dix >/dev/null 2>&1; then dix diff /run/current-system "$sys"; elif [ -x "$sys/sw/bin/dix" ]; then "$sys/sw/bin/dix" diff /run/current-system "$sys"; else nix store diff-closures /run/current-system "$sys"; fi' \
    <<<"$new_system")

  printf '%s\n' "$diff_out"
  echo "::endgroup::"

  if can_write_summary; then
    {
      printf '## Deployment Preflight: \140%s\140\n\n' "$target"
      printf '| Field | Value |\n| :--- | :--- |\n'
      printf '| **Host** | \140%s\140 (\140%s\140) |\n' "$target" "$target_ip"
      printf '| **Current System** | \140%s\140 |\n' "$current_system"
      printf '| **Target System** | \140%s\140 |\n' "$new_system"
      printf '| **Attic Cache** | Verified in \140%s\140 |\n\n' "${ATTIC_CACHE_NAME:-yi}"
      printf '### Package Closure Diff (\140dix\140)\n\n~~~text\n%s\n~~~\n\n' "$diff_out"
    } >>"$GITHUB_STEP_SUMMARY"
  fi
}

# Substituted closures carry no .drv files, so cve-scan.sh's --valid-derivers
# lookup misses nixpkgs patch metadata and vulnix flags patched builds (seen on
# yirukou, 2026-11-10). Push the derivation closure in one SSH hop, letting the
# target substitute Attic-cached .drvs via -s.
push_derivers() {
  local target="$1" drv="$2"
  [ "$target" = "$(uname -n)" ] && return 0
  echo "::group::Push derivation closure to $target"
  if copy_to "$target" --derivation "$drv"; then
    ci_ok "Derivation closure pushed" "for $target"
  else
    echo "::warning::derivation push failed for $target; vulnix may report patched CVEs until the next deploy"
  fi
  echo "::endgroup::"
}

# switch and boot differ only in data (deploy flag, wording, summary fields);
# one body serves both.
deploy_action() {
  local target="$1" new_system new_drv label heading act field ok note
  local -a flags=()
  case "$action" in
  boot)
    label="boot"
    flags=(--boot)
    heading="Bootloader Staging"
    act="boot (activates on next reboot)"
    field="Staged System"
    ok="Boot profile staged"
    note=" $(ci_tint 2 '(activates on next reboot)')"
    ;;
  *)
    label="switch"
    heading="Live Activation"
    act="switch (with magic rollback)"
    field="Activated System"
    ok="Live activation complete"
    note=""
    ;;
  esac

  echo "::group::Deploy $label $target"
  new_system=$(target_field "$target" toplevel)
  new_drv=$(target_field "$target" drvPath)
  local -a deploy_ssh_opts=()
  if [ "${#SSH_KEY_ARGS[@]}" -gt 0 ]; then
    deploy_ssh_opts=(--ssh-opts "${SSH_ROOT_OPTS[*]} ${SSH_KEY_ARGS[*]}")
  fi
  deploy --skip-checks --no-progress "${deploy_ssh_opts[@]}" ".#$target" "${flags[@]}"
  ci_ok "$ok" "for ${target}${note} ($new_system)"
  echo "::endgroup::"
  push_derivers "$target" "$new_drv"

  if can_write_summary; then
    {
      printf '## %s: \140%s\140\n\n' "$heading" "$target"
      printf -- '- **Action**: \140%s\140\n' "$act"
      printf -- '- **%s**: \140%s\140\n' "$field" "$new_system"
      printf -- '- **Status**: Succeeded\n\n'
    } >>"$GITHUB_STEP_SUMMARY"
  fi
}

run_action() {
  local target="$1"
  case "$action" in
  gate) gate "$target" ;;
  dry | 1-diff)
    dry_activate "$target"
    diff_closure "$target"
    ;;
  dry-activate | dry-run) dry_activate "$target" ;;
  diff) diff_closure "$target" ;;
  switch | deploy | 2-deploy | live | apply | boot) deploy_action "$target" ;;
  *)
    echo "Unknown action: $action" >&2
    usage
    ;;
  esac
}

resolve_targets

passed=()
failed=()
for target in "${targets[@]}"; do
  # errexit is ignored inside `if`/`||` conditions, so the subshell must run as a plain command.
  set +e
  (
    set -e
    run_action "$target"
  )
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    passed+=("$target")
  else
    echo "::endgroup::"
    echo "::error::$action failed for $target (exit $rc); continuing with the remaining hosts" >&2
    failed+=("$target")
  fi
done

[ "${GITHUB_OUTPUT:-}" = "" ] || echo "hosts=${passed[*]}" >>"$GITHUB_OUTPUT"
[ "${#passed[@]}" -eq 0 ] || ci_ok "$action passed:" "${passed[*]}"
if [ "${#failed[@]}" -gt 0 ]; then
  ci_err "$action failed:" "${failed[*]}" >&2
  exit 1
fi
