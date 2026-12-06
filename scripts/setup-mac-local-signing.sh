#!/usr/bin/env bash
set -euo pipefail

# Creates a persistent local self-signed Code Signing certificate named "SunDeck Local Dev"
# in the user's login keychain. Once created, scripts/build-mac.sh automatically signs
# SunDeck.app with this certificate and a stable designated requirement, so macOS TCC
# (Accessibility & Screen Recording) stays granted across rebuilds instead of resetting
# on every ad-hoc CDHash change.

CERT_NAME="${1:-SunDeck Local Dev}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -q "\"${CERT_NAME}\""; then
  echo "OK: Code signing identity \"${CERT_NAME}\" already exists in login keychain."
  security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" | grep "\"${CERT_NAME}\""
  exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sundeck-cert.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/cert.cfg" <<CFG
[ req ]
distinguished_name = req_dn
x509_extensions = v3_codesign
prompt = no

[ req_dn ]
CN = ${CERT_NAME}

[ v3_codesign ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CFG

echo "==> Generating 10-year self-signed code signing certificate: ${CERT_NAME}"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP_DIR/key.pem" \
  -out "$TMP_DIR/cert.pem" \
  -config "$TMP_DIR/cert.cfg" 2>/dev/null

openssl pkcs12 -export \
  -out "$TMP_DIR/cert.p12" \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -passout pass:sundeck-local

echo "==> Importing \"${CERT_NAME}\" into login keychain (macOS may prompt for your password once)"
security import "$TMP_DIR/cert.p12" \
  -k "$LOGIN_KEYCHAIN" \
  -P sundeck-local \
  -T /usr/bin/codesign

echo "==> Marking \"${CERT_NAME}\" as trusted for code signing (macOS may prompt once)"
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$TMP_DIR/cert.pem"

echo "==> Verifying code signing identity"
security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" | grep "\"${CERT_NAME}\""
echo "Done! Re-run './scripts/build-mac.sh --skip-tests' to sign SunDeck.app with \"${CERT_NAME}\"."
