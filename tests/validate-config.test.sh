#!/bin/sh
set -eu

# Shell test harness for infrastructure/coturn/scripts/validate-config.sh
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"
VALIDATE="${ROOT_DIR}/infrastructure/coturn/scripts/validate-config.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

mkdir -p "${TMP_DIR}/certs" "${TMP_DIR}/secrets"

# Create valid test secret (64 hex chars, mode 600)
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef' > "${TMP_DIR}/secret_ok"
chmod 600 "${TMP_DIR}/secret_ok"

# Create short secret and placeholder secret
printf 'short-secret' > "${TMP_DIR}/secret_short"
chmod 600 "${TMP_DIR}/secret_short"

printf 'CHANGE_THIS_SECRET_00000000000000000000000000' > "${TMP_DIR}/secret_placeholder"
chmod 600 "${TMP_DIR}/secret_placeholder"

# Create dev self-signed cert in TMP_DIR/certs if openssl exists
if command -v openssl >/dev/null 2>&1; then
  cat > "${TMP_DIR}/cert.cnf" <<'EOF'
[req]
prompt = no
default_md = sha256
x509_extensions = v3_req
distinguished_name = dn
[dn]
CN = turn.kavlien.store
[v3_req]
subjectAltName = @alt
[alt]
DNS.1 = turn.kavlien.store
EOF
  openssl ecparam -name prime256v1 -genkey -noout -out "${TMP_DIR}/certs/privkey.pem" >/dev/null 2>&1
  openssl req -new -x509 -days 30 -key "${TMP_DIR}/certs/privkey.pem" -out "${TMP_DIR}/certs/fullchain.pem" -config "${TMP_DIR}/cert.cnf" >/dev/null 2>&1
  chmod 644 "${TMP_DIR}/certs/fullchain.pem" "${TMP_DIR}/certs/privkey.pem"
fi

write_env() {
  cat > "$1" <<EOF
TURN_ENV=${2}
TURN_DOMAIN=turn.kavlien.store
TURN_REALM=turn.kavlien.store
TURN_EXTERNAL_IP=${3}
TURN_CONTAINER_IP=172.30.53.10
TURN_ALLOW_PRIVATE_EXTERNAL_IP=${4}
TURN_UDP_PORT=${5}
TURN_TCP_PORT=${6}
TURN_TLS_PORT=5349
TURN_TLS_ENABLED=${7}
TURN_MIN_PORT=${8}
TURN_MAX_PORT=${9}
TURN_MAX_ALLOCATIONS=${10}
TURN_MAX_PEER_CONNECTIONS=10
TURN_MAX_BPS=64000
TURN_BPS_CAPACITY=0
TURN_LOG_LEVEL=${11}
TURN_PROMETHEUS_ENABLED=false
TURN_METRICS_BIND=${12}
EOF
}

TESTS_RUN=0
TESTS_FAILED=0

assert_pass() {
  name="$1"
  shift
  TESTS_RUN=$((TESTS_RUN + 1))
  if "$@" >/dev/null 2>&1; then
    printf 'PASS [test]: %s\n' "$name"
  else
    printf 'FAIL [test]: %s (expected exit 0)\n' "$name" >&2
    TESTS_FAILED=$((TESTS_FAILED + 1))
  fi
}

assert_fail() {
  name="$1"
  shift
  TESTS_RUN=$((TESTS_RUN + 1))
  if "$@" >/dev/null 2>&1; then
    printf 'FAIL [test]: %s (expected non-zero exit)\n' "$name" >&2
    TESTS_FAILED=$((TESTS_FAILED + 1))
  else
    printf 'PASS [test]: %s\n' "$name"
  fi
}

# 1. Valid dev config (TLS disabled if openssl missing, enabled otherwise)
TLS_FLAG="true"
command -v openssl >/dev/null 2>&1 || TLS_FLAG="false"
write_env "${TMP_DIR}/dev.env" development 127.0.0.1 true 3478 3478 "$TLS_FLAG" 49160 49200 41 info 127.0.0.1
assert_pass "valid development env" \
  "$VALIDATE" --env-file "${TMP_DIR}/dev.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 2. Valid production config with public IP
write_env "${TMP_DIR}/prod.env" production 203.0.114.10 false 3478 3478 "$TLS_FLAG" 49160 49200 41 info 127.0.0.1
if [ "$TLS_FLAG" = "true" ]; then
  assert_pass "valid production env" \
    "$VALIDATE" --env-file "${TMP_DIR}/prod.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose
fi

# 3. Missing env file
assert_fail "missing env file" \
  "$VALIDATE" --env-file "${TMP_DIR}/nonexistent.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 4. Private IP in production
write_env "${TMP_DIR}/priv_prod.env" production 192.168.1.50 false 3478 3478 "$TLS_FLAG" 49160 49200 41 info 127.0.0.1
assert_fail "private TURN_EXTERNAL_IP rejected in production" \
  "$VALIDATE" --env-file "${TMP_DIR}/priv_prod.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 5. CGNAT IP in production
