#!/bin/sh
set -eu

log_info() {
  printf '%s [entrypoint] INFO: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1"
}

log_warn() {
  printf '%s [entrypoint] WARN: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1" >&2
}

fail() {
  printf '%s [entrypoint] ERROR: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1" >&2
  exit 1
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
  # 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8
  [ "$o1" -eq 0 ] || [ "$o1" -eq 10 ] || [ "$o1" -eq 127 ] && return 0
  # 100.64.0.0/10 (CGNAT / Tailscale)
  [ "$o1" -eq 100 ] && [ "$o2" -ge 64 ] && [ "$o2" -le 127 ] && return 0
  # 169.254.0.0/16 (link-local / cloud metadata)
  [ "$o1" -eq 169 ] && [ "$o2" -eq 254 ] && return 0
  # 172.16.0.0/12 (RFC1918 / Docker bridges)
  [ "$o1" -eq 172 ] && [ "$o2" -ge 16 ] && [ "$o2" -le 31 ] && return 0
  # 192.0.0.0/24, 192.0.2.0/24
  [ "$o1" -eq 192 ] && [ "$o2" -eq 0 ] && { [ "$o3" -eq 0 ] || [ "$o3" -eq 2 ]; } && return 0
  # 192.88.99.0/24 (6to4 relay)
  [ "$o1" -eq 192 ] && [ "$o2" -eq 88 ] && [ "$o3" -eq 99 ] && return 0
  # 192.168.0.0/16 (RFC1918)
  [ "$o1" -eq 192 ] && [ "$o2" -eq 168 ] && return 0
  # 198.18.0.0/15 (benchmarking)
  [ "$o1" -eq 198 ] && [ "$o2" -ge 18 ] && [ "$o2" -le 19 ] && return 0
  # 198.51.100.0/24 (TEST-NET-2)
  [ "$o1" -eq 198 ] && [ "$o2" -eq 51 ] && [ "$o3" -eq 100 ] && return 0
  # 203.0.113.0/24 (TEST-NET-3)
  [ "$o1" -eq 203 ] && [ "$o2" -eq 0 ] && [ "$o3" -eq 113 ] && return 0
  # 224.0.0.0/4 multicast + 240.0.0.0/4 reserved/broadcast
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

TURN_ENV="${TURN_ENV:-production}"
case "$TURN_ENV" in
  production|development) ;;
  *) fail "TURN_ENV must be 'production' or 'development' (got '$TURN_ENV')" ;;
esac

TURN_DOMAIN="${TURN_DOMAIN:-}"
TURN_REALM="${TURN_REALM:-}"
TURN_EXTERNAL_IP="${TURN_EXTERNAL_IP:-}"
TURN_CONTAINER_IP="${TURN_CONTAINER_IP:-172.30.53.10}"
TURN_ALLOW_PRIVATE_EXTERNAL_IP="${TURN_ALLOW_PRIVATE_EXTERNAL_IP:-false}"
TURN_STATIC_AUTH_SECRET_FILE="${TURN_STATIC_AUTH_SECRET_FILE:-/run/secrets/turn_static_auth_secret}"
TURN_UDP_PORT="${TURN_UDP_PORT:-3478}"
TURN_TCP_PORT="${TURN_TCP_PORT:-3478}"
TURN_TLS_PORT="${TURN_TLS_PORT:-5349}"
TURN_TLS_ENABLED="${TURN_TLS_ENABLED:-true}"
TURN_MIN_PORT="${TURN_MIN_PORT:-49160}"
TURN_MAX_PORT="${TURN_MAX_PORT:-49200}"
TURN_CERT_PATH="${TURN_CERT_PATH:-/etc/coturn/certs/fullchain.pem}"
TURN_KEY_PATH="${TURN_KEY_PATH:-/etc/coturn/certs/privkey.pem}"
TURN_MAX_ALLOCATIONS="${TURN_MAX_ALLOCATIONS:-41}"
TURN_MAX_PEER_CONNECTIONS="${TURN_MAX_PEER_CONNECTIONS:-10}"
TURN_MAX_BPS="${TURN_MAX_BPS:-64000}"
TURN_BPS_CAPACITY="${TURN_BPS_CAPACITY:-0}"
TURN_LOG_LEVEL="${TURN_LOG_LEVEL:-info}"
TURN_PROMETHEUS_ENABLED="${TURN_PROMETHEUS_ENABLED:-false}"
TURN_EXTRA_DENIED_PEER_IPS="${TURN_EXTRA_DENIED_PEER_IPS:-}"

