#!/usr/bin/env bash
set -euo pipefail

# CI orchestrator for `.forgejo/workflows/ci.yml`:
#   eval          — evaluate `.#hydraJobs` once (split across yitaishi & yifuwuqi
#                   by registry `nixBuild.speedFactor`), cache missing `.drv`s in
#                   Attic, verify every `isCached` output against Attic, emit matrix
#   build <item>  — build one evaluated derivation (clean logs) and push to Attic
#   finalize      — pin GC roots on develop/auto-maintenance and print summary

case "${NIX_CONFIG:-}" in
*log-format*) ;;
*) export NIX_CONFIG="log-format = raw-with-logs"$'\n'"${NIX_CONFIG:-}" ;;
esac

GREEN=$'\033[1;32m'
RED=$'\033[1;31m'
DIM=$'\033[2m'
RESET=$'\033[0m'

STATE_BASE="${CI_STATE_DIR:-/var/lib/nix-builder}"
RUN_ID="${GITHUB_RUN_ID:-local}"
RUN_DIR="${RUN_DIR:-$STATE_BASE/ci-runs/$RUN_ID}"
# Kept inside RUN_DIR (never under $STATE_BASE/gcroots/*/*) so attic-closure-keeper's
# glob only sees active system/check/package output roots.
EVAL_GCROOT_DIR="$RUN_DIR/eval-gcroots"
ATTIC_INTERNAL_URL="${ATTIC_INTERNAL_URL:-http://127.0.0.1:24203}"
ATTIC_CACHE_NAME="${ATTIC_CACHE_NAME:-yi}"
REF_NAME="${GITHUB_HEAD_REF:-${GITHUB_REF_NAME:-}}"

usage() {
  echo "Usage: $0 <eval|build <item>|finalize>" >&2
  exit 1
}

probe_remote() {
  timeout 2 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null
}

in_attic() {
  local hash
  hash=$(basename "$1" | cut -d- -f1)
  curl -sf -o /dev/null "$ATTIC_INTERNAL_URL/$ATTIC_CACHE_NAME/$hash.narinfo"
}

mk_select_expr() {
  printf '%s\n' "$@" |
    jq -Rsr 'split("\n")[:-1] | map("\(tojson) = null;") | "jobs: builtins.intersectAttrs { \(join(" ")) } jobs"'
}

append_eval_jobs() {
  jq -c --arg h "$1" '. + {evalHost: $h}' "$2" >>"$RUN_DIR/jobs.jsonl"
}

fail_item() {
  local item="$1" state="$2" rc="$3" msg="$4"
  printf '%s\n' "$state" >"$RUN_DIR/results/$item"
  [ "$msg" = "" ] || printf '%s\n' "$msg" >&2
  exit "$rc"
}

# Partition attrs by eval-cost tier and smooth weighted round-robin using the
# registry `nixBuild.speedFactor` weights (`yitaishi` vs `yifuwuqi`).
partition_attrs() {
  jq -cn --argjson attrs "$1" --argjson rw "$2" --argjson lw "$3" '
    def tier:
      if . == "contracts" then 0
      elif startswith("nixos-") then 1
      elif test("^(shell-|yijia$|docs-registry-sync$|sillytavern-)") then 2
      else 3
      end;
    ($attrs | sort_by([tier, .])) as $sorted
    | if $rw <= 0 then {remote: [], local: $sorted}
      else
        ($rw + $lw) as $total
        | reduce $sorted[] as $a ({cw_r: 0, cw_l: 0, remote: [], local: []};
            .cw_r += $rw | .cw_l += $lw
            | if .cw_r >= .cw_l then .remote += [$a] | .cw_r -= $total
              else .local += [$a] | .cw_l -= $total end
          )
        | {remote, local}
      end
  '
}

