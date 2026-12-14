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

# curl — purecap smoke exercise for the COMPREHENSIVE (TLS + compression) build.
#
# The prior hollow port straced only `curl --version`, which never exercises a single
# transfer and so is a vacuous CHERI-fault gate. This script instead drives the PURECAP
# curl binary through a REAL transfer that runs both newly-enabled subsystems at once:
#
#   * TLS  — a loopback HTTPS GET through curl's OpenSSL backend (lib/vtls/openssl.c):
#            full handshake + record layer + response read.
#   * zlib — the HTTPS response carries `Content-Encoding: gzip`, so curl runs its zlib
#            inflate path (lib/content_encoding.c) to decompress the body.
#
# The TLS peer is the NATIVE `openssl s_server` (-HTTP mode serves a file verbatim, so the
# file can carry its own HTTP headers + a gzip body). Only `curl` is the purecap binary under
# test; the caller straces this whole script and counts curl's CHERI faults (si_code=0x[abcd]
# / BUS_ADRALN). The native server never emits CHERI faults. It also drives a `file://`
# transfer (no server) to exercise the local-file protocol path.
#
# Used BOTH by:
#   * plan.json `smoke_command` — `bash projects/curl/smoke.sh _work/curl/build/src/curl`,
#     which verify-test.sh/smoke-check.sh run under strace every test cycle, and
#   * test.sh gate (b), which strace-wraps it inside the shipped Docker image.
# It exits 0 iff the version linkage asserts pass AND the TLS+gzip transfer decodes the
# expected body; any failure (including a module not actually linked) exits non-zero so a
# silently-reduced build is NOT a vacuous pass.
#
# Usage: smoke.sh [curl-binary]   (defaults to build/src/curl; may be relative to CWD)
set -u

CURL="${1:-build/src/curl}"
if ! CURL="$(readlink -f "$CURL" 2>/dev/null)" || [ ! -x "$CURL" ]; then
    echo "SMOKE ERROR: curl binary not found/executable: ${1:-build/src/curl}" >&2
    exit 1
fi

# --- 1. Version/linkage asserts: prove the comprehensive build really linked TLS + zlib ---
VER="$("$CURL" --version 2>&1)"
echo "$VER"
echo "$VER" | grep -qi 'OpenSSL'                     || { echo "SMOKE ERROR: curl not linked with OpenSSL (TLS)"; exit 1; }
echo "$VER" | grep -qiE 'zlib|libz'                  || { echo "SMOKE ERROR: curl not linked with zlib (compression)"; exit 1; }
echo "$VER" | grep -q 'aarch64-linux-musl_purecap'   || { echo "SMOKE ERROR: curl is not a purecap binary"; exit 1; }
echo "$VER" | grep -qi 'libz'                        && echo "SMOKE: zlib feature present"

command -v openssl >/dev/null 2>&1 || { echo "SMOKE ERROR: native openssl CLI required for TLS peer"; exit 1; }
command -v gzip    >/dev/null 2>&1 || { echo "SMOKE ERROR: gzip required to craft the compressed body"; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/curl-smoke.XXXXXX")"
SRV_PID=""
cleanup() {
    [ -n "$SRV_PID" ] && kill "$SRV_PID" >/dev/null 2>&1
    [ -n "$SRV_PID" ] && wait "$SRV_PID" 2>/dev/null
    rm -rf "$WORK" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# --- 2. Self-signed cert for the loopback TLS server ---
openssl req -x509 -newkey rsa:2048 -nodes -batch -subj "/CN=curl-smoke" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 1 >/dev/null 2>&1 \
  || { echo "SMOKE ERROR: self-signed cert generation failed"; exit 1; }

# --- 3. Craft a gzip-encoded HTTP/1.0 response. openssl s_server -HTTP serves ./path
#        verbatim, so the file must carry its own status line + headers, then the gzip body. ---
MARKER="curl-purecap-smoke-gzip-content-encoding-decoded-by-zlib"
printf '%s' "$MARKER" | gzip -c > "$WORK/body.gz"
GZLEN=$(wc -c < "$WORK/body.gz")
{
    printf 'HTTP/1.0 200 OK\r\n'
    printf 'Content-Type: text/plain\r\n'
    printf 'Content-Encoding: gzip\r\n'
    printf 'Content-Length: %s\r\n' "$GZLEN"
    printf 'Connection: close\r\n'
    printf '\r\n'
    cat "$WORK/body.gz"
} > "$WORK/resp"

PORT=$(( 20000 + (RANDOM % 20000) ))
# Persistent server (no -naccept): -HTTP mode re-serves ./resp verbatim on every
# connection and keeps listening, so a startup-race retry below does not exhaust it.
# (A bare TCP readiness probe would consume a single -naccept slot before curl's real
# request, so the probe is replaced by retrying the actual HTTPS+gzip transfer.) The
# cleanup trap kills the server on exit.
( cd "$WORK" && exec openssl s_server -quiet \
      -accept "127.0.0.1:$PORT" -cert cert.pem -key key.pem -HTTP ) >/dev/null 2>&1 &
SRV_PID=$!

echo "SMOKE: HTTPS + gzip transfer via purecap curl (OpenSSL backend) on 127.0.0.1:$PORT/resp"
# Retry the REAL transfer until the listener is up (startup race) or we give up. Only a
# transfer that actually completes is accepted; a CHERI fault in curl aborts the process
# (caught by the caller's strace), it does not look like a connect-refused retry.
OUT=""
RC=7
for _ in $(seq 1 50); do
    OUT="$("$CURL" -sS --compressed --insecure "https://127.0.0.1:$PORT/resp" 2>&1)"
    RC=$?
    # exit 7 == couldn't connect yet; keep waiting for the listener. Any other outcome
    # (success, or a real transfer error) is final.
    [ "$RC" -ne 7 ] && break
    sleep 0.1
done
echo "  curl exit=$RC decoded_body=[$OUT]"
if [ "$RC" -ne 0 ]; then
    echo "SMOKE ERROR: HTTPS/gzip transfer failed (curl exit $RC)"; exit 1
fi
case "$OUT" in
    *"$MARKER"*) echo "SMOKE: TLS handshake + zlib inflate OK" ;;
    *) echo "SMOKE ERROR: decompressed body did not match expected gzip payload"; exit 1 ;;
esac

# --- 4. Plain file:// transfer (no server): exercises the local-file protocol path. ---
echo "curl-purecap-smoke-local-file-ok" > "$WORK/local.txt"
if ! "$CURL" -sS "file://$WORK/local.txt" | grep -q 'curl-purecap-smoke-local-file-ok'; then
    echo "SMOKE ERROR: file:// transfer failed"; exit 1
fi
echo "SMOKE: file:// transfer OK"

echo "SMOKE: pass"
exit 0