is_valid_hostname "$TURN_DOMAIN" || fail "TURN_DOMAIN is missing or invalid hostname"
is_valid_hostname "$TURN_REALM" || fail "TURN_REALM is missing or invalid hostname"
is_valid_ipv4 "$TURN_CONTAINER_IP" || fail "TURN_CONTAINER_IP must be a valid IPv4 address"
is_valid_ipv4 "$TURN_EXTERNAL_IP" || fail "TURN_EXTERNAL_IP must be a valid IPv4 address (e.g. your public IPv4)"

if [ "$TURN_ENV" = "production" ] && [ "$TURN_ALLOW_PRIVATE_EXTERNAL_IP" = "true" ]; then
  fail "TURN_ALLOW_PRIVATE_EXTERNAL_IP=true is forbidden when TURN_ENV=production"
fi

if is_non_public_ipv4 "$TURN_EXTERNAL_IP"; then
  if [ "$TURN_ALLOW_PRIVATE_EXTERNAL_IP" = "true" ]; then
    log_warn "TURN_EXTERNAL_IP ($TURN_EXTERNAL_IP) is non-public; allowed only because TURN_ENV=development and TURN_ALLOW_PRIVATE_EXTERNAL_IP=true"
  else
    fail "TURN_EXTERNAL_IP ($TURN_EXTERNAL_IP) is private/CGNAT/reserved. Set your real public IPv4 (or use TURN_ENV=development with TURN_ALLOW_PRIVATE_EXTERNAL_IP=true for local testing)."
  fi
fi

# Secret loading (prefer Docker secret file; never print secret value)
SECRET_VALUE=""
if [ -n "$TURN_STATIC_AUTH_SECRET_FILE" ] && [ -f "$TURN_STATIC_AUTH_SECRET_FILE" ]; then
  [ -r "$TURN_STATIC_AUTH_SECRET_FILE" ] || fail "TURN_STATIC_AUTH_SECRET_FILE ($TURN_STATIC_AUTH_SECRET_FILE) is not readable by uid $(id -u)"
  SECRET_VALUE="$(tr -d '\r\n' < "$TURN_STATIC_AUTH_SECRET_FILE")"
elif [ -n "${TURN_STATIC_AUTH_SECRET:-}" ]; then
  log_warn "Reading secret from TURN_STATIC_AUTH_SECRET env var; prefer TURN_STATIC_AUTH_SECRET_FILE (/run/secrets/turn_static_auth_secret) so the secret is not visible in docker inspect."
  SECRET_VALUE="$(printf '%s' "$TURN_STATIC_AUTH_SECRET" | tr -d '\r\n')"
else
  fail "Missing TURN static auth secret: provide readable TURN_STATIC_AUTH_SECRET_FILE ($TURN_STATIC_AUTH_SECRET_FILE) or TURN_STATIC_AUTH_SECRET"
fi

[ "${#SECRET_VALUE}" -ge 32 ] || fail "TURN static auth secret must be at least 32 characters"
if [ "$TURN_ENV" = "production" ] && is_placeholder_secret "$SECRET_VALUE"; then
  fail "TURN static auth secret matches a known placeholder value; generate a fresh secret with scripts/generate-secret.sh"
fi

# Ports validation
is_valid_port "$TURN_UDP_PORT" || fail "TURN_UDP_PORT must be an integer between 1 and 65535"
is_valid_port "$TURN_TCP_PORT" || fail "TURN_TCP_PORT must be an integer between 1 and 65535"
[ "$TURN_TCP_PORT" -eq "$TURN_UDP_PORT" ] || fail "TURN_TCP_PORT ($TURN_TCP_PORT) must equal TURN_UDP_PORT ($TURN_UDP_PORT) because coturn's listening-port serves both UDP and TCP on one port"
is_valid_port "$TURN_TLS_PORT" || fail "TURN_TLS_PORT must be an integer between 1 and 65535"
is_valid_port "$TURN_MIN_PORT" || fail "TURN_MIN_PORT must be an integer between 1 and 65535"
is_valid_port "$TURN_MAX_PORT" || fail "TURN_MAX_PORT must be an integer between 1 and 65535"
[ "$TURN_MIN_PORT" -lt "$TURN_MAX_PORT" ] || fail "TURN_MIN_PORT ($TURN_MIN_PORT) must be less than TURN_MAX_PORT ($TURN_MAX_PORT)"

if [ "$TURN_UDP_PORT" -ge "$TURN_MIN_PORT" ] && [ "$TURN_UDP_PORT" -le "$TURN_MAX_PORT" ]; then
  fail "TURN_UDP_PORT ($TURN_UDP_PORT) overlaps relay port range ${TURN_MIN_PORT}-${TURN_MAX_PORT}"
fi
if [ "$TURN_TLS_PORT" -ge "$TURN_MIN_PORT" ] && [ "$TURN_TLS_PORT" -le "$TURN_MAX_PORT" ]; then
  fail "TURN_TLS_PORT ($TURN_TLS_PORT) overlaps relay port range ${TURN_MIN_PORT}-${TURN_MAX_PORT}"
