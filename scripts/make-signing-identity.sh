#!/bin/sh
# Create a self-signed code-signing identity, "Leaf Local Signing", in your login keychain.
# Run once. make-app.sh then signs every build with it instead of ad hoc.
#
# Why: macOS remembers the permissions you give an app, such as access to Documents, by its
# signature. An ad-hoc signature is a hash of the binary, so each rebuild looks like a new app and asks again. A
# certificate signature is identified by bundle id + certificate, which survives rebuilds.
# The certificate stays on this Mac and is only good for signing your own builds.
set -e
NAME="Leaf Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "\"$NAME\" already exists."; exit 0
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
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
CNF
# /usr/bin/openssl is LibreSSL, whose .p12 files `security import` accepts (OpenSSL 3's need -legacy).
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -passout pass:leaf -out "$TMP/Leaf Local Signing.p12"
# -T: let codesign use the private key without asking each time.
security import "$TMP/Leaf Local Signing.p12" -k "$KEYCHAIN" -P leaf -T /usr/bin/codesign
echo "Created \"$NAME\". Rebuild with scripts/make-app.sh."
echo "On the first build macOS asks once whether codesign may use this key: enter your login password"
echo "and click Always Allow. Later builds won't ask."
