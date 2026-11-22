#!/usr/bin/env bash
# Regenerates the whole EIDSign test PKI from scratch (test-only keys).
# Output: Tests/EIDSignCoreTests/Fixtures/pki/
set -euo pipefail

OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Tests/EIDSignCoreTests/Fixtures/pki"
DAYS=7300   # 20 years

rm -rf "$OUT"
mkdir -p "$OUT/db/root" "$OUT/db/sub"
export PKI_DB="$OUT/db"
CNF="$OUT/openssl.cnf"

cat > "$CNF" <<'CNF'
[ req ]
distinguished_name = req_dn
string_mask = utf8only
utf8 = yes
prompt = no

[ req_dn ]
CN = placeholder

[ root_ca ]
dir = $ENV::PKI_DB/root
database = $dir/index.txt
serial = $dir/serial
crlnumber = $dir/crlnumber
new_certs_dir = $dir
default_md = sha256
policy = policy_any
unique_subject = no
copy_extensions = none
default_crl_days = 7300

[ sub_ca ]
dir = $ENV::PKI_DB/sub
database = $dir/index.txt
serial = $dir/serial
crlnumber = $dir/crlnumber
new_certs_dir = $dir
default_md = sha256
policy = policy_any
unique_subject = no
copy_extensions = none
default_crl_days = 7300

[ policy_any ]
commonName = supplied

[ ext_sub_ca ]
basicConstraints = critical, CA:true
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
authorityInfoAccess = caIssuers;URI:http://127.0.0.1:18081/root-ca.der
crlDistributionPoints = URI:http://127.0.0.1:18081/root-ca.crl

[ ext_signer ]
basicConstraints = CA:false
keyUsage = critical, digitalSignature, nonRepudiation
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
authorityInfoAccess = caIssuers;URI:http://127.0.0.1:18081/sub-ca.der, OCSP;URI:http://127.0.0.1:18082
crlDistributionPoints = URI:http://127.0.0.1:18081/sub-ca.crl

[ ext_auth ]
basicConstraints = CA:false
keyUsage = critical, digitalSignature
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
authorityInfoAccess = caIssuers;URI:http://127.0.0.1:18081/sub-ca.der, OCSP;URI:http://127.0.0.1:18082
crlDistributionPoints = URI:http://127.0.0.1:18081/sub-ca.crl

[ ext_ocsp ]
basicConstraints = CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = OCSPSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
# id-pkix-ocsp-nocheck (RFC 6960): NULL value
1.3.6.1.5.5.7.48.1.5 = ASN1:NULL

[ ext_tsa ]
basicConstraints = CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, timeStamping
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
authorityInfoAccess = caIssuers;URI:http://127.0.0.1:18081/root-ca.der
crlDistributionPoints = URI:http://127.0.0.1:18081/root-ca.crl
CNF

for d in root sub; do
  : > "$PKI_DB/$d/index.txt"
  echo 1000 > "$PKI_DB/$d/serial"
  echo 1000 > "$PKI_DB/$d/crlnumber"
done

genkey() { # name type
  case "$2" in
    rsa) "$OPENSSL" genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$OUT/$1.key.pem" 2>/dev/null ;;
    ec)  "$OPENSSL" genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$OUT/$1.key.pem" ;;
  esac
}
csr() { # name CN
  "$OPENSSL" req -new -utf8 -config "$CNF" -key "$OUT/$1.key.pem" \
    -subj "/CN=$2" -out "$OUT/$1.csr"
}
issue() { # name issuerSection ext issuerCert issuerKey
  "$OPENSSL" ca -batch -notext -utf8 -preserveDN -config "$CNF" -name "$2" -extensions "$3" \
    -days "$DAYS" -cert "$4" -keyfile "$5" -in "$OUT/$1.csr" -out "$OUT/$1.pem"
}
finish() { # name
  "$OPENSSL" x509 -in "$OUT/$1.pem" -outform DER -out "$OUT/$1.der"
  rm -f "$OUT/$1.csr"
}

# root-ca (self-signed)
genkey root-ca rsa
"$OPENSSL" req -x509 -new -utf8 -config "$CNF" -key "$OUT/root-ca.key.pem" -sha256 -days "$DAYS" \
  -subj "/CN=MDSign Test Root CA" -addext "basicConstraints=critical,CA:true" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" -addext "subjectKeyIdentifier=hash" \
  -out "$OUT/root-ca.pem"
"$OPENSSL" x509 -in "$OUT/root-ca.pem" -outform DER -out "$OUT/root-ca.der"

R_CERT="$OUT/root-ca.pem"; R_KEY="$OUT/root-ca.key.pem"

genkey sub-ca rsa;   csr sub-ca "MDSign Test Sub CA"
issue sub-ca root_ca ext_sub_ca "$R_CERT" "$R_KEY"; finish sub-ca
S_CERT="$OUT/sub-ca.pem"; S_KEY="$OUT/sub-ca.key.pem"

genkey signer-rsa rsa; csr signer-rsa "Ion Popescu Ș"
issue signer-rsa sub_ca ext_signer "$S_CERT" "$S_KEY"; finish signer-rsa

genkey signer-ec ec;   csr signer-ec "Ion Popescu EC"
issue signer-ec sub_ca ext_signer "$S_CERT" "$S_KEY"; finish signer-ec

genkey auth-rsa rsa;   csr auth-rsa "Ion Popescu Auth"
issue auth-rsa sub_ca ext_auth "$S_CERT" "$S_KEY"; finish auth-rsa

genkey ocsp rsa;       csr ocsp "MDSign Test OCSP Responder"
issue ocsp sub_ca ext_ocsp "$S_CERT" "$S_KEY"; finish ocsp

genkey tsa rsa;        csr tsa "MDSign Test TSA"
issue tsa root_ca ext_tsa "$R_CERT" "$R_KEY"; finish tsa

# Empty CRLs (DER) and a certs-only PKCS#7 for sub-ca
"$OPENSSL" ca -gencrl -config "$CNF" -name root_ca -cert "$R_CERT" -keyfile "$R_KEY" -out "$OUT/root-ca.crl.pem"
"$OPENSSL" crl -in "$OUT/root-ca.crl.pem" -outform DER -out "$OUT/root-ca.crl"
"$OPENSSL" ca -gencrl -config "$CNF" -name sub_ca -cert "$S_CERT" -keyfile "$S_KEY" -out "$OUT/sub-ca.crl.pem"
"$OPENSSL" crl -in "$OUT/sub-ca.crl.pem" -outform DER -out "$OUT/sub-ca.crl"
"$OPENSSL" crl2pkcs7 -nocrl -certfile "$OUT/sub-ca.pem" -outform DER -out "$OUT/sub-ca.p7c"

# Per-certificate copies written by `openssl ca` (<serial>.pem) are redundant.
rm -f "$OUT"/*.crl.pem "$OUT"/*.csr "$PKI_DB"/*/[0-9A-F]*.pem "$PKI_DB"/*/*.old "$PKI_DB"/*/*.attr

echo "Test PKI written to $OUT"