fi
if [ 9641 -ge "$TURN_MIN_PORT" ] && [ 9641 -le "$TURN_MAX_PORT" ]; then
  fail "Prometheus port 9641 overlaps relay port range ${TURN_MIN_PORT}-${TURN_MAX_PORT}"
fi

# Quotas & bandwidth validation
is_uint "$TURN_MAX_ALLOCATIONS" && [ "$TURN_MAX_ALLOCATIONS" -ge 1 ] || fail "TURN_MAX_ALLOCATIONS must be a positive integer"
is_uint "$TURN_MAX_PEER_CONNECTIONS" && [ "$TURN_MAX_PEER_CONNECTIONS" -ge 1 ] || fail "TURN_MAX_PEER_CONNECTIONS must be a positive integer"
is_uint "$TURN_MAX_BPS" || fail "TURN_MAX_BPS must be a non-negative integer"
is_uint "$TURN_BPS_CAPACITY" || fail "TURN_BPS_CAPACITY must be a non-negative integer"

RELAY_PORT_COUNT=$((TURN_MAX_PORT - TURN_MIN_PORT + 1))
if [ "$TURN_MAX_ALLOCATIONS" -gt "$RELAY_PORT_COUNT" ]; then
  log_warn "TURN_MAX_ALLOCATIONS ($TURN_MAX_ALLOCATIONS) exceeds relay port count ($RELAY_PORT_COUNT); allocations above $RELAY_PORT_COUNT will fail on port exhaustion."
fi

# TLS validation
case "$TURN_TLS_ENABLED" in
  true|false) ;;
  *) fail "TURN_TLS_ENABLED must be 'true' or 'false'" ;;
esac
if [ "$TURN_ENV" = "production" ] && [ "$TURN_TLS_ENABLED" != "true" ]; then
  fail "TURN_TLS_ENABLED=false is forbidden when TURN_ENV=production"
fi

if [ "$TURN_TLS_ENABLED" = "true" ]; then
  [ -r "$TURN_CERT_PATH" ] || fail "TURN_CERT_PATH ($TURN_CERT_PATH) does not exist or is not readable"
  [ -r "$TURN_KEY_PATH" ] || fail "TURN_KEY_PATH ($TURN_KEY_PATH) does not exist or is not readable"
  if command -v openssl >/dev/null 2>&1; then
    openssl x509 -in "$TURN_CERT_PATH" -noout -checkend 0 >/dev/null 2>&1 || fail "TLS certificate at TURN_CERT_PATH ($TURN_CERT_PATH) is expired or invalid"
    cert_pub="$(openssl x509 -in "$TURN_CERT_PATH" -pubkey -noout 2>/dev/null || true)"
    key_pub="$(openssl pkey -in "$TURN_KEY_PATH" -pubout 2>/dev/null || true)"
    if [ -n "$cert_pub" ] && [ -n "$key_pub" ] && [ "$cert_pub" != "$key_pub" ]; then
      fail "TURN_KEY_PATH ($TURN_KEY_PATH) does not match TURN_CERT_PATH ($TURN_CERT_PATH)"
    fi
  fi
  TLS_LISTENER_BLOCK="tls-listening-port=${TURN_TLS_PORT}
cert=${TURN_CERT_PATH}
pkey=${TURN_KEY_PATH}
cipher-list=\"ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256\""
else
  log_warn "TURN_TLS_ENABLED=false (development mode); disabling TLS listener on port $TURN_TLS_PORT"
  TLS_LISTENER_BLOCK="no-tls"
fi

# Log level validation (never allow extra-verbose 'Verbose')
case "$TURN_LOG_LEVEL" in
  info) VERBOSE_LINE="" ;;
  verbose) VERBOSE_LINE="verbose" ;;
  Verbose) fail "TURN_LOG_LEVEL=Verbose (extra verbose) is forbidden" ;;
  *) fail "TURN_LOG_LEVEL must be 'info' or 'verbose' (got '$TURN_LOG_LEVEL')" ;;
esac

# Prometheus validation
case "$TURN_PROMETHEUS_ENABLED" in
  true)
    PROMETHEUS_BLOCK="prometheus
prometheus-port=9641"
    ;;
  false)
    PROMETHEUS_BLOCK="# prometheus disabled"
    ;;
  *) fail "TURN_PROMETHEUS_ENABLED must be 'true' or 'false'" ;;
esac

