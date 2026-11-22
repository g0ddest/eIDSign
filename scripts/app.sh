#!/usr/bin/env bash
# The macOS app: XcodeGen project, build, UI tests, manual runs.
#   generate                      xcodegen generate --spec App/project.yml
#   build [debug|release]         generate + xcodebuild -> .build/xcode/Build/Products/<C>/eIDSign.app
#   ui-test [Class[/method]]      generate + xcodebuild test; the last output line is the .xcresult path
#   screens <xcresult> <dir>      export the screenshots attached to a result bundle
#   run [--softhsm] [file]        open -n the Debug build; --softhsm points it at SoftHSM and a scratch state
# Card safety: run WITHOUT --softhsm loads the real card driver; only a person who wants that should do it.
set -euo pipefail

CALLER_PWD="$PWD"   # a relative file given to `run` is the caller's, not ROOT's
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
SOFTHSM_LIB="/opt/homebrew/lib/softhsm/libsofthsm2.so"
SOFTHSM_CONF="$ROOT/.build/softhsm/softhsm2.conf"

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

generate() { xcodegen generate --spec App/project.yml --quiet; }

configuration() {
    case "${1:-debug}" in
        debug) echo Debug ;;
        release) echo Release ;;
        *) echo "unknown configuration: $1" >&2; exit 2 ;;
    esac
}

port_open() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

cmd="${1:-}"
[[ -n "$cmd" ]] || usage
shift || true

case "$cmd" in
    generate) generate ;;

    build)
        config="$(configuration "${1:-debug}")"
        generate
        xcodebuild -project App/EIDSign.xcodeproj -scheme EIDSign -configuration "$config" \
            -derivedDataPath .build/xcode build
        ;;

    ui-test)
        filter="${1:-}"
        generate
        if [[ ! -f "$SOFTHSM_CONF" ]]; then
            echo "missing $SOFTHSM_CONF: run scripts/setup-softhsm.sh" >&2
            exit 1
        fi
        for port in 18081 18082 18083; do
            if ! port_open "$port"; then
                echo "127.0.0.1:$port is not answering: run scripts/test-env.sh up" >&2
                exit 1
            fi
        done
        mkdir -p .build/xcode/results
        only=(-only-testing:EIDSignUITests)
        [[ -z "$filter" ]] || only=(-only-testing:"EIDSignUITests/$filter")
        name="${filter//\//-}"
        result=".build/xcode/results/${name:-all}-$(date +%Y%m%d-%H%M%S).xcresult"
        set +e
        xcodebuild test -project App/EIDSign.xcodeproj -scheme EIDSign -configuration Debug \
            -derivedDataPath .build/xcode -destination 'platform=macOS' "${only[@]}" \
            -resultBundlePath "$result"
        status=$?
        set -e
        # keep only the newest 5 result bundles (each can hold large attachments)
        ls -dt .build/xcode/results/*.xcresult 2>/dev/null | tail -n +6 | while IFS= read -r old; do rm -rf -- "$old"; done || true
        echo "$result"
        exit "$status"
        ;;

    screens)
        [[ $# -eq 2 ]] || usage
        xcrun xcresulttool export attachments --path "$1" --output-path "$2"
        ;;

    run)
        softhsm=0
        if [[ "${1:-}" == "--softhsm" ]]; then softhsm=1; shift; fi
        app=".build/xcode/Build/Products/Debug/eIDSign.app"
        [[ -d "$app" ]] || { echo "no Debug build: run scripts/app.sh build" >&2; exit 1; }
        args=(-n)
        if [[ $softhsm -eq 1 ]]; then
            mkdir -p "$ROOT/.build/manual/AppSupport"
            args+=(--env "EIDSIGN_PKCS11_LIBRARY=$SOFTHSM_LIB" --env "SOFTHSM2_CONF=$SOFTHSM_CONF"
                   --env "EIDSIGN_APP_SUPPORT_DIR=$ROOT/.build/manual/AppSupport" --env "EIDSIGN_DEFAULTS_SUITE=md.eidsign.manual")
        fi
        app="$ROOT/$app"
        if [[ $# -gt 0 ]]; then
            file="$1"
            [[ "$file" = /* ]] || file="$CALLER_PWD/$file"
            open "${args[@]}" -a "$app" "$file"
        else
            open "${args[@]}" "$app"
        fi
        ;;

    *) usage ;;
esac