# Push paths to Attic using an ephemeral XDG_CONFIG_HOME wiped immediately so
# ATTIC_TOKEN never lingers on disk. `each` pushes one head at a time to stay
# under atticd's 2 MiB axum body limit on large `.drv` closures.
push_to_attic() {
  local mode="$1" label="$2" rc=0 attic_cfg p
  shift 2
  [ "$#" -gt 0 ] || return 0
  : "${ATTIC_TOKEN:?attic token is empty}"
  attic_cfg=$(mktemp -d)
  chmod 700 "$attic_cfg"
  echo "::group::Attic push ($label)"
  if XDG_CONFIG_HOME="$attic_cfg" attic login "$ATTIC_CACHE_NAME" "$ATTIC_INTERNAL_URL" "$ATTIC_TOKEN"; then
    if [ "$mode" = "each" ]; then
      for p in "$@"; do
        XDG_CONFIG_HOME="$attic_cfg" attic push --ignore-upstream-cache-filter "$ATTIC_CACHE_NAME:$ATTIC_CACHE_NAME" "$p" || rc=$?
      done
    else
      XDG_CONFIG_HOME="$attic_cfg" attic push --ignore-upstream-cache-filter "$ATTIC_CACHE_NAME:$ATTIC_CACHE_NAME" "$@" || rc=$?
    fi
  else
    rc=$?
  fi
  echo "::endgroup::"
  rm -rf "$attic_cfg"
  return "$rc"
}

# nix-eval-jobs marks paths cached if present in a local /nix/store or upstream
# substituter even when absent from Attic. Re-verify every `isCached == true`
# output against loopback Attic so missing builds always queue and push to Attic.
verify_attic_cache_hits() {
  local in_file="$1" out_file="$2" attr out_path
  local -a misses=()
  while IFS=$'\t' read -r attr out_path; do
    if ! in_attic "$out_path"; then
      misses+=("$attr")
    fi
  done < <(jq -r 'select(.isCached == true) | .attr as $a | (.outputs // {} | .[] | strings) | [$a, .] | @tsv' "$in_file")

  if [ "${#misses[@]}" -eq 0 ]; then
    cp "$in_file" "$out_file"
    return 0
  fi
  local miss_json
  miss_json=$(printf '%s\n' "${misses[@]}" | jq -R . | jq -s 'unique')
  jq -c --argjson miss "$miss_json" 'if (.attr as $a | $miss | index($a)) then .isCached = false else . end' "$in_file" >"$out_file"
}

eval_local_subset() {
  local out_file="$1" gc_dir="$2"
  shift 2
  if [ "$#" -eq 0 ]; then
    : >"$out_file"
    return 0
  fi
  mkdir -p "$gc_dir"
  local -a cmd=(nix-eval-jobs)
  if ! command -v nix-eval-jobs >/dev/null 2>&1; then
    cmd=(nix run --inputs-from . "nixpkgs#lixPackageSets.lix_2_96.nix-eval-jobs" --)
  fi
  local raw="$out_file.raw" rc=0
  "${cmd[@]}" --flake ".#hydraJobs" --select "$(mk_select_expr "$@")" \
    --force-recurse --check-cache-status --show-trace \
    --workers 2 --max-memory-size 4096 --gc-roots-dir "$gc_dir" >"$raw" || rc=$?
  if [ "$rc" -ne 0 ] && [ ! -s "$raw" ]; then
    echo "::error::local nix-eval-jobs failed (rc=$rc)" >&2
    return "$rc"
  fi
  verify_attic_cache_hits "$raw" "$out_file"
}

eval_all_local() {
  echo "::group::Local evaluation (yifuwuqi)"
  eval_local_subset "$RUN_DIR/local.jsonl" "$EVAL_GCROOT_DIR/local" "$@"
  append_eval_jobs yifuwuqi "$RUN_DIR/local.jsonl"
  echo "::endgroup::"
}

