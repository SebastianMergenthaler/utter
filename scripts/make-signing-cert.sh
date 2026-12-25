#!/bin/bash
# Creates a self-signed code-signing certificate, "Utter Local Signing", in a keychain of its own
# (~/.utter/signing.keychain-db). install.sh signs Utter with it when it exists, so macOS sees
# every rebuild as the same app and the Accessibility permission survives reinstalls.
# The keychain has its own random password, kept next to it, so signing never needs your login
# password or a keychain prompt. Delete ~/.utter/signing.* to remove it.
set -euo pipefail

NAME="Utter Local Signing"
DIR="$HOME/.utter"
KEYCHAIN="$DIR/signing.keychain-db"
PASSFILE="$DIR/signing.keychain-pass"

if [[ -f "$KEYCHAIN" && -f "$PASSFILE" ]]; then
  echo "\"$NAME\" already exists in $KEYCHAIN."
  exit 0
fi

mkdir -p "$DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT   # the private key never outlives this script outside the keychain

KC_PASS="$(openssl rand -hex 24)"
P12_PASS="$(openssl rand -hex 16)"
(umask 077 && printf '%s' "$KC_PASS" > "$PASSFILE")

cat > "$WORK/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
  -out "$WORK/identity.p12" -passout "pass:$P12_PASS"

security create-keychain -p "$KC_PASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"   # no auto-lock
security unlock-keychain -p "$KC_PASS" "$KEYCHAIN"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign >/dev/null
# Let Apple's codesign use the key without asking.
security set-key-partition-list -S apple-tool:,apple: -s -k "$KC_PASS" "$KEYCHAIN" >/dev/null

echo "Created \"$NAME\" in $KEYCHAIN."