write_env "${TMP_DIR}/cgnat_prod.env" production 100.64.5.10 false 3478 3478 "$TLS_FLAG" 49160 49200 41 info 127.0.0.1
assert_fail "CGNAT 100.64.x.x rejected in production" \
  "$VALIDATE" --env-file "${TMP_DIR}/cgnat_prod.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 6. TURN_ALLOW_PRIVATE_EXTERNAL_IP=true rejected in production
write_env "${TMP_DIR}/allow_priv_prod.env" production 203.0.114.10 true 3478 3478 "$TLS_FLAG" 49160 49200 41 info 127.0.0.1
assert_fail "TURN_ALLOW_PRIVATE_EXTERNAL_IP=true rejected in production" \
  "$VALIDATE" --env-file "${TMP_DIR}/allow_priv_prod.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 7. Inverted port range
write_env "${TMP_DIR}/bad_ports.env" development 127.0.0.1 true 3478 3478 "$TLS_FLAG" 49200 49160 41 info 127.0.0.1
assert_fail "inverted relay port range rejected" \
  "$VALIDATE" --env-file "${TMP_DIR}/bad_ports.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 8. TCP port != UDP port
write_env "${TMP_DIR}/mismatch_ports.env" development 127.0.0.1 true 3478 3479 "$TLS_FLAG" 49160 49200 41 info 127.0.0.1
assert_fail "TURN_TCP_PORT != TURN_UDP_PORT rejected" \
  "$VALIDATE" --env-file "${TMP_DIR}/mismatch_ports.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 9. Short secret
assert_fail "short secret rejected" \
  "$VALIDATE" --env-file "${TMP_DIR}/dev.env" --secret-file "${TMP_DIR}/secret_short" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 10. Placeholder secret in production
assert_fail "placeholder secret rejected in production" \
  "$VALIDATE" --env-file "${TMP_DIR}/prod.env" --secret-file "${TMP_DIR}/secret_placeholder" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 11. Forbidden Verbose log level
write_env "${TMP_DIR}/verbose_caps.env" development 127.0.0.1 true 3478 3478 "$TLS_FLAG" 49160 49200 41 Verbose 127.0.0.1
assert_fail "TURN_LOG_LEVEL=Verbose rejected" \
  "$VALIDATE" --env-file "${TMP_DIR}/verbose_caps.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 12. Forbidden metrics bind 0.0.0.0
write_env "${TMP_DIR}/metrics_public.env" development 127.0.0.1 true 3478 3478 "$TLS_FLAG" 49160 49200 41 info 0.0.0.0
assert_fail "TURN_METRICS_BIND=0.0.0.0 rejected" \
  "$VALIDATE" --env-file "${TMP_DIR}/metrics_public.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose

# 13. TURN_MAX_ALLOCATIONS > relay port count emits WARN (still exits 0)
write_env "${TMP_DIR}/warn_alloc.env" development 127.0.0.1 true 3478 3478 "$TLS_FLAG" 49160 49200 100 info 127.0.0.1
TESTS_RUN=$((TESTS_RUN + 1))
warn_out="$("$VALIDATE" --env-file "${TMP_DIR}/warn_alloc.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose 2>&1)"
if printf '%s' "$warn_out" | grep -q "WARN: TURN_MAX_ALLOCATIONS"; then
  printf 'PASS [test]: TURN_MAX_ALLOCATIONS > port count emits WARN\n'
else
  printf 'FAIL [test]: expected WARN for TURN_MAX_ALLOCATIONS > port count\n' >&2
  TESTS_FAILED=$((TESTS_FAILED + 1))
fi

# 14. Forbidden directive detection in template
TESTS_RUN=$((TESTS_RUN + 1))
BROKEN_DIR="${TMP_DIR}/broken_repo"
mkdir -p "${BROKEN_DIR}/scripts" "${BROKEN_DIR}/secrets" "${BROKEN_DIR}/certs"
cp "$VALIDATE" "${BROKEN_DIR}/scripts/validate-config.sh"
chmod +x "${BROKEN_DIR}/scripts/validate-config.sh"
cp "${ROOT_DIR}/infrastructure/coturn/turnserver.conf.template" "${BROKEN_DIR}/turnserver.conf.template"
printf '\nallow-loopback-peers\n' >> "${BROKEN_DIR}/turnserver.conf.template"
if "${BROKEN_DIR}/scripts/validate-config.sh" --env-file "${TMP_DIR}/dev.env" --secret-file "${TMP_DIR}/secret_ok" --cert-dir "${TMP_DIR}/certs" --skip-docker-compose >/dev/null 2>&1; then
  printf 'FAIL [test]: forbidden directive allow-loopback-peers was not caught\n' >&2
  TESTS_FAILED=$((TESTS_FAILED + 1))
else
  printf 'PASS [test]: forbidden directive allow-loopback-peers detected and rejected\n'
fi

printf 'Shell tests complete: %d run, %d failed\n' "$TESTS_RUN" "$TESTS_FAILED"
[ "$TESTS_FAILED" -eq 0 ]
