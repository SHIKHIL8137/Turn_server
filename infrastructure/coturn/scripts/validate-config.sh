#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
COTURN_DIR="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd)"

ENV_FILE="${COTURN_DIR}/.env"
SECRET_FILE_OVERRIDE=""
CERT_DIR_OVERRIDE=""
SKIP_DOCKER_COMPOSE="false"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --env-file)
      ENV_FILE="$2"
      shift 2
      ;;
    --secret-file)
      SECRET_FILE_OVERRIDE="$2"
      shift 2
      ;;
    --cert-dir)
      CERT_DIR_OVERRIDE="$2"
      shift 2
      ;;
    --skip-docker-compose)
      SKIP_DOCKER_COMPOSE="true"
      shift 1
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf 'PASS: %s\n' "$1"
}

warn() {
  WARN_COUNT=$((WARN_COUNT + 1))
  printf 'WARN: %s\n' "$1" >&2
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf 'FAIL: %s\n' "$1" >&2
}

is_uint() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

is_valid_port() {
  is_uint "$1" && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

is_valid_hostname() {
  h="$1"
  [ -n "$h" ] && [ "${#h}" -le 253 ] || return 1
  printf '%s\n' "$h" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$'
}

is_valid_ipv4() {
  ip="$1"
  printf '%s\n' "$ip" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
  IFS=. read -r o1 o2 o3 o4 <<EOF
$ip
EOF
  for oct in "$o1" "$o2" "$o3" "$o4"; do
    is_uint "$oct" || return 1
    [ "$oct" -le 255 ] || return 1
  done
  return 0
}

is_non_public_ipv4() {
  ip="$1"
  IFS=. read -r o1 o2 o3 o4 <<EOF
$ip
EOF
  [ "$o1" -eq 0 ] || [ "$o1" -eq 10 ] || [ "$o1" -eq 127 ] && return 0
  [ "$o1" -eq 100 ] && [ "$o2" -ge 64 ] && [ "$o2" -le 127 ] && return 0
  [ "$o1" -eq 169 ] && [ "$o2" -eq 254 ] && return 0
  [ "$o1" -eq 172 ] && [ "$o2" -ge 16 ] && [ "$o2" -le 31 ] && return 0
  [ "$o1" -eq 192 ] && [ "$o2" -eq 0 ] && { [ "$o3" -eq 0 ] || [ "$o3" -eq 2 ]; } && return 0
  [ "$o1" -eq 192 ] && [ "$o2" -eq 88 ] && [ "$o3" -eq 99 ] && return 0
  [ "$o1" -eq 192 ] && [ "$o2" -eq 168 ] && return 0
  [ "$o1" -eq 198 ] && [ "$o2" -ge 18 ] && [ "$o2" -le 19 ] && return 0
  [ "$o1" -eq 198 ] && [ "$o2" -eq 51 ] && [ "$o3" -eq 100 ] && return 0
  [ "$o1" -eq 203 ] && [ "$o2" -eq 0 ] && [ "$o3" -eq 113 ] && return 0
  [ "$o1" -ge 224 ] && return 0
  return 1
}

is_placeholder_secret() {
  s_lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$s_lower" in
    changeme|change_this_secret|change-this-secret|change-me|example|test|secret|placeholder|password)
      return 0
      ;;
    *changeme*|*change_this_secret*|*change-this-secret*|*test-secret*|*replace-with*|*placeholder*)
      return 0
      ;;
  esac
  return 1
}

# 1. Check .env exists and load key=value pairs safely without shell execution
if [ ! -f "$ENV_FILE" ] || [ ! -r "$ENV_FILE" ]; then
  fail ".env file not found or not readable at $ENV_FILE"
  printf 'Summary: %d PASS, %d WARN, %d FAIL\n' "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"
  exit 1
fi
pass ".env file exists ($ENV_FILE)"

load_env_file() {
  while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    line="$(printf '%s' "$raw_line" | tr -d '\r')"
    case "$line" in
      ''|\#*) continue ;;
    esac
    case "$line" in
      *=*)
        k="${line%%=*}"
        v="${line#*=}"
        k="$(printf '%s' "$k" | tr -d '[:space:]')"
        # Strip inline comment only when unquoted and preceded by space+#
        case "$v" in
          \"*\")
            v="${v#\"}"
            v="${v%\"}"
            ;;
          \'*\')
            v="${v#\'}"
            v="${v%\'}"
            ;;
          *)
            v="$(printf '%s' "$v" | sed 's/[[:space:]]#.*$//; s/^[[:space:]]*//; s/[[:space:]]*$//')"
            ;;
        esac
        case "$k" in
          TURN_*)
            export "${k}=${v}"
            ;;
        esac
        ;;
    esac
  done < "$ENV_FILE"
}

