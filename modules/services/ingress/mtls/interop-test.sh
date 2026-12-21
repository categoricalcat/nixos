#!/usr/bin/env bash
# PQ mTLS interop matrix (plan Stage 5b evidence, frozen here so the 5c
# blocked-state is tracked continuously):
#   leg 1  openssl↔openssl ML-DSA-87 mTLS                       → PASS
#   leg 2  SLH-DSA-SHA2-256f                                     → FAIL "unknown certificate type"
#   leg 3  nginx (OpenSSL 4.1) server + curl client, mTLS + $ssl_client_s_dn + IP SAN → PASS
#   leg 4  vector client POST                                    → PASS
#   leg 5  prometheus (Go) client                                → FAIL, asserted two-stage:
#          a) seed+expanded key parse error, b) seed-only key + "handshake failure"
#          (go.dev/issue/82536: Go 1.27 omits ML-DSA from signature_algorithms_cert)
# If leg 5b ever reports the target UP, Go fixed #82536 — the check fails ON
# PURPOSE to re-trigger plan Stage 5c.
#
# usage: interop-test.sh <nginx-bin> <vector-bin> <prometheus-bin>
set -euo pipefail

nginx_bin=$1
vector_bin=$2
prom_bin=$3

work=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$work"' EXIT
cd "$work"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
wait_tcp() { # port pid
  local i hex
  printf -v hex '%04X' "$1"
  for ((i = 0; i < 100; i++)); do
    grep -q ":$hex 0*0:0000 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null && return 0
    kill -0 "$2" 2>/dev/null || return 0
    sleep 0.1
  done
  fail "port $1 never entered LISTEN"
}
wait_http() { # url tries
  local i
  for ((i = 0; i < $2; i++)); do
    curl -fsS -o /dev/null "$1" 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

mkdir mldsa slhdsa

# --- mint ML-DSA-87 PKI (DNS + IP SANs) --------------------------------------
openssl genpkey -algorithm ML-DSA-87 -out mldsa/ca.key 2>/dev/null
openssl req -x509 -new -key mldsa/ca.key -days 5 -subj /CN=pq-ca \
  -addext basicConstraints=critical,CA:TRUE,pathlen:0 -out mldsa/ca.crt
openssl genpkey -algorithm ML-DSA-87 -out mldsa/server.key 2>/dev/null
openssl req -new -key mldsa/server.key -subj /CN=server -out mldsa/server.csr
openssl x509 -req -in mldsa/server.csr -CA mldsa/ca.crt -CAkey mldsa/ca.key -CAcreateserial \
  -days 5 -extfile <(printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n') \
  -out mldsa/server.crt >/dev/null
openssl genpkey -algorithm ML-DSA-87 -out mldsa/client.key 2>/dev/null
# Go consumers require seed-only ML-DSA keys.
openssl pkey -in mldsa/client.key -provparam ml-dsa.output_formats=seed-only -out mldsa/client-seed.key
openssl req -new -key mldsa/client.key -subj /CN=pq-client -out mldsa/client.csr
openssl x509 -req -in mldsa/client.csr -CA mldsa/ca.crt -CAkey mldsa/ca.key -CAcreateserial \
  -days 5 -extfile <(printf 'subjectAltName=DNS:client.localhost\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n') \
  -out mldsa/client.crt >/dev/null

# --- leg 1: openssl↔openssl ML-DSA-87 ----------------------------------------
openssl s_server -accept 127.0.0.1:19443 -cert mldsa/server.crt -key mldsa/server.key \
  -CAfile mldsa/ca.crt -Verify 1 -tls1_3 -quiet >/dev/null 2>&1 &
S1PID=$!
wait_tcp 19443 "$S1PID"
leg1=$(timeout 10 openssl s_client -connect 127.0.0.1:19443 -tls1_3 \
  -CAfile mldsa/ca.crt -cert mldsa/client.crt -key mldsa/client.key </dev/null 2>&1 || true)
if ! printf '%s\n' "$leg1" | grep -q 'Verification: OK'; then
  printf '%s\n' "$leg1" >&2
  fail 'leg 1: ML-DSA-87 openssl loopback mTLS broken'
fi
kill "$S1PID" 2>/dev/null || true
wait "$S1PID" 2>/dev/null || true

# --- leg 2: SLH-DSA rejected by the OpenSSL TLS layer -------------------------
openssl genpkey -algorithm SLH-DSA-SHA2-256f -out slhdsa/ca.key 2>/dev/null
openssl req -x509 -new -key slhdsa/ca.key -days 5 -subj /CN=slh-ca \
  -addext basicConstraints=critical,CA:TRUE,pathlen:0 -out slhdsa/ca.crt
openssl genpkey -algorithm SLH-DSA-SHA2-256f -out slhdsa/server.key 2>/dev/null
openssl req -new -key slhdsa/server.key -subj /CN=server -out slhdsa/server.csr
openssl x509 -req -in slhdsa/server.csr -CA slhdsa/ca.crt -CAkey slhdsa/ca.key -CAcreateserial \
  -days 5 -extfile <(printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n') \
  -out slhdsa/server.crt >/dev/null
openssl s_server -accept 127.0.0.1:19444 -cert slhdsa/server.crt -key slhdsa/server.key \
  -CAfile slhdsa/ca.crt -Verify 1 -tls1_3 -quiet >slh-server.log 2>&1 &
S2PID=$!
wait_tcp 19444 "$S2PID"
leg2=$(timeout 10 openssl s_client -connect 127.0.0.1:19444 -tls1_3 \
  -CAfile slhdsa/ca.crt -cert slhdsa/server.crt -key slhdsa/server.key </dev/null 2>&1 || true)
kill "$S2PID" 2>/dev/null || true
wait "$S2PID" 2>/dev/null || true
leg2all=$(printf '%s\n%s\n' "$(cat slh-server.log)" "$leg2")
printf '%s\n' "$leg2all" | grep -q 'unknown certificate type' ||
  fail 'leg 2: SLH-DSA no longer rejected by OpenSSL TLS — revisit plan 5c'
printf '%s\n' "$leg2all" | grep -q 'New, TLSv1.3' &&
  fail 'leg 2: SLH-DSA handshake unexpectedly succeeded — revisit plan 5c'

# --- nginx server for legs 3-5 ------------------------------------------------
mkdir -p ngx/logs ngx/temp
cat >ngx/nginx.conf <<EOF
daemon off;
error_log logs/error.log warn;
pid logs/nginx.pid;
events {}
http {
  log_format pq '\$status \$ssl_client_s_dn \$ssl_client_verify \$request';
  access_log logs/access.log pq;
  client_body_temp_path temp/client;
  proxy_temp_path temp/proxy;
  fastcgi_temp_path temp/fastcgi;
  uwsgi_temp_path temp/uwsgi;
  scgi_temp_path temp/scgi;
  server {
    listen 127.0.0.1:19445 ssl;
    ssl_certificate $PWD/mldsa/server.crt;
    ssl_certificate_key $PWD/mldsa/server.key;
    ssl_client_certificate $PWD/mldsa/ca.crt;
    ssl_verify_client on;
    location / { default_type text/plain; return 200 "dn=\$ssl_client_s_dn\n"; }
  }
}
EOF
"$nginx_bin" -p "$PWD/ngx" -c nginx.conf >ngx/stdout.log 2>&1 &
NPID=$!
wait_tcp 19445 "$NPID"

# --- leg 3: curl client, mTLS + IP SAN + $ssl_client_s_dn ----------------------
body=$(curl -sS --cacert mldsa/ca.crt --cert mldsa/client.crt --key mldsa/client.key \
  https://127.0.0.1:19445/) || fail 'leg 3: curl mTLS handshake failed'
[ "$body" = 'dn=CN=pq-client' ] || fail "leg 3: wrong body: $body"
grep -q '200 CN=pq-client SUCCESS' ngx/logs/access.log || fail 'leg 3: ssl_client_s_dn missing in access log'

# --- leg 4: vector http sink POST ----------------------------------------------
cat >vector.toml <<EOF
data_dir = "$PWD/vdata"
[sources.stdin_in]
type = "stdin"
[sinks.http]
type = "http"
inputs = ["stdin_in"]
uri = "https://127.0.0.1:19445/"
[sinks.http.encoding]
codec = "json"
[sinks.http.tls]
verify_certificate = true
ca_file = "$PWD/mldsa/ca.crt"
crt_file = "$PWD/mldsa/client.crt"
key_file = "$PWD/mldsa/client-seed.key"
EOF
(
  sleep 1
  printf 'pq-vector-test-line\n'
  sleep 3
) | timeout 12 "$vector_bin" --config vector.toml >vec.log 2>&1
grep -q '200 CN=pq-client SUCCESS POST' ngx/logs/access.log || fail 'leg 4: vector mTLS POST not accepted by nginx'

# --- leg 5a: prometheus rejects seed+expanded ML-DSA keys -----------------------
cat >prom.yml <<EOF
global:
  scrape_interval: 1s
scrape_configs:
  - job_name: pq
    static_configs:
      - targets: ['127.0.0.1:19445']
    scheme: https
    tls_config:
      ca_file: $PWD/mldsa/ca.crt
      cert_file: $PWD/mldsa/client.crt
      key_file: $PWD/mldsa/client.key
EOF
mkdir -p tsdb
"$prom_bin" --config.file=prom.yml --storage.tsdb.path=tsdb \
  --web.listen-address=127.0.0.1:19099 >prom.log 2>&1 &
P5PID=$!
wait_http http://127.0.0.1:19099/-/ready 10 || fail 'leg 5a: prometheus never became ready'
ok5a=false
for i in {1..10}; do
  grep -q 'seed and expanded key' prom.log && ok5a=true && break
  sleep 1
done
[ "$ok5a" = true ] || fail 'leg 5a: Go no longer rejects seed+expanded ML-DSA keys — revisit plan 5c'
kill "$P5PID" 2>/dev/null || true
wait "$P5PID" 2>/dev/null || true

# --- leg 5b: seed-only key → handshake failure (go.dev/issue/82536) --------------
sed -i "s|key_file: .*|key_file: $PWD/mldsa/client-seed.key|" prom.yml
rm -rf tsdb
mkdir -p tsdb
: >ngx/logs/access.log
"$prom_bin" --config.file=prom.yml --storage.tsdb.path=tsdb \
  --web.listen-address=127.0.0.1:19099 >prom2.log 2>&1 &
P5PID=$!
wait_http http://127.0.0.1:19099/-/ready 10 || fail 'leg 5b: prometheus never became ready'
for ((i = 0; i < 30; i++)); do
  targets=$(curl -fsS http://127.0.0.1:19099/api/v1/targets)
  health=$(printf '%s' "$targets" | jq -r '.data.activeTargets[0].health // "unknown"')
  if [ "$health" != unknown ]; then
    break
  fi
  sleep 0.5
done
kill "$P5PID" 2>/dev/null || true
wait "$P5PID" 2>/dev/null || true
err=$(printf '%s' "$targets" | jq -r '.data.activeTargets[0].lastError')
if [ "$health" = up ]; then
  fail 'leg 5b: prometheus scraped ML-DSA-87 mTLS successfully — Go fixed issue 82536, re-run plan Stage 5b/5c'
fi
printf '%s' "$err" | grep -q 'handshake failure' ||
  fail "leg 5b: unexpected prometheus failure (not the 82536 signature): $err"
grep -q 'pq-client' ngx/logs/access.log &&
  fail 'leg 5b: nginx saw a client cert from prometheus — Go fixed issue 82536'

kill "$NPID" 2>/dev/null || true
wait "$NPID" 2>/dev/null || true

printf 'pq-mtls-interop: ML-DSA-87 loopback matrix holds (nginx+vector green; Go 82536 still red; SLH-DSA still rejected)\n'
