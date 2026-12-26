#!/usr/bin/env bash
# Builds PKCS#12 fixtures for the Keychain tests from the EXISTING test PKI (never regenerates it).
# Output: Tests/EIDSignCoreTests/Fixtures/pki/{signer-rsa.p12,codesign-only.p12}, password "test".
#   signer-rsa.p12     signer-rsa key + certificate, sub-ca as the chain
#   codesign-only.p12  a fresh self-signed P-256 certificate whose only EKU is codeSigning
# The legacy PBE-SHA1-3DES / SHA-1 MAC encoding is used because `security import` rejects OpenSSL 3's default
# AES-based PKCS#12.
set -euo pipefail

OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKI="$ROOT/Tests/EIDSignCoreTests/Fixtures/pki"
PASSWORD="test"
LEGACY=(-certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1)

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

"$OPENSSL" pkcs12 -export "${LEGACY[@]}" \
    -inkey "$PKI/signer-rsa.key.pem" -in "$PKI/signer-rsa.pem" -certfile "$PKI/sub-ca.pem" \
    -name "eIDSign Test Signer RSA" -passout "pass:$PASSWORD" -out "$PKI/signer-rsa.p12"

"$OPENSSL" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 7300 \
    -subj "/CN=eIDSign Test Code Signing" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=codeSigning" \
    -keyout "$WORK/codesign.key.pem" -out "$WORK/codesign.pem"

"$OPENSSL" pkcs12 -export "${LEGACY[@]}" \
    -inkey "$WORK/codesign.key.pem" -in "$WORK/codesign.pem" \
    -name "eIDSign Test Code Signing" -passout "pass:$PASSWORD" -out "$PKI/codesign-only.p12"

echo "wrote $PKI/signer-rsa.p12 and $PKI/codesign-only.p12"