load_env_file

TURN_ENV="${TURN_ENV:-production}"
TURN_DOMAIN="${TURN_DOMAIN:-}"
TURN_REALM="${TURN_REALM:-}"
TURN_EXTERNAL_IP="${TURN_EXTERNAL_IP:-}"
TURN_CONTAINER_IP="${TURN_CONTAINER_IP:-172.30.53.10}"
TURN_ALLOW_PRIVATE_EXTERNAL_IP="${TURN_ALLOW_PRIVATE_EXTERNAL_IP:-false}"
TURN_UDP_PORT="${TURN_UDP_PORT:-3478}"
TURN_TCP_PORT="${TURN_TCP_PORT:-3478}"
TURN_TLS_PORT="${TURN_TLS_PORT:-5349}"
TURN_TLS_ENABLED="${TURN_TLS_ENABLED:-true}"
TURN_MIN_PORT="${TURN_MIN_PORT:-49160}"
TURN_MAX_PORT="${TURN_MAX_PORT:-49200}"
TURN_MAX_ALLOCATIONS="${TURN_MAX_ALLOCATIONS:-41}"
TURN_MAX_PEER_CONNECTIONS="${TURN_MAX_PEER_CONNECTIONS:-10}"
TURN_MAX_BPS="${TURN_MAX_BPS:-64000}"
TURN_BPS_CAPACITY="${TURN_BPS_CAPACITY:-0}"
TURN_LOG_LEVEL="${TURN_LOG_LEVEL:-info}"
TURN_PROMETHEUS_ENABLED="${TURN_PROMETHEUS_ENABLED:-false}"
TURN_METRICS_BIND="${TURN_METRICS_BIND:-127.0.0.1}"
TURN_EXTRA_DENIED_PEER_IPS="${TURN_EXTRA_DENIED_PEER_IPS:-}"

# 2. Validate core identity & network env
case "$TURN_ENV" in
  production|development) pass "TURN_ENV=$TURN_ENV" ;;
  *) fail "TURN_ENV must be 'production' or 'development' (got '$TURN_ENV')" ;;
esac

if is_valid_hostname "$TURN_DOMAIN"; then
  pass "TURN_DOMAIN is valid ($TURN_DOMAIN)"
else
  fail "TURN_DOMAIN is missing or invalid hostname ('$TURN_DOMAIN')"
fi

if is_valid_hostname "$TURN_REALM"; then
  pass "TURN_REALM is valid ($TURN_REALM)"
else
  fail "TURN_REALM is missing or invalid hostname ('$TURN_REALM')"
fi

if is_valid_ipv4 "$TURN_CONTAINER_IP"; then
  pass "TURN_CONTAINER_IP is valid IPv4 ($TURN_CONTAINER_IP)"
else
  fail "TURN_CONTAINER_IP must be a valid IPv4 address (got '$TURN_CONTAINER_IP')"
fi

if [ "$TURN_ENV" = "production" ] && [ "$TURN_ALLOW_PRIVATE_EXTERNAL_IP" = "true" ]; then
  fail "TURN_ALLOW_PRIVATE_EXTERNAL_IP=true is forbidden when TURN_ENV=production"
fi

if ! is_valid_ipv4 "$TURN_EXTERNAL_IP"; then
  fail "TURN_EXTERNAL_IP is missing or invalid IPv4 ('$TURN_EXTERNAL_IP')"
elif is_non_public_ipv4 "$TURN_EXTERNAL_IP"; then
  if [ "$TURN_ENV" = "development" ] && [ "$TURN_ALLOW_PRIVATE_EXTERNAL_IP" = "true" ]; then
    warn "TURN_EXTERNAL_IP ($TURN_EXTERNAL_IP) is private/non-public (allowed in development)"
  else
    fail "TURN_EXTERNAL_IP ($TURN_EXTERNAL_IP) is private/CGNAT/reserved"
  fi
