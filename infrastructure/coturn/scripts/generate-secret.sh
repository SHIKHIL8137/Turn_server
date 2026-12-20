#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
COTURN_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
SECRET_PATH="${COTURN_DIR}/secrets/turn_static_auth_secret"
FORCE="false"

if [ "${1:-}" = "--force" ]; then
  FORCE="true"
fi

if [ -f "$SECRET_PATH" ] && [ "$FORCE" != "true" ]; then
  printf 'Secret already exists at %s. Pass --force to overwrite.\n' "$SECRET_PATH" >&2
  exit 1
fi

command -v openssl >/dev/null 2>&1 || {
  echo "openssl is required to generate the static auth secret" >&2
  exit 1
}

mkdir -p "$(dirname "$SECRET_PATH")"
umask 077
openssl rand -hex 32 | tr -d '\n' > "$SECRET_PATH"
chmod 600 "$SECRET_PATH"

printf 'Generated 256-bit hex secret at %s (mode 600). Secret value intentionally not printed.\n' "$SECRET_PATH"
printf 'Copy the exact file contents to Render env var TURN_STATIC_AUTH_SECRET.\n'
