#!/usr/bin/env bash
# Local test servers for integration tests (MDSIGN_INTEGRATION=1):
#   18081  static HTTP server over Tests/MDSignCoreTests/Fixtures/pki   (AIA caIssuers, CRLs)
#   18082  OCSP responder (openssl ocsp, sub-ca database)
#   18083  RFC 3161 TSA (scripts/tsa_server.py)
# Usage: scripts/test-env.sh up|down|status
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKI="$ROOT/Tests/MDSignCoreTests/Fixtures/pki"
STATE="$ROOT/.build/test-env"
OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
PYTHON="${PYTHON:-/usr/bin/python3}"
SERVICES=(pki ocsp tsa)

port_of() { case "$1" in pki) echo 18081 ;; ocsp) echo 18082 ;; tsa) echo 18083 ;; esac; }
pidfile() { echo "$STATE/$1.pid"; }

is_running() {
    local pf; pf="$(pidfile "$1")"
    [[ -f "$pf" ]] && kill -0 "$(cat "$pf")" 2>/dev/null
}

port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

start() {
    local name="$1" log="$STATE/$1.log"
    case "$name" in
        pki) nohup "$PYTHON" -I -m http.server 18081 --bind 127.0.0.1 --directory "$PKI" >"$log" 2>&1 & ;;
        # openssl ocsp -port takes only a port number (no host), so it listens on all interfaces.
        ocsp) nohup "$OPENSSL" ocsp -index "$PKI/db/sub/index.txt" -port 18082 -rsigner "$PKI/ocsp.pem" \
                  -rkey "$PKI/ocsp.key.pem" -CA "$PKI/sub-ca.pem" -text >"$log" 2>&1 & ;;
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
        for name in "${SERVICES[@]}"; do port_open "$(port_of "$name")" || ready=0; done
        if [[ $ready == 1 ]]; then cmd_status; return 0; fi
        sleep 0.1
    done
    echo "test environment did not become ready within 10 s; see $STATE/*.log" >&2
    cmd_down
    exit 1
}

cmd_down() {
    for name in "${SERVICES[@]}"; do
        local pf; pf="$(pidfile "$name")"
        if [[ -f "$pf" ]]; then
            kill "$(cat "$pf")" 2>/dev/null || true
            rm -f "$pf"
        fi
    done
}

cmd_status() {
    for name in "${SERVICES[@]}"; do
        if is_running "$name"; then echo "$name: running (port $(port_of "$name"), pid $(cat "$(pidfile "$name")"))"
        else echo "$name: stopped"; fi
    done
}

case "${1:-}" in
    up) cmd_up ;;
    down) cmd_down ;;
    status) cmd_status ;;
    *) echo "usage: $0 up|down|status" >&2; exit 2 ;;
esac