# Pin copied remote `.drv` files in the local GC root dir without building them.
root_remote_drvs() {
  local root_link="$1"
  shift
  [ "$#" -gt 0 ] || return 0
  local drvs_json txt
  drvs_json=$(printf '%s\n' "$@" | jq -R . | jq -s .)
  txt=$(DRVS_JSON="$drvs_json" nix eval --impure --raw --expr '
    builtins.toFile "ci-remote-drvs" (
      builtins.concatStringsSep "\n" (
        map (d: builtins.unsafeDiscardOutputDependency (builtins.storePath d))
            (builtins.fromJSON (builtins.getEnv "DRVS_JSON"))
      )
    )
  ')
  nix-store --add-root "$root_link" --indirect --realise "$txt" >/dev/null
}

# Collect remote JSONL, verify exact attr bijection + Attic cache hits, and pull
# + root any `.drv` whose output or `.drv` is missing from Attic.
collect_remote_eval() {
  local remote_pid="$1" remote_host="$2" nix_ssh_opts="$3" remote_attrs_json="$4"
  local remote_rc=0 drv cached
  wait "$remote_pid" || remote_rc=$?
  [ "$remote_rc" -eq 0 ] && [ -s "$RUN_DIR/remote.raw.jsonl" ] || return 1

  jq -se --argjson want "$remote_attrs_json" '([.[].attr] | sort) == ($want | sort)' \
    "$RUN_DIR/remote.raw.jsonl" >/dev/null 2>&1 || return 1

  verify_attic_cache_hits "$RUN_DIR/remote.raw.jsonl" "$RUN_DIR/remote.jsonl"
  local -a remote_drvs=()
  while IFS=$'\t' read -r drv cached; do
    if [ "$cached" != "true" ] || ! in_attic "$drv"; then
      remote_drvs+=("$drv")
    fi
  done < <(jq -r 'select(.error == null) | [.drvPath, ((.isCached // false) | tostring)] | @tsv' "$RUN_DIR/remote.jsonl")
  [ "${#remote_drvs[@]}" -eq 0 ] && return 0

  NIX_SSHOPTS="$nix_ssh_opts" nix copy --derivation --no-check-sigs \
    --from "ssh-ng://root@${remote_host}" "${remote_drvs[@]}" &&
    root_remote_drvs "$EVAL_GCROOT_DIR/remote-drvs" "${remote_drvs[@]}"
}

# Archive flake to yitaishi and run remote + local evaluation in parallel,
# falling back locally if archive or remote eval fails.
run_shared_eval() {
  local remote_host="$1" remote_port="$2" ssh_key="$3" remote_attrs_json="$4"
  shift 4
  local -a ssh_opts=(-i "$ssh_key" -p "$remote_port" -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=5 -o BatchMode=yes)
  local nix_ssh_opts="${ssh_opts[*]}" store_path last_modified nar_hash rev
  local -a remote_attrs=()
  mapfile -t remote_attrs < <(jq -r '.[]' <<<"$remote_attrs_json")
  IFS=$'\t' read -r store_path last_modified nar_hash rev < <(
    nix flake metadata --json . | jq -r '[.path, (.locked.lastModified | tostring), .locked.narHash, (.locked.rev // "-")] | @tsv'
  )

  echo "::group::Sync flake archive to yitaishi"
  if ! NIX_SSHOPTS="$nix_ssh_opts" nix flake archive --to "ssh-ng://root@${remote_host}" . >/dev/null 2>"$RUN_DIR/archive.err"; then
    printf '%s• Remote archive unavailable — falling back to 100%% local eval%s\n' "$DIM" "$RESET"
    cat "$RUN_DIR/archive.err" >&2
    echo "::endgroup::"
    EVAL_MODE="local fallback (yitaishi archive unavailable)"
    eval_all_local "${remote_attrs[@]}" "$@"
    return 0
  fi
  printf '%s✔ Archived%s %s to yitaishi (%s remote / %s local attrs)\n' \
    "$GREEN" "$RESET" "$store_path" "${#remote_attrs[@]}" "$#"
  echo "::endgroup::"

  local flake_uri="path:${store_path}?lastModified=${last_modified}&narHash=${nar_hash}"
  if [ "$rev" != "-" ]; then flake_uri+="&rev=${rev}"; fi
  flake_uri+="#hydraJobs"

  echo "::group::Parallel evaluation (yitaishi + yifuwuqi)"
  printf 'yitaishi (%s): %s\n' "${#remote_attrs[@]}" "${remote_attrs[*]}"
  printf 'yifuwuqi (%s): %s\n' "$#" "$*"
  # Drop immediately to unprivileged nix-builder on yitaishi with a clean env
  # (root's SSH session exports XDG_DATA_HOME=/root/.local/share -> EACCES).
  printf '%s\n%s\n' "$flake_uri" "$(mk_select_expr "${remote_attrs[@]}")" |
    ssh "${ssh_opts[@]}" "root@${remote_host}" \
      'exec env -i PATH="/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin" HOME=/var/lib/nix-builder USER=nix-builder SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt setpriv --reuid=nix-builder --regid=nix-builder --clear-groups --no-new-privs -- bash -euo pipefail -c '\''IFS= read -r uri; IFS= read -r sel; tmp=$(mktemp -d); trap "rm -rf \"\$tmp\"" EXIT; [ -w "$HOME" ] || export HOME="$tmp"; nix-eval-jobs --flake "$uri" --select "$sel" --force-recurse --check-cache-status --show-trace --workers 4 --max-memory-size 4096 --gc-roots-dir "$tmp"'\''' \
      >"$RUN_DIR/remote.raw.jsonl" 2>"$RUN_DIR/remote.err" &
  local remote_pid=$!

  eval_local_subset "$RUN_DIR/local.jsonl" "$EVAL_GCROOT_DIR/local" "$@"
  if collect_remote_eval "$remote_pid" "$remote_host" "$nix_ssh_opts" "$remote_attrs_json"; then
    echo "::endgroup::"
    append_eval_jobs yitaishi "$RUN_DIR/remote.jsonl"
  else
    echo "::endgroup::"
    echo "::group::Fallback local evaluation for yitaishi slice"
    printf '%s• Remote eval failed; re-evaluating %s attrs locally%s\n' "$DIM" "${#remote_attrs[@]}" "$RESET"
    if [ -s "$RUN_DIR/remote.err" ]; then cat "$RUN_DIR/remote.err" >&2; fi
    EVAL_MODE="local fallback (yitaishi remote eval failed)"
    eval_local_subset "$RUN_DIR/remote-fallback.jsonl" "$EVAL_GCROOT_DIR/remote-fallback" "${remote_attrs[@]}"
    append_eval_jobs yifuwuqi "$RUN_DIR/remote-fallback.jsonl"
    echo "::endgroup::"
  fi
  append_eval_jobs yifuwuqi "$RUN_DIR/local.jsonl"
}

# Push every evaluated `.drv` closure missing from Attic (one head at a time).
push_missing_eval_drvs() {
  local jobs="$RUN_DIR/jobs.jsonl" drv
  local -a missing=()
  while IFS= read -r drv; do
    if [ -e "$drv" ] && ! in_attic "$drv"; then
      missing+=("$drv")
    fi
  done < <(jq -r 'select(.error == null) | .drvPath' "$jobs" | sort -u)
  [ "${#missing[@]}" -gt 0 ] || return 0
  push_to_attic each "eval derivations (${#missing[@]})" "${missing[@]}"
}

# Forgejo returns 404 on UpdateStepSummary and prints a discard warning; skip it there.
can_write_summary() {
  [ "${GITHUB_STEP_SUMMARY:-}" != "" ] && [ "${FORGEJO_ACTIONS:-}" != "true" ] && [ "${GITEA_ACTIONS:-}" != "true" ]
}

# Persist clean-HEAD host eval results for 24h so cd.yml skips preflight re-eval.
write_eval_cache() {
  local jobs="$1" sha cache_dir="$STATE_BASE/ci-eval-cache"
  sha=$(git rev-parse HEAD 2>/dev/null || true)
  [ "$sha" != "" ] && [ "$(git status --porcelain 2>/dev/null || true)" = "" ] || return 0
  mkdir -p "$cache_dir"
  find "$cache_dir" -mindepth 1 -maxdepth 1 -mmin +1440 -delete 2>/dev/null || true
  jq -cs '
    map(select(.error == null and (.attr | startswith("nixos-")) and (.outputs.out // "") != ""))
    | map({key: (.attr | ltrimstr("nixos-")), value: {toplevel: .outputs.out, drvPath: .drvPath}})
    | from_entries
  ' "$jobs" >"$cache_dir/${sha}.json.tmp"
  mv "$cache_dir/${sha}.json.tmp" "$cache_dir/${sha}.json"
}

emit_eval_outputs() {
  local jobs="$RUN_DIR/jobs.jsonl" items_json item_count summary_line
  items_json=$(jq -cs '
    def order:
      if test("^(gateway-failover|dr-recovery|arr-reconcile-vm)$") then 4
      elif startswith("nixos-") then 3
      elif startswith("shell-") then 2
      elif startswith("package-") then 1
      else 0 end;
    [.[] | select(.error != null or (.isCached | not)) | .attr] | sort_by([order, .])
  ' "$jobs")
  item_count=$(jq 'length' <<<"$items_json")
  summary_line=$(jq -rs '
    "\(length) jobs: \(map(select(.error == null and .isCached)) | length) cached, \(map(select(.error == null and (.isCached | not))) | length) to build, \(map(select(.error != null)) | length) eval errors"
  ' "$jobs")

  printf '%s\n' "$summary_line"
  jq -r 'select(.error != null) | "::warning::eval error in \(.attr) (will fail in its build job)"' "$jobs"

  if [ "${GITHUB_OUTPUT:-}" != "" ]; then
    local has_items="false"
    if [ "$item_count" -gt 0 ]; then has_items="true"; fi
    printf 'items=%s\nhas_items=%s\nrun_dir=%s\n' "$items_json" "$has_items" "$RUN_DIR" >>"$GITHUB_OUTPUT"
  fi

  can_write_summary || return 0
  local sha="${GITHUB_SHA:-unknown}"
  {
    printf '| Field | Value |\n| :--- | :--- |\n'
    printf '| **Runner** | \140%s\140 |\n' "$(uname -n)"
    printf '| **Eval Mode** | \140%s\140 |\n' "$EVAL_MODE"
    printf '| **Remote Builder** | \140yitaishi (%s jobs, speed %s vs %s)\140 |\n' "$1" "$2" "$3"
    printf '| **Commit** | \140%s\140 (\140%s\140) |\n' "${sha:0:7}" "${REF_NAME:-unknown}"
    printf '| **Plan** | %s |\n\n' "$summary_line"
  } >>"$GITHUB_STEP_SUMMARY"
}

cmd_eval() {
  mkdir -p "$STATE_BASE/ci-runs"
  if command -v flock >/dev/null 2>&1; then
    exec 9>"$STATE_BASE/ci-eval.lock"
    flock 9
  fi

  # Retain run dirs & eval roots for 24h so Forgejo "Re-run failed jobs" works.
  find "$STATE_BASE/ci-runs" -mindepth 1 -maxdepth 1 -mmin +1440 -exec rm -rf {} + 2>/dev/null || true
  rm -rf "$RUN_DIR"
  mkdir -p "$RUN_DIR/ci" "$RUN_DIR/results" "$EVAL_GCROOT_DIR"
  cp "$0" "$RUN_DIR/ci/build.sh"
  chmod +x "$RUN_DIR/ci/build.sh"

  echo "::group::Preflight: topology & remote probe"
  local meta_json local_speed remote_speed remote_jobs remote_port remote_host
  meta_json=$(nix eval --json --file modules/addresses.nix --apply 'a: {
    localSpeed = a.hosts.yifuwuqi.nixBuild.speedFactor;
    remoteSpeed = a.hosts.yitaishi.nixBuild.speedFactor;
    remoteJobs = a.hosts.yitaishi.nixBuild.maxJobs;
    remotePort = a.hosts.yitaishi.ssh.listenPort;
    remoteHost = a.hosts.yitaishi.network.tailscale.ipv4.host;
  }')
  printf '%s\n' "$meta_json" >"$RUN_DIR/meta.json"
  IFS=$'\t' read -r local_speed remote_speed remote_jobs remote_port remote_host < <(
    jq -r '[.localSpeed, .remoteSpeed, .remoteJobs, .remotePort, .remoteHost] | map(tostring) | @tsv' <<<"$meta_json"
  )

  local ssh_key="${SSH_KEY:-/var/lib/nix-builder/.ssh/id_ed25519}" eff_remote=0
  [ -r "$ssh_key" ] || ssh_key=""
  EVAL_MODE="local only (yitaishi offline)"
  if [ "$ssh_key" != "" ] && probe_remote "$remote_host" "$remote_port"; then
    eff_remote="$remote_speed"
    EVAL_MODE="shared yitaishi:yifuwuqi (${remote_speed}:${local_speed})"
    printf '%s✔ yitaishi online%s (%s:%s) — eval ratio %s:%s\n' \
      "$GREEN" "$RESET" "$remote_host" "$remote_port" "$remote_speed" "$local_speed"
  else
    printf '%s• yitaishi offline or key absent%s — evaluating 100%% locally on %s\n' "$DIM" "$RESET" "$(uname -n)"
  fi

  local attrs_json split_json remote_attrs_json
  attrs_json=$(nix eval --json ".#hydraJobs" --apply builtins.attrNames)
  split_json=$(partition_attrs "$attrs_json" "$eff_remote" "$local_speed")
  remote_attrs_json=$(jq -c '.remote' <<<"$split_json")
  local -a local_attrs=() all_attrs=()
  mapfile -t local_attrs < <(jq -r '.local[]' <<<"$split_json")
  mapfile -t all_attrs < <(jq -r '.[]' <<<"$attrs_json")
  echo "::endgroup::"

  : >"$RUN_DIR/jobs.jsonl"
  if [ "$eff_remote" -gt 0 ]; then
    run_shared_eval "$remote_host" "$remote_port" "$ssh_key" "$remote_attrs_json" "${local_attrs[@]}"
  else
    eval_all_local "${all_attrs[@]}"
  fi
  push_missing_eval_drvs
  write_eval_cache "$RUN_DIR/jobs.jsonl"
  emit_eval_outputs "$remote_jobs" "$remote_speed" "$local_speed"
}

cmd_build() {
  local item="${1:-}" jobs="$RUN_DIR/jobs.jsonl"
  [ "$item" != "" ] || usage
  [ -f "$jobs" ] || {
    echo "::error::missing eval state at $jobs" >&2
    exit 1
  }

  local entry eval_err eval_host drv
  entry=$(jq -cs --arg attr "$item" 'first(.[] | select(.attr == $attr)) // empty' "$jobs")
  [ "$entry" != "" ] || {
    echo "::error::item '$item' not found in $jobs" >&2
    exit 1
  }
  eval_err=$(jq -r '.error // empty' <<<"$entry")
  IFS=$'\t' read -r eval_host drv < <(jq -r '[(.evalHost // "unknown"), (.drvPath // "")] | @tsv' <<<"$entry")
  printf 'Item: %s (evaluated on %s)\n' "$item" "$eval_host"

  if [ "$eval_err" != "" ]; then
    fail_item "$item" eval-error 1 "$(printf '::error::evaluation of %s failed\n%s' "$item" "$eval_err")"
  fi

  local remote_host remote_port
  IFS=$'\t' read -r remote_host remote_port < <(jq -r '[.remoteHost, (.remotePort | tostring)] | @tsv' "$RUN_DIR/meta.json")
  local -a builder_args=()
  if probe_remote "$remote_host" "$remote_port"; then
    printf '%s✔ yitaishi online%s — using /etc/nix/machines remote builder\n' "$GREEN" "$RESET"
  else
    printf '%s• yitaishi offline%s — building locally on %s\n' "$DIM" "$RESET" "$(uname -n)"
    builder_args=(--option builders "")
  fi

  local build_rc=0 log_out=""
  nix build "${builder_args[@]}" --log-format raw-with-logs --option log-lines 200 \
    --keep-going --no-link "${drv}^*" || build_rc=$?
  if [ "$build_rc" -ne 0 ]; then
    if log_out=$(nix log "$drv" 2>/dev/null); then
      echo "::group::Failure log ($drv)"
      printf '%s\n' "$log_out"
      echo "::endgroup::"
    fi
    fail_item "$item" failed "$build_rc" "$(printf '%s✘ Build failed%s for %s' "$RED" "$RESET" "$item")"
  fi

  local -a paths=()
  mapfile -t paths < <(jq -r '.outputs // {} | .[] | strings' <<<"$entry")
  if [ "${#paths[@]}" -eq 0 ] || ! nix-store --check-validity "${paths[@]}" 2>/dev/null; then
    fail_item "$item" failed 1 "::error::built outputs for $item are missing or invalid"
  fi

  mkdir -p "$RUN_DIR/roots"
  nix-store --add-root "$RUN_DIR/roots/$item" --indirect --realise "${paths[@]}" >/dev/null
  if [ -e "$drv" ] && ! in_attic "$drv"; then
    push_to_attic each "$item drv" "$drv" || fail_item "$item" push-failed 1 ""
  fi
  push_to_attic batch "$item" "${paths[@]}" || fail_item "$item" push-failed 1 ""

  printf 'built\n' >"$RUN_DIR/results/$item"
  printf '%s✔ Built & cached%s %s\n' "$GREEN" "$RESET" "$item"
}

# Pin every built/cached output on develop & bot/auto-maintenance so
# attic-closure-keeper retains hosts, shells, packages, checks, and VM tests
# across Attic's 3-day GC window.
pin_branch_gcroots() {
  local jobs="$1" root_dir="$STATE_BASE/gcroots/${REF_NAME//\//-}" job out_name out_path link_name p
  declare -A active_links=()
  mkdir -p "$root_dir"
  echo "::group::GC roots for $REF_NAME"
  while IFS=$'\t' read -r job out_name out_path; do
    link_name="${job#nixos-}"
    if [ "$out_name" != "out" ]; then link_name+="-${out_name}"; fi
    active_links[$link_name]=1
    if [[ "${verdict[$job]:-}" =~ ^(built|cached)$ ]] && [ "$out_path" != "" ] &&
      nix build --log-format raw-with-logs --out-link "$root_dir/$link_name" "$out_path"; then
      printf '%s✔ Rooted%s %s\n' "$GREEN" "$RESET" "$link_name"
    else
      echo "::warning::could not root $job:$out_name (${verdict[$job]:-unknown}) for $REF_NAME"
    fi
  done < <(jq -r 'select(.error == null) | .attr as $a | (.outputs // {} | to_entries[] | select(.value | type == "string") | [$a, .key, .value]) | @tsv' "$jobs")

  # Prune stale root links for removed hydraJobs entries only when eval had zero errors.
  if ! jq -se 'any(.[]; .error != null)' "$jobs" >/dev/null; then
    shopt -s nullglob
    for p in "$root_dir"/*; do
      link_name=$(basename "$p")
      if [ "${active_links[$link_name]:-}" = "" ]; then
        rm -f "$p"
      fi
    done
    shopt -u nullglob
  fi
  echo "::endgroup::"
}

cmd_finalize() {
  local jobs="$RUN_DIR/jobs.jsonl"
  [ -f "$jobs" ] || {
    echo "No eval state found at $jobs; nothing to finalize."
    exit 0
  }

  declare -A verdict=() eval_hosts=()
  local attr cached has_err ehost state
  while IFS=$'\t' read -r attr cached has_err ehost; do
    eval_hosts[$attr]="$ehost"
    if [ "$has_err" = "true" ]; then
      state="eval-error"
    elif [ "$cached" = "true" ]; then
      state="cached"
    elif [ -f "$RUN_DIR/results/$attr" ]; then
      state=$(<"$RUN_DIR/results/$attr")
    else
      state="cancelled"
    fi
    verdict[$attr]="$state"
  done < <(jq -r '[.attr, ((.isCached // false) | tostring), ((.error != null) | tostring), (.evalHost // "yifuwuqi")] | @tsv' "$jobs")

  case "$REF_NAME" in
  develop | bot/auto-maintenance) pin_branch_gcroots "$jobs" ;;
  esac

  local table
  table=$(
    printf '| Job | Eval | Result |\n| :--- | :--- | :--- |\n'
    jq -r '.attr' "$jobs" | sort | while IFS= read -r a; do
      printf '| \140%s\140 | %s | %s |\n' "$a" "${eval_hosts[$a]:-?}" "${verdict[$a]:-unknown}"
    done
  )
  printf '%s\n' "$table"
  if can_write_summary; then
    printf '%s\n' "$table" >>"$GITHUB_STEP_SUMMARY"
  fi
}

case "${1:-}" in
eval) shift && cmd_eval "$@" ;;
build) shift && cmd_build "$@" ;;
finalize) shift && cmd_finalize "$@" ;;
*) usage ;;
esac
