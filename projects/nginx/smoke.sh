#!/bin/bash

#
# Copyright (c) 2026 Smart Information Flow Technologies, LLC
# SPDX-License-Identifier: MIT
#
# This material is based upon work supported by DARPA and NIWC PAC under Contract
# No. N66001-25-C-4001.
#
# Disclaimer: Any opinions, findings and conclusions or recommendations expressed in
# this material are those of the author(s) and do not necessarily reflect the views of
# DARPA and NIWC PAC.
#
# DISTRIBUTION STATEMENT A. Approved for public release. Distribution is unlimited.
#

# nginx — purecap smoke exercise for the newly-enabled comprehensive module set.
#
# Starts nginx with a config that EXERCISES the incremental CHERI risk added by the
# full-port re-open — the stream subsystem (stream proxy + a stream upstream `zone`
# [MAP_SHARED: AP40/46/71/72] + stream limit_conn [shm rbtree: AP40/58]) — plus an
# HTTP/2 (h2c) listener driven with a long response header so HPACK Huffman encoding
# runs [AP59], a TLS server with a MAP_SHARED ssl_ocsp_cache so the OCSP response
# cache init runs in the worker [AP40/AP58], and a mail (smtp) proxy; then drives a
# little live traffic through each and shuts down cleanly.
#
# The HPACK and OCSP-cache paths were added after a prior dispatch found that the
# strace CHERI-fault gate (which only covers THIS script) had never exercised them —
# which is how an HPACK Huffman corruption and an OCSP-cache CHERIPERM slipped the
# gate. Keeping them here makes the shipped gate non-hollow for those exact paths.
#
# This is the single exercise driver used BOTH by:
#   * the plan.json `smoke_command`, which verify-test.sh/smoke-check.sh run under
#     strace every test cycle (`bash projects/nginx/smoke.sh _work/nginx/objs/nginx`), and
#   * test.sh gate (b), which strace-wraps it inside the shipped Docker image.
# The caller owns the strace + CHERI-fault counting; this script only has to make the
# new worker code paths run and then exit on its own. It exits 0 iff nginx started and
# stopped cleanly (a startup failure — e.g. a module not built — exits non-zero so a
# silently-dropped module is NOT a vacuous pass).
#
# Usage: smoke.sh [binary]   (binary defaults to objs/nginx; may be relative to CWD)
set -u

BIN="${1:-objs/nginx}"
if ! BIN="$(readlink -f "$BIN" 2>/dev/null)" || [ ! -x "$BIN" ]; then
    echo "SMOKE ERROR: nginx binary not found/executable: ${1:-objs/nginx}" >&2
    exit 1
fi

