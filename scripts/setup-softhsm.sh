#!/usr/bin/env bash
# Re-creates the SoftHSM test token "MDSignTest" under .build/softhsm.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKI="$ROOT/Tests/EIDSignCoreTests/Fixtures/pki"
HSM="$ROOT/.build/softhsm"
MODULE="${SOFTHSM_MODULE:-/opt/homebrew/lib/softhsm/libsofthsm2.so}"

rm -rf "$HSM"
mkdir -p "$HSM/tokens"
cat > "$HSM/softhsm2.conf" <<CONF
directories.tokendir = $HSM/tokens
objectstore.backend = file
log.level = ERROR
CONF
export SOFTHSM2_CONF="$HSM/softhsm2.conf"

softhsm2-util --init-token --free --label MDSignTest --so-pin 0000 --pin 1234

import_key() { # name id
  softhsm2-util --import "$PKI/$1.key.pem" --token MDSignTest --pin 1234 --id "$2" --label "$1"
}
write_cert() { # name id
  pkcs11-tool --module "$MODULE" --login --pin 1234 --token-label MDSignTest \
    --write-object "$PKI/$1.der" --type cert --id "$2" --label "$1"
}

import_key signer-rsa 01
import_key signer-ec 02
import_key auth-rsa 03
write_cert signer-rsa 01
write_cert signer-ec 02
write_cert auth-rsa 03
write_cert sub-ca 10

echo "SoftHSM token ready: SOFTHSM2_CONF=$SOFTHSM2_CONF"