else
  pass "TURN_EXTERNAL_IP is a valid public IPv4 ($TURN_EXTERNAL_IP)"
fi

# 3. Secret file check (mode 600, not world-readable, >= 32 chars, non-placeholder)
HOST_SECRET_FILE="${SECRET_FILE_OVERRIDE:-${COTURN_DIR}/secrets/turn_static_auth_secret}"
SECRET_VALUE=""
if [ -f "$HOST_SECRET_FILE" ] && [ -r "$HOST_SECRET_FILE" ]; then
  # Check permissions on Linux/POSIX (skip strict mode check only if stat unavailable)
  if command -v stat >/dev/null 2>&1; then
    perm="$(stat -c '%a' "$HOST_SECRET_FILE" 2>/dev/null || stat -f '%Lp' "$HOST_SECRET_FILE" 2>/dev/null || echo '')"
    if [ -n "$perm" ]; then
      case "$perm" in
        600|400)
          pass "Secret file permissions are restrictive ($perm)"
          ;;
        *)
          # Check if world/group readable (last two octal digits != 00)
          case "$perm" in
            *00) warn "Secret file permissions are $perm (recommend 600)" ;;
            *)
              case "$(uname -s 2>/dev/null || echo '')" in
                MINGW*|MSYS*|CYGWIN*)
                  warn "Secret file ($HOST_SECRET_FILE) reports mode $perm on Windows NTFS (enforce chmod 600 on Ubuntu)"
                  ;;
                *)
                  fail "Secret file ($HOST_SECRET_FILE) has overly permissive mode $perm (must be 600, not group/world-readable)"
                  ;;
              esac
              ;;
          esac
          ;;
      esac
    fi
  fi
  SECRET_VALUE="$(tr -d '\r\n' < "$HOST_SECRET_FILE")"
elif [ -n "${TURN_STATIC_AUTH_SECRET:-}" ]; then
  warn "Secret file missing at $HOST_SECRET_FILE; falling back to TURN_STATIC_AUTH_SECRET env var"
  SECRET_VALUE="$(printf '%s' "$TURN_STATIC_AUTH_SECRET" | tr -d '\r\n')"
else
  fail "Secret file missing or unreadable at $HOST_SECRET_FILE"
fi

if [ -n "$SECRET_VALUE" ]; then
  if [ "${#SECRET_VALUE}" -ge 32 ]; then
    pass "Static auth secret length >= 32 characters"
  else
    fail "Static auth secret must be at least 32 characters"
  fi
  if [ "$TURN_ENV" = "production" ] && is_placeholder_secret "$SECRET_VALUE"; then
    fail "Static auth secret matches a placeholder value in production"
  fi
fi

# 4. Ports & quotas
ports_ok="true"
for pname in TURN_UDP_PORT TURN_TCP_PORT TURN_TLS_PORT TURN_MIN_PORT TURN_MAX_PORT; do
  eval "pval=\$$pname"
  if ! is_valid_port "$pval"; then
    fail "$pname must be an integer 1-65535 (got '$pval')"
    ports_ok="false"
  fi
done

if [ "$ports_ok" = "true" ]; then
  if [ "$TURN_TCP_PORT" -ne "$TURN_UDP_PORT" ]; then
    fail "TURN_TCP_PORT ($TURN_TCP_PORT) != TURN_UDP_PORT ($TURN_UDP_PORT); coturn listening-port serves both UDP and TCP on one port"
  elif [ "$TURN_MIN_PORT" -ge "$TURN_MAX_PORT" ]; then
    fail "TURN_MIN_PORT ($TURN_MIN_PORT) must be less than TURN_MAX_PORT ($TURN_MAX_PORT)"
  elif [ "$TURN_UDP_PORT" -ge "$TURN_MIN_PORT" ] && [ "$TURN_UDP_PORT" -le "$TURN_MAX_PORT" ]; then
    fail "TURN_UDP_PORT ($TURN_UDP_PORT) overlaps relay range ${TURN_MIN_PORT}-${TURN_MAX_PORT}"
  elif [ "$TURN_TLS_PORT" -ge "$TURN_MIN_PORT" ] && [ "$TURN_TLS_PORT" -le "$TURN_MAX_PORT" ]; then
    fail "TURN_TLS_PORT ($TURN_TLS_PORT) overlaps relay range ${TURN_MIN_PORT}-${TURN_MAX_PORT}"
  elif [ 9641 -ge "$TURN_MIN_PORT" ] && [ 9641 -le "$TURN_MAX_PORT" ]; then
    fail "Metrics port 9641 overlaps relay range ${TURN_MIN_PORT}-${TURN_MAX_PORT}"
  else
    pass "Port configuration valid (UDP/TCP=$TURN_UDP_PORT, TLS=$TURN_TLS_PORT, relay=${TURN_MIN_PORT}-${TURN_MAX_PORT})"
  fi

  if is_uint "$TURN_MAX_ALLOCATIONS" && [ "$TURN_MAX_ALLOCATIONS" -ge 1 ]; then
    relay_count=$((TURN_MAX_PORT - TURN_MIN_PORT + 1))
    if [ "$TURN_MAX_ALLOCATIONS" -gt "$relay_count" ]; then
      warn "TURN_MAX_ALLOCATIONS ($TURN_MAX_ALLOCATIONS) > relay port count ($relay_count)"
    else
      pass "TURN_MAX_ALLOCATIONS ($TURN_MAX_ALLOCATIONS) fits within $relay_count relay ports"
    fi
  else
    fail "TURN_MAX_ALLOCATIONS must be a positive integer"
  fi
