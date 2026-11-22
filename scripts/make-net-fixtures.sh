#!/usr/bin/env bash
# Generates TSA test fixtures from the EXISTING test PKI (read-only; never touches Fixtures/pki).
# Output: Tests/EIDSignCoreTests/Fixtures/net/{tsa-data.bin,tsa-request.tsq,tsa-response.tsr,tsa-token.der,ocsp-request.der,ocsp-signer-rsa.der}
set -euo pipefail

OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKI="$ROOT/Tests/EIDSignCoreTests/Fixtures/pki"
OUT="$ROOT/Tests/EIDSignCoreTests/Fixtures/net"
mkdir -p "$OUT"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Chain for the reply: TSA signer's issuer chain (sub-ca, root-ca).
cat "$PKI/sub-ca.pem" "$PKI/root-ca.pem" > "$WORK/chain.pem"
echo 01 > "$WORK/serial"

cat > "$WORK/ts.cnf" <<CNF
[ tsa ]
default_tsa = tsa_config

[ tsa_config ]
dir = $WORK
serial = \$dir/serial
crypto_device = builtin
signer_cert = $PKI/tsa.pem
certs = \$dir/chain.pem
signer_key = $PKI/tsa.key.pem
signer_digest = sha256
default_policy = 1.2.3.4.1
other_policies = 1.2.3.4.1
digests = sha256
accuracy = secs:1
ordering = no
tsa_name = no
ess_cert_id_chain = no
ess_cert_id_alg = sha256
CNF

head -c 32 /dev/urandom > "$OUT/tsa-data.bin"
"$OPENSSL" ts -query -data "$OUT/tsa-data.bin" -sha256 -no_nonce -cert -out "$OUT/tsa-request.tsq"
"$OPENSSL" ts -reply -config "$WORK/ts.cnf" -section tsa_config \
    -queryfile "$OUT/tsa-request.tsq" -out "$OUT/tsa-response.tsr"
"$OPENSSL" ts -reply -in "$OUT/tsa-response.tsr" -token_out -out "$OUT/tsa-token.der"
# OCSP request for signer-rsa (issuer sub-ca), used by the local-responder integration test.
"$OPENSSL" ocsp -issuer "$PKI/sub-ca.pem" -cert "$PKI/signer-rsa.pem" -reqout "$OUT/ocsp-request.der"
# Full OCSPResponse (status good) for signer-rsa, issued by sub-ca, signed by the `ocsp` responder cert.
"$OPENSSL" ocsp -issuer "$PKI/sub-ca.pem" -cert "$PKI/signer-rsa.pem" -no_nonce -reqout "$WORK/ocsp-signer-rsa.req"
"$OPENSSL" ocsp -index "$PKI/db/sub/index.txt" -rsigner "$PKI/ocsp.pem" -rkey "$PKI/ocsp.key.pem" \
    -CA "$PKI/sub-ca.pem" -reqin "$WORK/ocsp-signer-rsa.req" -respout "$OUT/ocsp-signer-rsa.der" -ndays 36500
echo "Wrote $OUT"
