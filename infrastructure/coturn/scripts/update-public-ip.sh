#!/bin/sh
set -eu

# OPTIONAL Cloudflare DDNS + coturn external-ip updater for dynamic home IPv4 lines.
# Requires a Cloudflare API token with Zone:DNS:Edit for kavlien.store in:
#   /root/.secrets/cloudflare-ddns.env (CF_API_TOKEN=..., CF_ZONE_ID=..., CF_RECORD_NAME=turn.kavlien.store)

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
COTURN_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${COTURN_DIR}/.env"
CF_SECRETS_FILE="${CF_SECRETS_FILE:-/root/.secrets/cloudflare-ddns.env}"

[ -r "$CF_SECRETS_FILE" ] || { printf 'Missing %s\n' "$CF_SECRETS_FILE" >&2; exit 1; }
[ -w "$ENV_FILE" ] || { printf 'Missing or unwritable %s\n' "$ENV_FILE" >&2; exit 1; }

# shellcheck disable=SC1090
. "$CF_SECRETS_FILE"
: "${CF_API_TOKEN:?CF_API_TOKEN required}"
: "${CF_ZONE_ID:?CF_ZONE_ID required}"
CF_RECORD_NAME="${CF_RECORD_NAME:-turn.kavlien.store}"

CURRENT_IP="$(curl -4 -fsS --max-time 10 https://ifconfig.me || curl -4 -fsS --max-time 10 https://api.ipify.org)"
printf '%s\n' "$CURRENT_IP" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || {
  echo "Failed to detect a valid public IPv4 address" >&2
  exit 1
}

OLD_IP="$(grep -E '^TURN_EXTERNAL_IP=' "$ENV_FILE" | head -n1 | cut -d= -f2- | tr -d '[:space:]\r')"
if [ "$CURRENT_IP" = "$OLD_IP" ]; then
  printf 'Public IP unchanged (%s).\n' "$CURRENT_IP"
  exit 0
fi

printf 'Public IP changed: %s -> %s. Updating Cloudflare DNS and coturn...\n' "${OLD_IP:-<unset>}" "$CURRENT_IP"

RECORD_JSON="$(curl -fsS --max-time 10 \
  -H "Authorization: Bearer ${CF_API_TOKEN}" \
  -H "Content-Type: application/json" \
  "https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}/dns_records?type=A&name=${CF_RECORD_NAME}")"

RECORD_ID="$(printf '%s' "$RECORD_JSON" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p' | head -n1)"
[ -n "$RECORD_ID" ] || { echo "Cloudflare A record ID not found for ${CF_RECORD_NAME}" >&2; exit 1; }

curl -fsS --max-time 10 -X PATCH \
  -H "Authorization: Bearer ${CF_API_TOKEN}" \
  -H "Content-Type: application/json" \
  --data "{\"type\":\"A\",\"name\":\"${CF_RECORD_NAME}\",\"content\":\"${CURRENT_IP}\",\"ttl\":1,\"proxied\":false}" \
  "https://api.cloudflare.com/client/v4/zones/${CF_ZONE_ID}/dns_records/${RECORD_ID}" >/dev/null

TMP_ENV="$(mktemp)"
trap 'rm -f "$TMP_ENV"' EXIT INT TERM
awk -v ip="$CURRENT_IP" '
  BEGIN { updated=0 }
  /^TURN_EXTERNAL_IP=/ { print "TURN_EXTERNAL_IP=" ip; updated=1; next }
  { print }
  END { if (!updated) print "TURN_EXTERNAL_IP=" ip }
' "$ENV_FILE" > "$TMP_ENV"
mv "$TMP_ENV" "$ENV_FILE"

"${SCRIPT_DIR}/validate-config.sh"
(cd "$COTURN_DIR" && docker compose up -d)
printf 'Updated Cloudflare A record and recreated coturn with external-ip=%s.\n' "$CURRENT_IP"