fi

# 5. Logging & Metrics exposure
case "$TURN_LOG_LEVEL" in
  info|verbose) pass "TURN_LOG_LEVEL=$TURN_LOG_LEVEL" ;;
  Verbose) fail "TURN_LOG_LEVEL=Verbose (extra verbose) is forbidden" ;;
  *) fail "TURN_LOG_LEVEL must be 'info' or 'verbose' (got '$TURN_LOG_LEVEL')" ;;
esac

case "$TURN_METRICS_BIND" in
  0.0.0.0|::|\[::\])
    fail "TURN_METRICS_BIND ($TURN_METRICS_BIND) exposes Prometheus metrics on all interfaces; use 127.0.0.1 or Tailscale IP"
    ;;
  *)
    pass "TURN_METRICS_BIND restricted to $TURN_METRICS_BIND"
    ;;
esac

# 6. TLS certificates
if [ "$TURN_ENV" = "production" ] && [ "$TURN_TLS_ENABLED" != "true" ]; then
  fail "TURN_TLS_ENABLED must be true in production"
elif [ "$TURN_TLS_ENABLED" = "true" ]; then
  HOST_CERT_DIR="${CERT_DIR_OVERRIDE:-${COTURN_DIR}/certs}"
  HOST_CERT="${HOST_CERT_DIR}/fullchain.pem"
  HOST_KEY="${HOST_CERT_DIR}/privkey.pem"
  if [ ! -f "$HOST_CERT" ] || [ ! -r "$HOST_CERT" ]; then
    fail "Certificate missing or unreadable: $HOST_CERT"
  elif [ ! -f "$HOST_KEY" ] || [ ! -r "$HOST_KEY" ]; then
    fail "Private key missing or unreadable: $HOST_KEY"
  else
    # Ensure non-root container UID 65534 can read certs (warn/fail if mode is 600 and owner != 65534)
    if command -v stat >/dev/null 2>&1; then
      key_perm="$(stat -c '%a' "$HOST_KEY" 2>/dev/null || echo '')"
      key_uid="$(stat -c '%u' "$HOST_KEY" 2>/dev/null || echo '')"
      if [ -n "$key_perm" ] && [ -n "$key_uid" ]; then
        if [ "$key_uid" != "65534" ] && [ "$key_perm" = "600" ]; then
          fail "Private key $HOST_KEY is mode 600 owned by UID $key_uid; container UID 65534 (nobody) cannot read it (run certbot-deploy-hook.sh)"
        fi
      fi
    fi

    if command -v openssl >/dev/null 2>&1; then
      if ! openssl x509 -in "$HOST_CERT" -noout -checkend 0 >/dev/null 2>&1; then
        fail "TLS certificate $HOST_CERT is expired or invalid"
      else
        if ! openssl x509 -in "$HOST_CERT" -noout -checkend 1209600 >/dev/null 2>&1; then
          warn "TLS certificate $HOST_CERT expires within 14 days"
        else
          pass "TLS certificate validity > 14 days"
        fi
      fi

      cert_pub="$(openssl x509 -in "$HOST_CERT" -pubkey -noout 2>/dev/null || true)"
      key_pub="$(openssl pkey -in "$HOST_KEY" -pubout 2>/dev/null || true)"
      if [ -z "$cert_pub" ] || [ -z "$key_pub" ] || [ "$cert_pub" != "$key_pub" ]; then
        fail "Private key $HOST_KEY does not match certificate $HOST_CERT"
      else
        pass "TLS private key matches certificate"
      fi

      if is_valid_hostname "$TURN_DOMAIN"; then
        san_text="$(openssl x509 -in "$HOST_CERT" -noout -ext subjectAltName 2>/dev/null || true)"
        if printf '%s' "$san_text" | grep -Fq "DNS:${TURN_DOMAIN}"; then
          pass "TLS certificate SAN contains DNS:${TURN_DOMAIN}"
        else
          fail "TLS certificate SAN does not contain DNS:${TURN_DOMAIN}"
        fi
      fi
    else
      warn "openssl not found on host; skipped cert expiry, key-match, and SAN checks"
    fi
  fi