# Extra denied peer IPs
EXTRA_DENIED_PEER_IPS_BLOCK=""
if [ -n "$TURN_EXTRA_DENIED_PEER_IPS" ]; then
  OLD_IFS="$IFS"
  IFS=,
  for entry in $TURN_EXTRA_DENIED_PEER_IPS; do
    trimmed="$(printf '%s' "$entry" | tr -d '[:space:]')"
    [ -n "$trimmed" ] || continue
    printf '%s\n' "$trimmed" | grep -Eq '^[0-9a-fA-F:./-]+$' || fail "Invalid entry in TURN_EXTRA_DENIED_PEER_IPS: '$trimmed'"
    if [ -z "$EXTRA_DENIED_PEER_IPS_BLOCK" ]; then
      EXTRA_DENIED_PEER_IPS_BLOCK="denied-peer-ip=${trimmed}"
    else
      EXTRA_DENIED_PEER_IPS_BLOCK="${EXTRA_DENIED_PEER_IPS_BLOCK}
denied-peer-ip=${trimmed}"
    fi
  done
  IFS="$OLD_IFS"
fi

# Render config into tmpfs (/run/coturn/turnserver.conf) with mode 0600
TEMPLATE_PATH="${TURN_CONF_TEMPLATE:-/etc/coturn/turnserver.conf.template}"
CONF_PATH="/run/coturn/turnserver.conf"
[ -r "$TEMPLATE_PATH" ] || fail "Template file not found at $TEMPLATE_PATH"

mkdir -p /run/coturn
chmod 0700 /run/coturn 2>/dev/null || true

export TURN_REALM TURN_DOMAIN TURN_CONTAINER_IP TURN_EXTERNAL_IP
export TURN_UDP_PORT TURN_MIN_PORT TURN_MAX_PORT
export TURN_MAX_PEER_CONNECTIONS TURN_MAX_ALLOCATIONS TURN_MAX_BPS TURN_BPS_CAPACITY
export SECRET_VALUE TLS_LISTENER_BLOCK EXTRA_DENIED_PEER_IPS_BLOCK VERBOSE_LINE PROMETHEUS_BLOCK

umask 077
awk '
function replace_literal(str, token, val,    pos, out) {
  out = ""
  while ((pos = index(str, token)) > 0) {
    out = out substr(str, 1, pos - 1) val
    str = substr(str, pos + length(token))
  }
  return out str
}
{
  line = $0
  line = replace_literal(line, "__TURN_REALM__", ENVIRON["TURN_REALM"])
  line = replace_literal(line, "__TURN_DOMAIN__", ENVIRON["TURN_DOMAIN"])
  line = replace_literal(line, "__TURN_STATIC_AUTH_SECRET__", ENVIRON["SECRET_VALUE"])
  line = replace_literal(line, "__TURN_CONTAINER_IP__", ENVIRON["TURN_CONTAINER_IP"])
  line = replace_literal(line, "__TURN_EXTERNAL_IP__", ENVIRON["TURN_EXTERNAL_IP"])
  line = replace_literal(line, "__TURN_UDP_PORT__", ENVIRON["TURN_UDP_PORT"])
  line = replace_literal(line, "__TLS_LISTENER_BLOCK__", ENVIRON["TLS_LISTENER_BLOCK"])
  line = replace_literal(line, "__TURN_MIN_PORT__", ENVIRON["TURN_MIN_PORT"])
  line = replace_literal(line, "__TURN_MAX_PORT__", ENVIRON["TURN_MAX_PORT"])
  line = replace_literal(line, "__TURN_MAX_PEER_CONNECTIONS__", ENVIRON["TURN_MAX_PEER_CONNECTIONS"])
  line = replace_literal(line, "__TURN_MAX_ALLOCATIONS__", ENVIRON["TURN_MAX_ALLOCATIONS"])
  line = replace_literal(line, "__TURN_MAX_BPS__", ENVIRON["TURN_MAX_BPS"])
  line = replace_literal(line, "__TURN_BPS_CAPACITY__", ENVIRON["TURN_BPS_CAPACITY"])
  line = replace_literal(line, "__EXTRA_DENIED_PEER_IPS_BLOCK__", ENVIRON["EXTRA_DENIED_PEER_IPS_BLOCK"])
  line = replace_literal(line, "__VERBOSE_LINE__", ENVIRON["VERBOSE_LINE"])
  line = replace_literal(line, "__PROMETHEUS_BLOCK__", ENVIRON["PROMETHEUS_BLOCK"])
  print line
}
' "$TEMPLATE_PATH" > "$CONF_PATH"

chmod 0600 "$CONF_PATH"
unset SECRET_VALUE TURN_STATIC_AUTH_SECRET

log_info "Starting coturn (env=${TURN_ENV}, domain=${TURN_DOMAIN}, tls=${TURN_TLS_ENABLED}, prometheus=${TURN_PROMETHEUS_ENABLED}, ports=${TURN_MIN_PORT}-${TURN_MAX_PORT})"
exec turnserver -c "$CONF_PATH"
