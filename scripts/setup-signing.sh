#!/bin/zsh
# Crée (une seule fois) un certificat de signature local « DynamicIsland Local Signing »
# dans le trousseau de session. Signer chaque build avec ce même certificat permet à macOS
# de conserver les autorisations (Accessibilité, Automatisation…) entre les recompilations.
set -euo pipefail
NAME="DynamicIsland Local Signing"
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "✓ Certificat « $NAME » déjà présent."
    exit 0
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
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
PASS=$(openssl rand -hex 12)
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
    -out "$TMP/id.p12" -passout "pass:$PASS" 2>/dev/null
security import "$TMP/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "✓ Certificat « $NAME » créé dans le trousseau de session."
