#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=ci/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SSH_KEY=$(ci_ssh_key)

RUNNER_HOST="yifuwuqi"
EDGE_HOST="yirukou"
DEPLOY_REGISTRY_FILE="${DEPLOY_REGISTRY_FILE:-modules/addresses.nix}"
DEPLOY_REPO="${DEPLOY_REPO:-yi/nixos}"
HYDRA_INTERNAL_URL="${HYDRA_INTERNAL_URL:-http://127.0.0.1:24204}"
NIX_CACHE_INTERNAL_URL="${NIX_CACHE_INTERNAL_URL:-http://127.0.0.1:24209}"
HYDRA_PROJECT="${HYDRA_PROJECT:-nixos}"
HYDRA_JOBSETS="${HYDRA_JOBSETS:-main,develop}"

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
# The `deploy-registry` and `deploy-ssh-port` contracts pin parity
# with flake.deploy.nodes and the shared SSH port across deployable hosts.
ensure_registry() {
  if [ "${#KNOWN_HOSTS[@]}" -gt 0 ]; then
    return 0
  fi
  local reg_json h ip
  reg_json=$(nix eval --json --file "$DEPLOY_REGISTRY_FILE" --apply 'a: {
    sshPort = a.hosts.yifuwuqi.ssh.listenPort;
    hosts = builtins.mapAttrs (_: h: {
      deploy = h.deploy;
      ip = h.network.tailscale.ipv4.host;
    }) a.hosts;
  }') || {
    echo "::error::cannot read deployable hosts from $DEPLOY_REGISTRY_FILE" >&2
    exit 1
  }
  SSH_PORT=$(jq -r '.sshPort' <<<"$reg_json")
  # KNOWN_HOSTS is the activation order: reverse name order, except the edge
  # router goes after the other remotes and the runner goes last.
  while IFS=$'\t' read -r h ip; do
    HOST_IP[$h]="$ip"
    KNOWN_HOSTS+=("$h")
    KNOWN_HOST_MAP[$h]=1
  done < <(jq -r --arg edge "$EDGE_HOST" --arg runner "$RUNNER_HOST" '
    .hosts | to_entries | map(select(.value.deploy)) | reverse
    | map(select(.key != $edge and .key != $runner)) + map(select(.key == $edge)) + map(select(.key == $runner))
    | .[] | [.key, .value.ip] | @tsv' <<<"$reg_json")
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

declare -A wanted=()
for h in "${expanded[@]}"; do
  [ "${KNOWN_HOST_MAP[$h]:-}" != "" ] || {
    echo "::error::Unknown host '$h'. Valid hosts: ${KNOWN_HOSTS[*]}" >&2
    exit 1
  }
  wanted[$h]=1
done
targets=()
for h in "${KNOWN_HOSTS[@]}"; do
  [ "${wanted[$h]:-}" = "" ] || targets+=("$h")
done

SSH_KEY_ARGS=()
if [ "$SSH_KEY" != "" ]; then
  SSH_KEY_ARGS=(-i "$SSH_KEY")
fi
SSH_ROOT_OPTS=(-T -p "$SSH_PORT" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)

hydra_cache_pubkey() {
  if [ "${NIX_CACHE_PUBKEY_FILE:-}" != "" ]; then
    tr -d '\r\n' <"$NIX_CACHE_PUBKEY_FILE"
  elif [ "${NIX_CACHE_PUBKEY:-}" != "" ]; then
    printf '%s' "$NIX_CACHE_PUBKEY"
  elif [ -r secrets/keys/nix-cache.pub ]; then
    tr -d '\r\n' <secrets/keys/nix-cache.pub
  fi
}

# Build-disabled Nix options for Hydra CD: never fall back to compiling in CD.
hydra_nix_opts() {
  local pubkey
  pubkey=$(hydra_cache_pubkey)
  HYDRA_NIX_OPTS=(
    --option max-jobs 0
    --option builders ""
    --option narinfo-cache-negative-ttl 0
    --option extra-substituters "$NIX_CACHE_INTERNAL_URL"
  )
  if [ "$pubkey" != "" ]; then
    HYDRA_NIX_OPTS+=(--option extra-trusted-public-keys "$pubkey")
  fi
}

# Resolve one per-run result keyed by repository, revision, and host via
# the signed, CI-built hydra-bridge package for HEAD (builds disabled).
resolve_targets() {
  local sha status
  sha=$(git rev-parse HEAD 2>/dev/null || true)
  status=$(git status --porcelain 2>/dev/null || true)
  if [ "$sha" = "" ] || [ "$status" != "" ]; then
    echo "::error::Hydra CD gate requires a clean Git revision" >&2
    exit 1
  fi

  local want_json
  want_json=$(printf '%s\n' "${targets[@]}" | jq -R . | jq -s .)
  if [ -s "$DEPLOY_STATE_FILE" ] && jq -e --arg repo "$DEPLOY_REPO" --arg rev "$sha" \
    --argjson want "$want_json" \
    '. as $r | $r.repository == $repo and $r.revision == $rev and ($r.hosts | type == "object") and ($want | all(. as $h | $r.hosts | has($h)))' \
    "$DEPLOY_STATE_FILE" >/dev/null 2>&1; then
    return 0
  fi

  local pubkey
  pubkey=$(hydra_cache_pubkey)
  if [ "$pubkey" = "" ]; then
    echo "::error::NIX_CACHE_PUBKEY or NIX_CACHE_PUBKEY_FILE is required for Hydra CD" >&2
    exit 1
  fi

  local list_nix="" t expected_file checks_file hosts_csv eval_json hydra_bridge_out
  for t in "${targets[@]}"; do
    list_nix+="\"$t\" "
  done
  expected_file=$(mktemp)
  checks_file=$(mktemp)
  # nix/ci.nix takes nixos-<host> and deploy-<host> from nixosConfigurations and
  # deploy.nodes (nix-unit-tests pins this), so one eval yields both files.
  eval_json=$(nix eval --json '.#hydraJobs' --apply "jobs: {
    hosts = builtins.listToAttrs (map (h: let s = builtins.getAttr ''nixos-\${h}'' jobs; w = builtins.getAttr ''deploy-\${h}'' jobs; in { name = h; value = { systemOutPath = s.outPath; systemDrvPath = s.drvPath; wrapperOutPath = w.outPath; wrapperDrvPath = w.drvPath; }; }) [ ${list_nix}]);
    checks = builtins.filter (j: builtins.match ''(nixos|deploy)-.*'' j == null) (builtins.attrNames jobs);
  }")
  jq -c '.hosts' <<<"$eval_json" >"$expected_file"
  jq -c '.checks' <<<"$eval_json" >"$checks_file"
  hosts_csv=$(
    IFS=,
    printf '%s' "${targets[*]}"
  )
  hydra_nix_opts
  hydra_bridge_out=$(nix build --no-link --print-out-paths "${HYDRA_NIX_OPTS[@]}" .#hydra-bridge)
  "$hydra_bridge_out/bin/hydra-bridge" resolve-cd \
    --hydra-url "$HYDRA_INTERNAL_URL" \
    --cache-url "$NIX_CACHE_INTERNAL_URL" \
    --public-key "$pubkey" \
    --project "$HYDRA_PROJECT" \
    --jobsets "$HYDRA_JOBSETS" \
    --repo "$DEPLOY_REPO" \
    --rev "$sha" \
    --hosts "$hosts_csv" \
    --expected-hosts "$expected_file" \
    --expected-checks "$checks_file" \
    --out "$DEPLOY_STATE_FILE" >/dev/null
  rm -f "$expected_file" "$checks_file"
}

target_field() {
  local sha
  sha=$(git rev-parse HEAD 2>/dev/null || true)
  jq -er --arg repo "$DEPLOY_REPO" --arg rev "$sha" --arg h "$1" --arg f "$2" \
    'select(.repository == $repo and .revision == $rev and .hosts[$h].ok == true) | .hosts[$h][$f]' \
    "$DEPLOY_STATE_FILE"
}

gate() {
  local target="$1" sha ok reason eval_id new_system
  sha=$(git rev-parse HEAD 2>/dev/null || true)
  echo "::group::Verify Hydra CD gate for $target"
  if ! jq -e --arg repo "$DEPLOY_REPO" --arg rev "$sha" \
    '.repository == $repo and .revision == $rev and (.hosts | type == "object")' \
    "$DEPLOY_STATE_FILE" >/dev/null 2>&1; then
    echo "::endgroup::"
    echo "::error::per-run CD result is missing, stale, or malformed for $DEPLOY_REPO@$sha" >&2
    exit 1
  fi
  ok=$(jq -r --arg h "$target" '.hosts[$h].ok // false' "$DEPLOY_STATE_FILE")
  if [ "$ok" != "true" ]; then
    reason=$(jq -r --arg h "$target" '.hosts[$h].reason // "unknown reason"' "$DEPLOY_STATE_FILE")
    echo "::endgroup::"
    echo "::error::Hydra CD gate blocked $target: $reason" >&2
    exit 1
  fi
  new_system=$(target_field "$target" toplevel)
  eval_id=$(target_field "$target" evalId)
  ci_ok "Hydra CD gate passed" "for $(ci_tint '1;36' "$target") (eval #$eval_id, $new_system)"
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

# Realise the cached toplevel on the runner (builds disabled) and push it to
# remote targets instead of letting the target substitute alone.
dry_activate() {
  local target="$1" new_system
  echo "::group::Dry-activate $target"
  new_system=$(target_field "$target" toplevel)
  hydra_nix_opts
  nix build --no-link "${HYDRA_NIX_OPTS[@]}" "$new_system"
  [ "$target" = "$(uname -n)" ] || copy_to "$target" "$new_system"
  ssh "${SSH_KEY_ARGS[@]}" "${SSH_ROOT_OPTS[@]}" root@"${HOST_IP[$target]}" \
    'IFS= read -r sys; export PATH="/run/current-system/sw/bin:$PATH"; "$sys/bin/switch-to-configuration" dry-activate' \
    <<<"$new_system"
  ci_ok "Dry-activation succeeded" "for $target"
  echo "::endgroup::"
}

diff_closure() {
  local target="$1" new_system
  echo "::group::Diff package closures for $target"
  new_system=$(target_field "$target" toplevel)

  ssh "${SSH_KEY_ARGS[@]}" "${SSH_ROOT_OPTS[@]}" root@"${HOST_IP[$target]}" \
    'IFS= read -r sys; export PATH="/run/current-system/sw/bin:$PATH"; if command -v dix >/dev/null 2>&1; then dix diff /run/current-system "$sys"; elif [ -x "$sys/sw/bin/dix" ]; then "$sys/sw/bin/dix" diff /run/current-system "$sys"; else nix store diff-closures /run/current-system "$sys"; fi' \
    <<<"$new_system"
  echo "::endgroup::"
}

# Substituted closures carry no .drv files, so cve-scan.sh's --valid-derivers
# lookup misses nixpkgs patch metadata and vulnix flags patched builds (seen on
# yirukou, 2026-11-10). Push the derivation closure in one SSH hop, letting the
# target substitute cached .drvs via -s.
push_derivers() {
  local target="$1" drv="$2"
  [ "$target" = "$(uname -n)" ] && return 0
  echo "::group::Push derivation closure to $target"
  hydra_nix_opts
  if nix copy --derivation --from "$NIX_CACHE_INTERNAL_URL" "${HYDRA_NIX_OPTS[@]}" "$drv" &&
    copy_to "$target" --derivation "$drv"; then
    ci_ok "Derivation closure pushed" "for $target"
  else
    echo "::warning::derivation push failed for $target; vulnix may report patched CVEs until the next deploy"
  fi
  echo "::endgroup::"
}

# switch and boot differ only in data (deploy flag, wording); one body serves both.
deploy_action() {
  local target="$1" new_system new_wrapper label="switch" ok="Live activation complete" note=""
  local -a flags=()
  if [ "$action" = "boot" ]; then
    label="boot"
    flags=(--boot)
    ok="Boot profile staged"
    note=" $(ci_tint 2 '(activates on next reboot)')"
  fi

  echo "::group::Deploy $label $target"
  new_system=$(target_field "$target" toplevel)
  new_wrapper=$(target_field "$target" wrapper)
  local -a deploy_ssh_opts=()
  if [ "${#SSH_KEY_ARGS[@]}" -gt 0 ]; then
    deploy_ssh_opts=(--ssh-opts "${SSH_ROOT_OPTS[*]} ${SSH_KEY_ARGS[*]}")
  fi
  hydra_nix_opts
  nix build --no-link "${HYDRA_NIX_OPTS[@]}" "$new_wrapper" "$new_system"
  deploy --skip-checks --no-progress "${deploy_ssh_opts[@]}" "${flags[@]}" ".#$target" -- "${HYDRA_NIX_OPTS[@]}"
  ci_ok "$ok" "for ${target}${note} ($new_system)"
  echo "::endgroup::"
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
record() {
  local target="$1" rc="$2"
  if [ "$rc" -eq 0 ]; then
    passed+=("$target")
  else
    echo "::endgroup::"
    echo "::error::$action failed for $target (exit $rc); continuing with the remaining hosts" >&2
    failed+=("$target")
  fi
}

case "$action" in
dry | 1-diff | dry-activate | dry-run | diff)
  # Read-only: run the hosts concurrently, then print each log whole, in order.
  logs=$(mktemp -d)
  pids=()
  for target in "${targets[@]}"; do
    (
      set -e
      run_action "$target"
    ) >"$logs/$target" 2>&1 &
    pids+=("$!")
  done
  for i in "${!targets[@]}"; do
    rc=0
    wait "${pids[i]}" || rc=$?
    cat "$logs/${targets[i]}"
    record "${targets[i]}" "$rc"
  done
  rm -rf "$logs"
  ;;
*)
  for target in "${targets[@]}"; do
    # errexit is ignored inside `if`/`||` conditions, so the subshell must run as a plain command.
    set +e
    (
      set -e
      run_action "$target"
    )
    rc=$?
    set -e
    record "$target" "$rc"
  done
  # Derivers follow every activation, so a slow push never delays the next host.
  if [ "$action" != "gate" ]; then
    for target in "${passed[@]}"; do
      push_derivers "$target" "$(target_field "$target" drvPath)"
    done
  fi
  ;;
esac

[ "${GITHUB_OUTPUT:-}" = "" ] || echo "hosts=${passed[*]}" >>"$GITHUB_OUTPUT"
[ "${#passed[@]}" -eq 0 ] || ci_ok "$action passed:" "${passed[*]}"
if [ "${#failed[@]}" -gt 0 ]; then
  ci_err "$action failed:" "${failed[*]}" >&2
  exit 1
fi
