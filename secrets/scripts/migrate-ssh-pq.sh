#!/usr/bin/env bash
# Temporary fleet driver for the PQ SSH host-key cutover (plan stages 4b/4c).
# Deleted in the changeset that completes Stage 4c.
#   mint: mint PQ host + AI keys on every keyed host, collect public keys.
#   cut:  pre-flight, staged deploy yirukou -> yitaishi -> yixiaoqing ->
#         yifuwuqi (origin last), then collect PQ handshake evidence.
# usage (as root, from the repo root): migrate-ssh-pq.sh mint|cut
set -euo pipefail

[ "$(id -u)" = 0 ] || {
  echo "run as root (su -)" >&2
  exit 1
}
[ -f secrets/keys.nix ] || {
  echo "run from the repo root" >&2
  exit 1
}
[ "$(hostname)" = yifuwuqi ] || {
  echo "run on yifuwuqi (deploy origin), not $(hostname)" >&2
  exit 1
}

port=24212
host_pq_key=/persist/keys/ssh/ssh_host_mldsa44_ed25519_key
ai_pq_key=/var/lib/ai-ssh/id_ai_mldsa44_ed25519
remote_dir=/tmp/pq-migrate
pub_dir=/tmp/pq-mint
fleet=(yifuwuqi yirukou yitaishi yixiaoqing)
targets=(yirukou yitaishi yixiaoqing)

# run <host> <cmd...> — locally for yifuwuqi, over root host-key ssh otherwise.
run() {
  local host=$1
  shift
  if [ "$host" = yifuwuqi ]; then
    "$@"
  else
    ssh -p "$port" "root@$host" "$@"
  fi
}

mint_host() {
  local host=$1 dir=secrets/scripts
  if [ "$host" != yifuwuqi ]; then
    dir=$remote_dir
    ssh -p "$port" "root@$host" "mkdir -p $remote_dir"
    scp -q -P "$port" secrets/scripts/ensure-host-key.sh secrets/scripts/ensure-user-key.sh "root@$host:$remote_dir/"
  fi
  run "$host" install -d -o yi -g yi -m 0700 /var/lib/ai-ssh
  run "$host" bash "$dir/ensure-host-key.sh" "$host_pq_key" "$host" mldsa44-ed25519
  run "$host" bash "$dir/ensure-user-key.sh" yi yi "$ai_pq_key" "ai@$host" mldsa44-ed25519
}

collect_host() {
  local host=$1
  run "$host" cat "$host_pq_key.pub" >"$pub_dir/$host-host.pub"
  run "$host" cat "$ai_pq_key.pub" >"$pub_dir/$host-ai.pub"
}

mint() {
  mkdir -p "$pub_dir"
  for host in "${fleet[@]}"; do
    echo "=== mint $host ==="
    mint_host "$host"
    collect_host "$host"
  done
  echo
  echo "Public keys saved under $pub_dir; wire them into secrets/keys.nix."
  for host in "${fleet[@]}"; do
    printf '  %s host.sshPq = "%s"\n' "$host" "$(cat "$pub_dir/$host-host.pub")"
    printf '  %s ai.sshPq   = "%s"\n' "$host" "$(cat "$pub_dir/$host-ai.pub")"
  done
}

pre_flight() {
  local host pub live_pub
  [ "$(git status --porcelain)" = "" ] || {
    echo "dirty git tree; commit first" >&2
    exit 1
  }
  for host in "${fleet[@]}"; do
    run "$host" test -s "$host_pq_key"
    run "$host" test -s "$ai_pq_key"
    pub=$(nix eval --raw --impure --expr "(import ./secrets/keys.nix).hosts.$host.sshPqPublicKey" 2>/dev/null) || {
      echo "$host: sshPqPublicKey not registered in secrets/keys.nix" >&2
      exit 1
    }
    live_pub=$(run "$host" cat "$host_pq_key.pub" | tr -d '\r')
    [ "$pub" = "$live_pub" ] || {
      echo "$host: registered sshPq != live host key" >&2
      exit 1
    }
  done
  echo "-> pre-flight ok"
}

probe() {
  local host=$1
  echo "--- probe $host ---"
  run "$host" readlink /run/current-system
  run "$host" systemctl is-active sshd
}

evidence() {
  local host addr out missing=0
  for host in "${fleet[@]}"; do
    echo "--- handshake $host ---"
    out=$(ssh -vv -p "$port" "root@$host" true 2>&1 || true)
    echo "$out" | grep -E 'kex: algorithm: mlkem768x25519-sha256|kex: host key algorithm: ssh-mldsa44-ed25519' || missing=1
  done
  [ "$missing" = 0 ] || {
    echo "PQ handshake evidence missing on at least one host" >&2
    exit 1
  }
  for host in "${targets[@]}"; do
    addr=$(ssh -G "$host" | sed -n 's/^hostname //p')
    echo "--- ssh-audit $host ($addr) ---"
    nix shell nixpkgs#ssh-audit -c ssh-audit -n -p "$port" "$addr" | grep -E 'mldsa44|mlkem'
  done
  echo "-> PQ KEX + host key negotiated on every host"
}

cut() {
  pre_flight
  for host in "${targets[@]}"; do
    echo "=== deploy $host ==="
    nix develop -c deploy .#"$host"
    probe "$host"
  done
  echo "=== switch yifuwuqi (origin last) ==="
  nix develop -c nh os switch -R /home/yi/the.files/nixos
  probe yifuwuqi
  evidence
}

case "${1:-}" in
mint) mint ;;
cut) cut ;;
*)
  echo "usage: migrate-ssh-pq.sh mint|cut" >&2
  exit 1
  ;;
esac
