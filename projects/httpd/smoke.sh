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

# httpd — FAST CHERI smoke gate (the fix-loop's verify-test.sh smoke_command).
#
# Starts the INSTALLED dynamic purecap httpd with the EVENT MPM and EVERY built shared module
# LoadModule'd (from the installed default conf), serves one real request, then tears down. Run
# under strace by smoke-check.sh; any CHERI fault (si_code 0xa-0xd / BUS_ADRALN) fails the cycle.
# This quickly catches AP54 at LoadModule time and AP58 (worker_score.tid) in the event worker
# threads every cycle, without the full Perl/APR suites.
#
# Exits 0 only if httpd started AND served the request. Self-contained: writes its own conf +
# docroot, binds a high port, tears everything down.
set -uo pipefail

PREFIX="/usr/local/apache2"
HTTPD="$PREFIX/bin/httpd"
PORT=18090
D=/tmp/httpd-smoke

if [ ! -x "$HTTPD" ]; then
    echo "ERROR: $HTTPD not found — run build.sh (make install) first" >&2
    exit 1
fi

cleanup() {
    if [ -n "${HTTPD_PID:-}" ]; then
        kill "$HTTPD_PID" 2>/dev/null || true
        wait "$HTTPD_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pkill -f "httpd.*httpd-smoke" 2>/dev/null || true
rm -rf "$D"
mkdir -p "$D/htdocs" "$D/logs"
echo "<html><body>cheri-httpd-smoke-ok</body></html>" > "$D/htdocs/index.html"

# Pick a non-root runtime user when launched as root (mod_unixd requires it).
USER_LINES=""
if [ "$(id -u)" = "0" ]; then
    for u in www-data nobody daemon; do
        if id "$u" >/dev/null 2>&1; then
            g="$(id -gn "$u")"
            USER_LINES="User $u
Group $g"
            break
        fi
    done
fi

# Build the smoke conf: ServerRoot=$PREFIX so modules/ + mime.types resolve, every active
# LoadModule line from the installed default conf (loads ALL built shared modules incl. the
# event MPM), plus a minimal site on a high port.
{
    echo "ServerRoot \"$PREFIX\""
    grep -E '^[[:space:]]*LoadModule[[:space:]]' "$PREFIX/conf/httpd.conf"
    echo "Listen $PORT"
    echo "ServerName 127.0.0.1:$PORT"
    echo "PidFile \"$D/httpd.pid\""
    echo "ErrorLog \"$D/logs/error_log\""
    echo "LogLevel warn"
    echo "$USER_LINES"
    echo "DocumentRoot \"$D/htdocs\""
    echo "TypesConfig \"$PREFIX/conf/mime.types\""
    echo "<Directory \"$D/htdocs\">"
    echo "    Require all granted"
    echo "</Directory>"
} > "$D/smoke.conf"

echo "=== starting httpd (event MPM, all shared modules) ==="
# -X: single-process debug mode — still loads the event MPM .so and spins its worker threads
# (exercises AP58), but no detached child pool, so it is easy to supervise and kill.
"$HTTPD" -X -f "$D/smoke.conf" &
HTTPD_PID=$!

READY=0
for _ in $(seq 1 20); do
    sleep 0.5
    if ! kill -0 "$HTTPD_PID" 2>/dev/null; then
        echo "ERROR: httpd exited during startup (module load / MPM init)" >&2
        cat "$D/logs/error_log" 2>/dev/null || true
        exit 1
    fi
    if curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$PORT/"; then
        READY=1
        break
    fi
done

if [ "$READY" -ne 1 ]; then
    echo "ERROR: httpd did not answer on port $PORT" >&2
    cat "$D/logs/error_log" 2>/dev/null || true
    exit 1
fi

BODY="$(curl -s --max-time 5 "http://127.0.0.1:$PORT/" || true)"
if ! printf '%s' "$BODY" | grep -q "cheri-httpd-smoke-ok"; then
    echo "ERROR: unexpected response body: $BODY" >&2
    exit 1
fi

echo "SMOKE_OK: httpd served one request with all shared modules loaded (event MPM)"
exit 0