else
  warn "TURN_TLS_ENABLED=false (development mode only)"
fi

# 7. Check template and rendered config for forbidden directives (without printing secrets)
TEMPLATE_FILE="${COTURN_DIR}/turnserver.conf.template"
if [ ! -f "$TEMPLATE_FILE" ]; then
  fail "Template file missing at $TEMPLATE_FILE"
else
  TMP_RENDERED="$(mktemp)"
  trap 'rm -f "$TMP_RENDERED"' EXIT INT TERM
  sed \
    -e "s/__TURN_REALM__/${TURN_REALM}/g" \
    -e "s/__TURN_DOMAIN__/${TURN_DOMAIN}/g" \
    -e "s/__TURN_STATIC_AUTH_SECRET__/REDACTED_CHECK_ONLY/g" \
    -e "s/__TURN_CONTAINER_IP__/${TURN_CONTAINER_IP}/g" \
    -e "s/__TURN_EXTERNAL_IP__/${TURN_EXTERNAL_IP}/g" \
    -e "s/__TURN_UDP_PORT__/${TURN_UDP_PORT}/g" \
    -e "s/__TURN_MIN_PORT__/${TURN_MIN_PORT}/g" \
    -e "s/__TURN_MAX_PORT__/${TURN_MAX_PORT}/g" \
    -e "s/__TURN_MAX_PEER_CONNECTIONS__/${TURN_MAX_PEER_CONNECTIONS}/g" \
    -e "s/__TURN_MAX_ALLOCATIONS__/${TURN_MAX_ALLOCATIONS}/g" \
    -e "s/__TURN_MAX_BPS__/${TURN_MAX_BPS}/g" \
    -e "s/__TURN_BPS_CAPACITY__/${TURN_BPS_CAPACITY}/g" \
    "$TEMPLATE_FILE" > "$TMP_RENDERED"

  forbidden_hit="false"
  for directive in 'allow-loopback-peers' 'denied-peer-ip=::0' 'cli-password' 'server-relay' 'prometheus-username-labels' 'userdb='; do
    if grep -Eq "^[[:space:]]*${directive}" "$TMP_RENDERED"; then
      fail "Forbidden directive present in rendered config: ${directive}"
      forbidden_hit="true"
    fi
  done
  if grep -Eq "^[[:space:]]*Verbose([[:space:]]|$)" "$TMP_RENDERED" || [ "$TURN_LOG_LEVEL" = "Verbose" ]; then
    fail "Forbidden directive present: Verbose"
    forbidden_hit="true"
  fi
  if [ "$forbidden_hit" = "false" ]; then
    pass "No forbidden directives in rendered config"
  fi
fi

# 8. Validate docker compose config
if [ "$SKIP_DOCKER_COMPOSE" = "false" ]; then
  if command -v docker >/dev/null 2>&1; then
    if (cd "$COTURN_DIR" && docker compose --env-file "$ENV_FILE" config -q >/dev/null 2>&1); then
      pass "docker compose config is valid"
    else
      fail "docker compose config failed (run: cd $COTURN_DIR && docker compose --env-file $ENV_FILE config)"
    fi
  else
    warn "docker CLI not found; skipped docker compose config check"
  fi
fi

printf 'Summary: %d PASS, %d WARN, %d FAIL\n' "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
