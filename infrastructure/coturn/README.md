# Coturn Infrastructure (`infrastructure/coturn`)

Self-hosted TURN/STUN media relay for **StrangerChatApp** (`turn.kavlien.store`).

## Pinned Base Image & Verified Capabilities

- **Image:** `coturn/coturn:4.19.2-r0-alpine@sha256:974824bdefa8759b7aa4508daf5066fdd9f5411e925055b6132fb2904aecca01`
- **Minimum required version:** `4.18.0` (CVE-2020-26262 and older bypasses fixed; `no-dtls` removed in 4.18.0; `unauthorized-ratelimit` available since 4.14.0).
- **Verified inside `4.19.2-r0-alpine`:**
  - Container user/UID: `uid=65534(nobody) gid=65533(nogroup)`
  - Shells: `/bin/sh` (ash), `/bin/bash`
  - Binaries present: `/usr/bin/turnserver`, `/usr/bin/turnutils_uclient`, `/usr/bin/turnutils_stunclient`, `/usr/bin/turnadmin`, `/usr/bin/wget`, `/usr/bin/nc`
  - `openssl` is not installed in the `-alpine` image; certificate expiry/SAN/key-match checks run on the host via `scripts/validate-config.sh` (and in `entrypoint.sh` if `openssl` is present).
  - Built-in Prometheus exporter (`--prometheus`, `--prometheus-port 9641`, `/metrics`, `/` health endpoint) starts cleanly (`INFO prometheus collector started successfully`).
  - `SIGUSR2` triggers live TLS certificate & key reload (`INFO Reloading TLS certificates and keys`).
  - **Version-specific directive notes (`4.19.2`):**
    - `no-cli` emits `ERROR no-cli option is deprecated, see --cli`. CLI is disabled by default (`5766` closed unless `--cli` is passed), so `no-cli` is omitted.
    - `no-stun-backward-compatibility` does not exist in `4.19.2` (`WARNING Bad configuration format`); `--stun-backward-compatibility` is off by default, so it is omitted.
    - `no-dtls` was removed in `4.18.0`; DTLS is opt-in (`--dtls`), so it is omitted.
    - TLS 1.0/1.1 are disabled by default since `4.7.0`.
  - **Linux capabilities note:** The official image sets `cap_net_bind_service` file capabilities on `/usr/bin/turnserver`. When `no-new-privileges: true` and `cap_drop: [ALL]` are enabled in `docker-compose.yml`, `cap_add: [NET_BIND_SERVICE]` is required so `execve` does not fail with `Operation not permitted` (while keeping all other capabilities dropped and running as `uid=65534(nobody)`).

## Quick Local Dev Start

```sh
cd infrastructure/coturn
cp .env.example .env
# Edit .env for local dev: TURN_ENV=development, TURN_EXTERNAL_IP=127.0.0.1,
# TURN_ALLOW_PRIVATE_EXTERNAL_IP=true, TURN_PROMETHEUS_ENABLED=true
cp docker-compose.override.example.yml docker-compose.override.yml
./scripts/generate-secret.sh
./scripts/generate-dev-certs.sh
./scripts/validate-config.sh
docker compose up -d --build
docker compose ps
```

See `docs/coturn-deployment.md` for full production instructions.
