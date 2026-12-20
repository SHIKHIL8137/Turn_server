#!/bin/sh
set -eu

# Generates an ephemeral TURN REST credential locally for testing with turnutils_uclient.
# Matches backend/api/src/calls/ice-servers.ts:
#   username   = "<unix_expiry_seconds>:<opaque_session_id>"
#   credential = Base64(HMAC-SHA1(TURN_STATIC_AUTH_SECRET, username))
# Never prints the static auth secret.

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
COTURN_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
SECRET_FILE="${COTURN_DIR}/secrets/turn_static_auth_secret"
TTL_SEC="${TURN_CREDENTIAL_TTL_SEC:-7200}"
SESSION_ID=""
NOW_SEC=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --secret-file)
      SECRET_FILE="$2"
      shift 2
      ;;
    --ttl)
      TTL_SEC="$2"
      shift 2
      ;;
    --session-id)
      SESSION_ID="$2"
      shift 2
      ;;
    --now)
      NOW_SEC="$2"
      shift 2
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

[ -r "$SECRET_FILE" ] || {
  printf 'Secret file not found or unreadable: %s\n' "$SECRET_FILE" >&2
  exit 1
}

if [ -z "$SESSION_ID" ]; then
  if command -v openssl >/dev/null 2>&1; then
    SESSION_ID="cli-$(openssl rand -hex 8)"
  else
    SESSION_ID="cli-$(date -u +%s)"
  fi
fi

case "$SESSION_ID" in
  *:*)
    echo "Session ID must not contain ':'" >&2
    exit 1
    ;;
esac

[ -n "$NOW_SEC" ] || NOW_SEC="$(date -u +%s)"
EXPIRY="$((NOW_SEC + TTL_SEC))"
USERNAME="${EXPIRY}:${SESSION_ID}"

SECRET_VAL="$(tr -d '\r\n' < "$SECRET_FILE")"
[ -n "$SECRET_VAL" ] || {
  echo "Secret file is empty" >&2
  exit 1
}

if command -v openssl >/dev/null 2>&1; then
  CREDENTIAL="$(printf '%s' "$USERNAME" | openssl dgst -sha1 -hmac "$SECRET_VAL" -binary | openssl base64 -A)"
elif command -v node >/dev/null 2>&1; then
  CREDENTIAL="$(SECRET_VAL="$SECRET_VAL" TURN_USER="$USERNAME" node -e "const c=require('node:crypto'); process.stdout.write(c.createHmac('sha1', process.env.SECRET_VAL).update(process.env.TURN_USER).digest('base64'));")"
elif command -v python3 >/dev/null 2>&1; then
  CREDENTIAL="$(SECRET_VAL="$SECRET_VAL" TURN_USER="$USERNAME" python3 -c "import os, hmac, hashlib, base64; print(base64.b64encode(hmac.new(os.environ['SECRET_VAL'].encode(), os.environ['TURN_USER'].encode(), hashlib.sha1).digest()).decode(), end='')")"
else
  echo "openssl, node, or python3 is required to compute HMAC-SHA1" >&2
  exit 1
fi

unset SECRET_VAL

printf 'USERNAME=%s\n' "$USERNAME"
printf 'CREDENTIAL=%s\n' "$CREDENTIAL"
printf 'EXPIRES_AT=%s\n' "$EXPIRY"
printf 'TTL_SEC=%s\n' "$TTL_SEC"
