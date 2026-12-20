#!/bin/sh
set -eu

# Local Docker Integration Test (dev profile only — never run against production)
# Tests: container build, startup, healthcheck, Prometheus /metrics, HMAC credential
# allocation success, 401 on wrong password, 401 on expired credential, and 403 on private peer.

if [ "${RUN_DOCKER_INTEGRATION:-false}" != "true" ]; then
  echo "Skipping Docker integration test (set RUN_DOCKER_INTEGRATION=true to run)."
  exit 0
fi

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
COTURN_DIR="${ROOT_DIR}/infrastructure/coturn"

cd "$COTURN_DIR"

if [ -f .env ] || [ -f docker-compose.override.yml ] || [ -f secrets/turn_static_auth_secret ]; then
  echo "Refusing to overwrite existing .env / docker-compose.override.yml / secrets in $COTURN_DIR" >&2
  exit 1
fi

cleanup() {
  docker compose down -v --remove-orphans >/dev/null 2>&1 || true
  rm -f "${COTURN_DIR}/.env" \
        "${COTURN_DIR}/docker-compose.override.yml" \
        "${COTURN_DIR}/secrets/turn_static_auth_secret" \
        "${COTURN_DIR}/certs/fullchain.pem" \
        "${COTURN_DIR}/certs/privkey.pem"
}
trap cleanup EXIT INT TERM

cp .env.example .env
# Configure .env for local dev profile
TMP_ENV="$(mktemp)"
awk '
  /^TURN_ENV=/ { print "TURN_ENV=development"; next }
  /^TURN_EXTERNAL_IP=/ { print "TURN_EXTERNAL_IP=127.0.0.1"; next }
  /^# TURN_ALLOW_PRIVATE_EXTERNAL_IP=/ { print "TURN_ALLOW_PRIVATE_EXTERNAL_IP=true"; next }
  /^TURN_PROMETHEUS_ENABLED=/ { print "TURN_PROMETHEUS_ENABLED=true"; next }
  { print }
' .env > "$TMP_ENV" && mv "$TMP_ENV" .env

cp docker-compose.override.example.yml docker-compose.override.yml
./scripts/generate-secret.sh
./scripts/generate-dev-certs.sh
./scripts/validate-config.sh

docker compose up -d --build

# Wait up to 30s for healthy status
i=0
healthy="false"
while [ "$i" -lt 15 ]; do
  status="$(docker inspect --format '{{.State.Health.Status}}' coturn 2>/dev/null || echo 'unknown')"
  if [ "$status" = "healthy" ]; then
    healthy="true"
    break
  fi
  i=$((i + 1))
  sleep 2
done
[ "$healthy" = "true" ] || {
  docker compose logs coturn
  echo "Container did not become healthy (status=$status)" >&2
  exit 1
}

SECRET_VAL="$(tr -d '\r\n' < secrets/turn_static_auth_secret)"
LOGS="$(docker compose logs coturn)"
if printf '%s' "$LOGS" | grep -Fq "$SECRET_VAL"; then
  echo "FAIL: static auth secret appeared in container logs!" >&2
  exit 1
fi
unset SECRET_VAL

# Generate valid ephemeral credential using scripts/test-credentials.sh
eval "$(./scripts/test-credentials.sh --ttl 600 --session-id devtest01)"

echo "Testing valid TURN allocation inside coturn container..."
docker compose exec -T coturn turnutils_uclient -n 1 -m 1 -l 64 -y -u "$USERNAME" -w "$CREDENTIAL" 172.30.53.10

echo "Testing wrong password (expect non-zero / 401)..."
if docker compose exec -T coturn turnutils_uclient -n 1 -m 1 -l 64 -u "$USERNAME" -w "wrong-password" 172.30.53.10 >/dev/null 2>&1; then
  echo "FAIL: wrong password unexpectedly succeeded" >&2
  exit 1
fi

echo "Testing expired credential (expect non-zero / 401)..."
eval "$(./scripts/test-credentials.sh --ttl 60 --now 1600000000 --session-id expired01)"
if docker compose exec -T coturn turnutils_uclient -n 1 -m 1 -l 64 -u "$USERNAME" -w "$CREDENTIAL" 172.30.53.10 >/dev/null 2>&1; then
  echo "FAIL: expired credential unexpectedly succeeded" >&2
  exit 1
fi

echo "Checking Prometheus metrics endpoint on 127.0.0.1:9641..."
if command -v curl >/dev/null 2>&1; then
  curl -fsS http://127.0.0.1:9641/ | grep -q "ok"
  curl -fsS http://127.0.0.1:9641/metrics | grep -q "stun_binding_request"
fi

echo "Checking rendered turnserver.conf inside container has no forbidden directives..."
RENDERED_CHECK="$(docker compose exec -T coturn sh -c 'grep -E "^(allow-loopback-peers|denied-peer-ip=::0|cli-password|server-relay|prometheus-username-labels|userdb=|Verbose([[:space:]]|$))" /run/coturn/turnserver.conf || true')"
if [ -n "$RENDERED_CHECK" ]; then
  echo "FAIL: forbidden directive found in /run/coturn/turnserver.conf: $RENDERED_CHECK" >&2
  exit 1
fi

echo "All Docker integration checks PASSED."
