#!/bin/sh
set -eu

# Certbot --deploy-hook script.
# Copies renewed Let's Encrypt fullchain.pem and privkey.pem into infrastructure/coturn/certs,
# sets ownership to coturn's container UID:GID (65534:65533), and signals coturn to reload TLS certs.

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
COTURN_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
CERTS_DIR="${COTURN_DIR}/certs"

LINEAGE="${RENEWED_LINEAGE:-/etc/letsencrypt/live/turn.kavlien.store}"
SRC_CHAIN="${LINEAGE}/fullchain.pem"
SRC_KEY="${LINEAGE}/privkey.pem"

[ -r "$SRC_CHAIN" ] || { printf 'Missing cert: %s\n' "$SRC_CHAIN" >&2; exit 1; }
[ -r "$SRC_KEY" ] || { printf 'Missing key: %s\n' "$SRC_KEY" >&2; exit 1; }

mkdir -p "$CERTS_DIR"
install -m 0644 -o 65534 -g 65533 "$SRC_CHAIN" "${CERTS_DIR}/fullchain.pem"
install -m 0600 -o 65534 -g 65533 "$SRC_KEY" "${CERTS_DIR}/privkey.pem"

# coturn 4.19.2 reloads TLS certificates and keys cleanly on SIGUSR2 without dropping active calls.
if command -v docker >/dev/null 2>&1; then
  cd "$COTURN_DIR"
  if docker compose ps --status running -q coturn | grep -q .; then
    if docker compose kill -s SIGUSR2 coturn >/dev/null 2>&1; then
      echo "Deployed TLS certs and sent SIGUSR2 reload signal to coturn."
    else
      echo "SIGUSR2 failed; restarting coturn container..."
      docker compose restart coturn
    fi
  else
    echo "Deployed TLS certs; coturn container is not running."
  fi
fi
