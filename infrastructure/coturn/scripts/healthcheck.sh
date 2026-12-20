#!/bin/sh
set -eu

PORT="${TURN_UDP_PORT:-3478}"
TARGET_IP="${TURN_CONTAINER_IP:-127.0.0.1}"

if command -v turnutils_stunclient >/dev/null 2>&1; then
  if ! turnutils_stunclient -p "$PORT" "$TARGET_IP" >/dev/null 2>&1; then
    echo "UNHEALTHY: STUN binding check failed against ${TARGET_IP}:${PORT}" >&2
    exit 1
  fi
else
  echo "UNHEALTHY: turnutils_stunclient not found in container" >&2
  exit 1
fi

if [ "${TURN_PROMETHEUS_ENABLED:-false}" = "true" ]; then
  if command -v wget >/dev/null 2>&1; then
    if ! wget -qO- "http://127.0.0.1:9641/" >/dev/null 2>&1; then
      echo "UNHEALTHY: Prometheus health endpoint http://127.0.0.1:9641/ unreachable" >&2
      exit 1
    fi
  fi
fi

exit 0
