#!/bin/sh
set -eu

# DEV-ONLY self-signed TLS certificate generator for local Docker testing.
# NEVER use self-signed certificates in production (browsers reject them for TURNS).

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
COTURN_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
CERTS_DIR="${COTURN_DIR}/certs"
DOMAIN="${TURN_DOMAIN:-turn.kavlien.store}"

command -v openssl >/dev/null 2>&1 || {
  echo "openssl is required to generate dev certificates" >&2
  exit 1
}

mkdir -p "$CERTS_DIR"

TMP_CONF="$(mktemp)"
trap 'rm -f "$TMP_CONF"' EXIT INT TERM

cat > "$TMP_CONF" <<EOF
[req]
default_bits = 2048
prompt = no
default_md = sha256
x509_extensions = v3_req
distinguished_name = dn

[dn]
CN = ${DOMAIN}
O = StrangerChatApp-DEV-ONLY-SELF-SIGNED

[v3_req]
subjectAltName = @alt_names
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth

[alt_names]
DNS.1 = ${DOMAIN}
DNS.2 = localhost
IP.1 = 127.0.0.1
EOF

openssl ecparam -name prime256v1 -genkey -noout -out "${CERTS_DIR}/privkey.pem"
openssl req -new -x509 -days 30 -key "${CERTS_DIR}/privkey.pem" -out "${CERTS_DIR}/fullchain.pem" -config "$TMP_CONF"
chmod 644 "${CERTS_DIR}/fullchain.pem" "${CERTS_DIR}/privkey.pem"

printf 'Generated DEV-ONLY self-signed cert/key in %s for %s (valid 30 days).\n' "$CERTS_DIR" "$DOMAIN"
printf 'WARNING: Do NOT use dev certs in production; use certbot + certbot-deploy-hook.sh.\n'