PREFIX="$(mktemp -d "${TMPDIR:-/tmp}/nginx-smoke.XXXXXX")"
cleanup() {
    "$BIN" -p "$PREFIX" -c "$PREFIX/nginx.conf" -s stop >/dev/null 2>&1 || true
    sleep 1
    # Belt-and-braces: reap any surviving workers so strace can finish.
    if [ -f "$PREFIX/nginx.pid" ]; then
        kill "$(cat "$PREFIX/nginx.pid" 2>/dev/null)" >/dev/null 2>&1 || true
    fi
    rm -rf "$PREFIX" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Pick a private port block (low collision risk inside a fresh test container).
BASE=$(( 20000 + (RANDOM % 20000) ))
HPORT=$BASE                 # http backend (also HTTP/2 h2c + HPACK Huffman path)
SPORT=$((BASE + 1))         # stream proxy -> upstream zone -> http backend
SPORT2=$((BASE + 2))        # stream proxy with limit_conn (shm rbtree)
MPORT=$((BASE + 3))         # mail/smtp proxy
HSPORT=$((BASE + 4))        # https (TLS) server: OCSP response cache (MAP_SHARED)

# A long, lowercase, Huffman-friendly response-header value. HTTP/2 encodes
# response headers via HPACK and Huffman-compresses values when that is shorter,
# so returning this over h2 runs src/http/v2/ngx_http_v2_huff_encode.c — the
# AP59 byte-pack path a prior dispatch found corrupting under purecap. Keeping
# this exercised makes the strace smoke gate catch an HPACK regression.
HPACK_VAL="smoke-huffman-encoded-response-header-value-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

# Self-signed cert for the TLS server below. Generated only if openssl is present
# (it is, via the Dockerfile apt layer); absence degrades gracefully to "no TLS
# smoke" rather than a hard failure, so a minimal host still runs the rest.
SSL_SERVER=""
SSL_READY=0
if command -v openssl >/dev/null 2>&1 \
   && openssl req -x509 -newkey rsa:2048 -nodes -batch -subj "/CN=smoke" \
        -keyout "$PREFIX/smoke.key" -out "$PREFIX/smoke.crt" -days 1 \
        >/dev/null 2>&1
then
    SSL_READY=1
    # An https server that defines a MAP_SHARED ssl_ocsp_cache and turns ssl_ocsp
    # on: the zone's init callback ngx_ssl_ocsp_cache_init runs in the worker at
    # startup — exactly the CHERIPERM(0xd) site that faulted before the AP40/AP58
    # offset conversion of the OCSP response cache. ssl_stapling on additionally
    # exercises the (process-local) staple_rbtree path. Self-signed cert doubles
    # as the client CA so the config validates without external files.
    SSL_SERVER=$(cat <<EOF2
    server {
        listen 127.0.0.1:$HSPORT ssl;
        ssl_certificate     $PREFIX/smoke.crt;
        ssl_certificate_key $PREFIX/smoke.key;
        ssl_stapling on;
        ssl_verify_client optional;
        ssl_client_certificate $PREFIX/smoke.crt;
        ssl_ocsp on;
        ssl_ocsp_cache shared:smoke_ocsp:1m;
        location / { return 200 "ok\n"; }
    }
EOF2
)
fi

cat > "$PREFIX/nginx.conf" <<EOF
daemon on;
master_process on;
worker_processes 1;
pid $PREFIX/nginx.pid;
error_log $PREFIX/error.log info;
events { worker_connections 64; }

http {
    access_log off;
    client_body_temp_path $PREFIX/client_body;
    proxy_temp_path       $PREFIX/proxy_temp;
    fastcgi_temp_path     $PREFIX/fastcgi_temp;
    uwsgi_temp_path       $PREFIX/uwsgi_temp;
    scgi_temp_path        $PREFIX/scgi_temp;

    server {
        listen 127.0.0.1:$HPORT;
        http2 on;                           # HTTP/2 (h2c) — newly-enabled http_v2 module
        location / { return 200 "ok\n"; }
        location = /hpack {                  # long header value -> HPACK Huffman encode (AP59)
            add_header X-Smoke-Long "$HPACK_VAL";
            return 200 "ok\n";
        }
        location = /auth {                  # dummy auth_http endpoint for the mail block
            add_header Auth-Status OK;
            add_header Auth-Server 127.0.0.1;
            add_header Auth-Port   $HPORT;
            return 200;
        }
    }

$SSL_SERVER
}

stream {
    upstream smoke_be {
        zone smoke_be 64k;                  # shared-memory upstream zone (stream): AP40/46/71/72
        server 127.0.0.1:$HPORT;
    }

    limit_conn_zone \$binary_remote_addr zone=smoke_lc:10m;   # stream limit_conn shm rbtree: AP40/58

    server {
        listen 127.0.0.1:$SPORT;
        proxy_pass smoke_be;               # stream proxy through the shm upstream zone
    }
    server {
        listen 127.0.0.1:$SPORT2;
        limit_conn smoke_lc 5;
        proxy_pass smoke_be;
    }
}

mail {
    auth_http 127.0.0.1:$HPORT/auth;        # mail + mail_ssl modules compiled in; exercise accept/greeting
    server {
        listen 127.0.0.1:$MPORT;
        protocol smtp;
        smtp_auth none;
    }
}
EOF

echo "SMOKE: starting nginx ($BIN) prefix=$PREFIX ports h=$HPORT s=$SPORT/$SPORT2 smtp=$MPORT"
if ! "$BIN" -p "$PREFIX" -c "$PREFIX/nginx.conf"; then
    echo "SMOKE ERROR: nginx failed to start (a newly-enabled module may not be built)" >&2
    [ -f "$PREFIX/error.log" ] && tail -20 "$PREFIX/error.log" >&2
    exit 1
fi

# Wait for the master to come up (pid file) before driving traffic.
for _ in $(seq 1 30); do
    [ -f "$PREFIX/nginx.pid" ] && break
    sleep 0.2
done
if [ ! -f "$PREFIX/nginx.pid" ]; then
    echo "SMOKE ERROR: nginx did not create a pid file" >&2
    [ -f "$PREFIX/error.log" ] && tail -20 "$PREFIX/error.log" >&2
    exit 1
fi
sleep 1   # let the worker finish init (zone init happens in the worker)

# --- Drive a little live traffic through each new code path. --------------------------
# Client failures are non-fatal: the gate is "did a purecap worker take a CHERI fault",
# which the caller's strace measures; here we only need to make the worker run the code.
drive_tcp() { # host port payload
    local host="$1" port="$2" payload="$3"
    { exec 9<>"/dev/tcp/$host/$port"; } 2>/dev/null || { echo "  (connect $host:$port failed)"; return 0; }
    printf '%b' "$payload" >&9 2>/dev/null || true
    timeout 3 cat <&9 >/dev/null 2>&1 || true
    exec 9>&- 2>/dev/null || true
}

set +e
echo "SMOKE: driving stream proxy ($SPORT -> zone -> $HPORT)"
drive_tcp 127.0.0.1 "$SPORT"  'GET / HTTP/1.0\r\nHost: smoke\r\n\r\n'
echo "SMOKE: driving stream limit_conn proxy ($SPORT2)"
drive_tcp 127.0.0.1 "$SPORT2" 'GET / HTTP/1.0\r\nHost: smoke\r\n\r\n'
echo "SMOKE: driving http backend directly ($HPORT)"
drive_tcp 127.0.0.1 "$HPORT"  'GET / HTTP/1.0\r\nHost: smoke\r\n\r\n'
echo "SMOKE: driving mail/smtp greeting ($MPORT)"
drive_tcp 127.0.0.1 "$MPORT"  'QUIT\r\n'

# HTTP/2 (h2c): drive a request that RETURNS response headers so the server runs
# HPACK Huffman encoding on the response (the AP59 path). -D - forces curl to read
# the (Huffman-encoded) response header block back.
if command -v curl >/dev/null 2>&1; then
    echo "SMOKE: driving HTTP/2 h2c + HPACK Huffman response headers ($HPORT /hpack)"
    timeout 5 curl -s -D - --http2-prior-knowledge \
        "http://127.0.0.1:$HPORT/hpack" >/dev/null 2>&1 || true
    timeout 5 curl -s --http2-prior-knowledge \
        "http://127.0.0.1:$HPORT/" >/dev/null 2>&1 || true

    # https handshake against the ssl_ocsp_cache server (the OCSP cache zone is
    # already init'd in the worker at startup; this drives a live TLS worker too).
    if [ "$SSL_READY" = 1 ]; then
        echo "SMOKE: driving https handshake on ssl_ocsp_cache server ($HSPORT)"
        timeout 5 curl -sk "https://127.0.0.1:$HSPORT/" >/dev/null 2>&1 || true
        timeout 5 curl -sk --http2 "https://127.0.0.1:$HSPORT/" >/dev/null 2>&1 || true
    fi
fi
set -e

echo "SMOKE: traffic complete, stopping nginx"
# cleanup() (EXIT trap) stops nginx and removes the prefix.
exit 0
