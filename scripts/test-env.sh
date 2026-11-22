#!/usr/bin/env bash
# Local test servers for integration tests (EIDSIGN_INTEGRATION=1):
#   18081  static HTTP server over Tests/EIDSignCoreTests/Fixtures/pki   (AIA caIssuers, CRLs)
#   18082  OCSP responder (scripts/ocsp_server.py, sub-ca database)
#   18083  RFC 3161 TSA (scripts/tsa_server.py)
# Usage: scripts/test-env.sh up|down|status
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKI="$ROOT/Tests/EIDSignCoreTests/Fixtures/pki"
STATE="${EIDSIGN_TEST_ENV_STATE:-$ROOT/.build/test-env}"   # pid files and logs (overridable for the script's own tests)
OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
PYTHON="${PYTHON:-/usr/bin/python3}"
SERVICES=(pki ocsp tsa)

port_of() { case "$1" in pki) echo 18081 ;; ocsp) echo 18082 ;; tsa) echo 18083 ;; esac; }
pidfile() { echo "$STATE/$1.pid"; }

# Part of the command line each server of ours runs with; it identifies the process behind a PID.
signature() {
    case "$1" in
        pki) echo "$ROOT/scripts/static_server.py --port 18081" ;;
        ocsp) echo "$ROOT/scripts/ocsp_server.py --port 18082" ;;
        tsa) echo "$ROOT/scripts/tsa_server.py --port 18083" ;;
    esac
}

# Prints the PID from the pid file only if that process is alive AND is the server we started: a stale pid file may
# name a PID the system has since given to an unrelated process, which must never be signalled.
our_pid() {
    local pf pid cmd; pf="$(pidfile "$1")"
    [[ -f "$pf" ]] || return 1
    pid="$(tr -cd '0-9' < "$pf")"
    [[ -n "$pid" ]] || return 1
    cmd="$(ps -p "$pid" -o command= 2>/dev/null)" || return 1
    [[ "$cmd" == *"$(signature "$1")"* ]] || return 1
    echo "$pid"
}

is_running() { our_pid "$1" >/dev/null; }

# Readiness = a REAL request per service (an empty TCP connect is not a valid probe).
probe() {
    case "$1" in
        pki) curl -sf -m 3 -o /dev/null "http://127.0.0.1:18081/root-ca.der" ;;
        ocsp) "$OPENSSL" ocsp -issuer "$PKI/sub-ca.pem" -cert "$PKI/signer-rsa.pem" -url http://127.0.0.1:18082 \
                  -no_cert_verify -timeout 3 2>/dev/null | grep -q ": good" ;;
        tsa) local q; q="$(mktemp)"
             echo probe | "$OPENSSL" ts -query -data /dev/stdin -sha256 -cert -out "$q" 2>/dev/null
             curl -sf -m 5 -o /dev/null -H 'Content-Type: application/timestamp-query' --data-binary "@$q" \
                  http://127.0.0.1:18083/
             local rc=$?; rm -f "$q"; return $rc ;;
    esac
}

port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

start() {
    local name="$1" log="$STATE/$1.log"
    case "$name" in
        pki) nohup "$PYTHON" -I "$ROOT/scripts/static_server.py" --port 18081 --directory "$PKI" >"$log" 2>&1 & ;;
        ocsp) nohup "$PYTHON" -I "$ROOT/scripts/ocsp_server.py" --port 18082 --pki "$PKI" \
                  --openssl "$OPENSSL" >"$log" 2>&1 & ;;
        tsa) nohup "$PYTHON" -I "$ROOT/scripts/tsa_server.py" --port 18083 --pki "$PKI" --workdir "$STATE" \
                  --openssl "$OPENSSL" >"$log" 2>&1 & ;;
    esac
    echo $! > "$(pidfile "$name")"
}

cmd_up() {
    mkdir -p "$STATE"
    for name in "${SERVICES[@]}"; do
        if is_running "$name"; then continue; fi
        if port_open "$(port_of "$name")"; then
            echo "port $(port_of "$name") already in use by a foreign process ($name)" >&2
            exit 1
        fi
        start "$name"
    done
    for _ in $(seq 1 100); do
        local ready=1
        for name in "${SERVICES[@]}"; do probe "$name" || ready=0; done
        if [[ $ready == 1 ]]; then cmd_status; return 0; fi
        sleep 0.1
    done
    echo "test environment did not become ready within 10 s; see $STATE/*.log" >&2
    cmd_down
    exit 1
}

cmd_down() {
    for name in "${SERVICES[@]}"; do
        local pf pid; pf="$(pidfile "$name")"
        [[ -f "$pf" ]] || continue
        if pid="$(our_pid "$name")"; then
            kill "$pid" 2>/dev/null || true
            for _ in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done   # wait for the exit
        else
            echo "$name: stale pid file (process gone or not ours); nothing killed" >&2
        fi
        rm -f "$pf"
    done
}

cmd_status() {
    for name in "${SERVICES[@]}"; do
        local pid
        if pid="$(our_pid "$name")"; then echo "$name: running (port $(port_of "$name"), pid $pid)"
        else echo "$name: stopped"; fi
    done
}

case "${1:-}" in
    up) cmd_up ;;
    down) cmd_down ;;
    status) cmd_status ;;
    *) echo "usage: $0 up|down|status" >&2; exit 2 ;;
esac
