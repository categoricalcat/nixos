#!/usr/bin/env bash
# Installs the live identities of <hostname> into the committed key store
# under secrets/keys/: one standard .pub file per identity (host ssh and
# sshPq, age and agePq recipients, yi and ai keys incl. PQ) and — with
# --ci-pub — the CI deploy key. secrets/keys.nix reads the store with
# builtins.readFile as the single source of truth, so registration is a
# file write: no key string is ever spliced into Nix or hand-copied.
# Idempotent: files whose content already matches are left untouched.
# Empty value = key not minted here; its file is left alone. New hosts
# still need their (string-free) machine block in secrets/keys.nix first.
# usage (repo root, root): register-keys <hostname> [--ci-pub <path>]
set -euo pipefail

[ "$(id -u)" = 0 ] || {
  echo "run as root" >&2
  exit 1
}
[ -f secrets/keys.nix ] || {
  echo "run from the repo root" >&2
  exit 1
}

if [ "$#" -lt 1 ]; then
  echo "usage: register-keys <hostname> [--ci-pub <path>]" >&2
  exit 1
fi
hostname="$1"
shift
ci_pub=""
while [ "$#" -gt 0 ]; do
  case "$1" in
  --ci-pub)
    ci_pub="$2"
    shift 2
    ;;
  *)
    echo "unknown arg: $1" >&2
    exit 1
    ;;
  esac
done

host_key=/persist/keys/ssh/ssh_host_ed25519_key
host_pq_key=/persist/keys/ssh/ssh_host_mldsa44_ed25519_key
ai_key=/home/yi/.ssh/id_ai_ed25519
ai_pq_key=/var/lib/ai-ssh/id_ai_mldsa44_ed25519
mesh_key=/home/yi/.ssh/id_ed25519

# Empty means "key not minted here; leave the field alone".
read_pub() {
  cat "$1" 2>/dev/null || true
}
host_ssh=$(read_pub "$host_key.pub")
host_ssh_pq=$(read_pub "$host_pq_key.pub")
host_age=""
if [ "$host_ssh" != "" ]; then
  host_age=$(ssh-pub-to-age "$host_ssh")
fi
host_age_pq=""
if [ -s /persist/keys/sops/age-pq.key ]; then
  host_age_pq=$(ensure-age-pq-key)
fi
yi_ssh=$(read_pub "$mesh_key.pub")
ai_ssh=$(read_pub "$ai_key.pub")
ai_ssh_pq=$(read_pub "$ai_pq_key.pub")
ci=""
if [ "$ci_pub" != "" ]; then
  ci=$(cat "$ci_pub")
fi

# ---- install: from here the script only writes secrets/keys/ ----
# The scratch tests source this tail standalone with the variables above
# set to synthetic values; keep it pure (cwd-relative paths only).
shopt -s extglob
grep -q "^  ${hostname} = {$" secrets/keys.nix || {
  echo "no machine block for $hostname in secrets/keys.nix — add one first" >&2
  exit 1
}

install_pub() { # <rel-path> <value>: standard .pub = value + trailing newline
  local file value
  file="secrets/keys/$1"
  # Keep the store canonical: a hand-edited .pub comment can leave
  # trailing whitespace that would churn the committed file.
  value=${2%%+([[:space:]])}
  mkdir -p "$(dirname "$file")"
  if [ -f "$file" ] && [ "$(cat "$file")" = "$value" ]; then
    return 0
  fi
  printf '%s\n' "$value" >"$file"
  echo "-> installed $file"
}

# store file name : live value (pub files never contain ':')
pairs=(
  "host-ssh.pub:$host_ssh"
  "host-ssh-pq.pub:$host_ssh_pq"
  "host-age.pub:$host_age"
  "host-age-pq.pub:$host_age_pq"
  "yi-ssh.pub:$yi_ssh"
  "ai-ssh.pub:$ai_ssh"
  "ai-ssh-pq.pub:$ai_ssh_pq"
)
for pair in "${pairs[@]}"; do
  value=${pair#*:}
  if [ "$value" != "" ]; then
    install_pub "$hostname/${pair%%:*}" "$value"
  fi
done
if [ "$ci" != "" ]; then
  install_pub "ci-deploy.pub" "$ci"
fi

echo "-> registered $hostname in secrets/keys/"
