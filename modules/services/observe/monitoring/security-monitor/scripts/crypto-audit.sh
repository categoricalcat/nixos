#!/usr/bin/env bash
# Runtime wire-level PQ audit (plan Stage 7): what sshd and the TLS listeners
# actually offer on the wire, complementing the pure-eval crypto-* contracts.
# A contract proves the config; this proves the daemon's effective output.
#
# The tailscale non-PQ-peer counter planned for this stage is NOT here:
# tailscale 1.106.4 exposes no per-peer PQ state anywhere (status JSON peer
# keys enumerated, binary strings, `debug netmap` — all silent). Deferred
# upstream; the plan's 6c tracker holds it.
#
# usage: crypto-audit.sh <textfile-dir> <sshd-bin> [edge-target] [mtls-target mtls-ca mtls-cert mtls-key]
set -euo pipefail

TEXTFILE_DIR="${1:-/var/lib/prometheus-node-exporter/textfile}"
SSHD_BIN="${2:-/run/current-system/sw/bin/sshd}"
EDGE_TARGET="${3:-}"
MTLS_TARGET="${4:-}"
MTLS_CA="${5:-}"
MTLS_CERT="${6:-}"
MTLS_KEY="${7:-}"

mkdir -p "$TEXTFILE_DIR"
OUT="$TEXTFILE_DIR/security_crypto.prom.$$"
trap 'rm -f "$OUT" "$WORK"' EXIT
WORK="$(mktemp)"

emit() { printf '%s\n' "$*" >>"$OUT"; }

pq_kex_re='^(mlkem768|sntrup761)[a-z0-9@.-]+$'
sshd_kex_ok() {
  [ -x "$SSHD_BIN" ] && [ -r /etc/ssh/sshd_config ] || return 1
  "$SSHD_BIN" -T -C user=yi,host=localhost,addr=127.0.0.1 >"$WORK" 2>/dev/null || return 1
  local kex ciphers c ok=0
  kex=$(awk '$1=="kexalgorithms"{$1="";print}' "$WORK" | tr -d ' ')
  ciphers=$(awk '$1=="ciphers"{$1="";print}' "$WORK" | tr -d ' ')
  ok=1
  IFS=',' read -ra kparts <<<"$kex"
  for k in "${kparts[@]}"; do
    [[ $k =~ $pq_kex_re ]] || ok=0
  done
  IFS=',' read -ra cparts <<<"$ciphers"
  for c in "${cparts[@]}"; do
    [ "$c" = chacha20-poly1305@openssh.com ] || [ "$c" = aes256-gcm@openssh.com ] || ok=0
  done
  [ "$ok" = 1 ]
}

emit '# HELP security_crypto_sshd_pq 1 when sshd -T offers only PQ-hybrid KEX and 256-bit ciphers'
emit '# TYPE security_crypto_sshd_pq gauge'
if sshd_kex_ok; then
  emit 'security_crypto_sshd_pq 1'
else
  emit 'security_crypto_sshd_pq 0'
fi

tls_header_shown=0
tls_probe() { # target ca cert key -> 0/1 in $?
  local target=$1 ca=$2 cert=$3 key=$4
  local -a a=(-connect "$target" -tls1_3 -brief -groups SecP384r1MLKEM1024:X25519MLKEM768 -ciphersuites TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256)
  [ "$ca" != "" ] && a+=(-CAfile "$ca")
  [ "$cert" != "" ] && a+=(-cert "$cert" -key "$key")
  timeout 10 openssl s_client "${a[@]}" </dev/null >"$WORK" 2>&1 || return 1
  grep -q 'CONNECTION ESTABLISHED' "$WORK"
}

if [ "$EDGE_TARGET" != "" ]; then
  emit '# HELP security_crypto_tls_pq 1 when the target negotiates TLS 1.3 with PQ-only groups and 256-bit suites'
  emit '# TYPE security_crypto_tls_pq gauge'
  tls_header_shown=1
  if tls_probe "$EDGE_TARGET" "" "" ""; then
    emit 'security_crypto_tls_pq{target="edge"} 1'
  else
    emit 'security_crypto_tls_pq{target="edge"} 0'
  fi
fi

if [ "$MTLS_TARGET" != "" ]; then
  [ "$tls_header_shown" = 1 ] || {
    emit '# HELP security_crypto_tls_pq 1 when the target negotiates TLS 1.3 with PQ-only groups and 256-bit suites'
    emit '# TYPE security_crypto_tls_pq gauge'
  }
  if tls_probe "$MTLS_TARGET" "$MTLS_CA" "$MTLS_CERT" "$MTLS_KEY"; then
    emit 'security_crypto_tls_pq{target="mtls"} 1'
  else
    emit 'security_crypto_tls_pq{target="mtls"} 0'
  fi

  emit '# HELP security_crypto_mtls_leaf_expiry_days days until the mTLS server leaf expires (probed end to end)'
  emit '# TYPE security_crypto_mtls_leaf_expiry_days gauge'
  end=$(timeout 10 openssl s_client -connect "$MTLS_TARGET" -showcerts -CAfile "$MTLS_CA" \
    -cert "$MTLS_CERT" -key "$MTLS_KEY" </dev/null 2>/dev/null |
    openssl x509 -noout -enddate 2>/dev/null || true)
  if [ "$end" != "" ]; then
    endts=$(date -d "${end#notAfter=}" +%s)
    nowts=$(date +%s)
    emit "security_crypto_mtls_leaf_expiry_days $(((endts - nowts) / 86400))"
  else
    emit 'security_crypto_mtls_leaf_expiry_days -1'
  fi
fi

mv "$OUT" "$TEXTFILE_DIR/security_crypto.prom"
