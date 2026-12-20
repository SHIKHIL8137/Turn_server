# StrangerChatApp — Coturn Deployment & Operations Guide (Phase 6)

Target host: Ubuntu 26.04 LTS (Docker Engine + Docker Compose v2 `docker compose`).

---

## 1. Local Development (Dev Profile)

Run locally on any developer machine without a public IPv4 or Let's Encrypt certificate:

```bash
cd infrastructure/coturn
cp .env.example .env
# Set dev values in .env so validate-config.sh validates the dev profile:
#   TURN_ENV=development
#   TURN_EXTERNAL_IP=127.0.0.1
#   TURN_ALLOW_PRIVATE_EXTERNAL_IP=true
#   TURN_PROMETHEUS_ENABLED=true
cp docker-compose.override.example.yml docker-compose.override.yml
./scripts/generate-secret.sh
./scripts/generate-dev-certs.sh
./scripts/validate-config.sh
docker compose up -d --build
docker compose ps
```

Stop and clean up local dev artifacts when done:
```bash
docker compose down -v
```

---

## 2. Production Environment Configuration

On the Ubuntu server, clone the repository to `/opt/strangerchat`:
```bash
sudo mkdir -p /opt/strangerchat
sudo chown "$USER:$USER" /opt/strangerchat
git clone <YOUR_TURN_SERVER_REPO_URL> /opt/strangerchat
cd /opt/strangerchat/infrastructure/coturn

cp .env.example .env
./scripts/generate-secret.sh
```

Edit `.env` (`nano .env`) and set at minimum:
- `TURN_ENV=production`
- `TURN_DOMAIN=turn.kavlien.store`
- `TURN_REALM=turn.kavlien.store`
- `TURN_EXTERNAL_IP=<YOUR_VERIFIED_PUBLIC_IPV4>`
- `TURN_TLS_ENABLED=true`
- `TURN_BPS_CAPACITY=<80_PERCENT_OF_UPLOAD_BYTES_PER_SEC>` (e.g. `5000000` for 50 Mbit/s upload; `0` = unlimited)
- `TURN_PROMETHEUS_ENABLED=true` (optional; binds strictly to `TURN_METRICS_BIND=127.0.0.1` or your Tailscale IP)

---

## 3. DNS Configuration

Configure `turn.kavlien.store` as a **DNS-only (grey cloud)** `A` record pointing to your public IPv4 in Cloudflare (see [coturn-security.md](file:///d:/projects/Turn_server/docs/coturn-security.md#L48-L62)).

```bash
dig +short turn.kavlien.store @1.1.1.1
```

---

## 4. Router Port Forwarding

Forward `3478/udp`, `3478/tcp`, `5349/tcp`, and `49160-49200/udp` to your server's DHCP-reserved LAN IP. Never forward `9641`.

---

## 5. Firewall Setup (UFW + `DOCKER-USER`)

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 192.168.1.0/24 to any port 22 proto tcp
sudo ufw allow in on tailscale0
sudo ufw allow 3478/udp
sudo ufw allow 3478/tcp
sudo ufw allow 5349/tcp
sudo ufw allow 49160:49200/udp
sudo ufw enable
```
Remember Docker published ports bypass UFW; ensure `TURN_METRICS_BIND` is `127.0.0.1` or Tailscale IP (and optionally add the `DOCKER-USER` drop rule in `/etc/ufw/after.rules`).

---

## 6. TLS Certificates (Issue + Renew + Hook)

```bash
sudo apt update && sudo apt install -y certbot python3-certbot-dns-cloudflare
sudo mkdir -p /root/.secrets
sudo sh -c 'umask 077 && printf "dns_cloudflare_api_token = <CLOUDFLARE_DNS_EDIT_TOKEN>\n" > /root/.secrets/cloudflare.ini'
sudo chmod 600 /root/.secrets/cloudflare.ini
sudo chmod +x /opt/strangerchat/infrastructure/coturn/scripts/certbot-deploy-hook.sh

sudo certbot certonly --dns-cloudflare \
  --dns-cloudflare-credentials /root/.secrets/cloudflare.ini \
  -d turn.kavlien.store --key-type ecdsa \
  --deploy-hook /opt/strangerchat/infrastructure/coturn/scripts/certbot-deploy-hook.sh

sudo certbot renew --dry-run
```

---

## 7. Docker Deployment

```bash
cd /opt/strangerchat/infrastructure/coturn
./scripts/validate-config.sh
docker compose build --pull
docker compose up -d
docker compose ps
docker compose logs --tail=100 coturn
```
Wait ~15–30s and confirm `docker compose ps` reports `healthy`.

---

## 8. Render Backend Integration

In the Render dashboard for the **StrangerChatApp API** service, set:
```env
TURN_PROVIDER=coturn
TURN_URLS=turn:turn.kavlien.store:3478?transport=udp,turn:turn.kavlien.store:3478?transport=tcp,turns:turn.kavlien.store:5349?transport=tcp
TURN_STATIC_AUTH_SECRET=<EXACT_CONTENTS_OF_secrets/turn_static_auth_secret>
TURN_CREDENTIAL_TTL_SEC=7200
```
Trigger a redeploy on Render, then verify the public feature flag:
```bash
curl -s https://stranger-talk.onrender.com/v1/flags/public | jq '.voiceCallsEnabled'
# Expected: true (assuming voiceCallsEnabled admin flag is enabled)
```

---

## 9. Health Checks & Monitoring

```bash
# Container status (should be healthy)
docker compose ps

# Manual STUN + Prometheus check inside container
docker compose exec coturn /usr/local/bin/healthcheck.sh

# Local Prometheus metrics (if TURN_PROMETHEUS_ENABLED=true)
curl -fsS http://127.0.0.1:9641/
curl -fsS http://127.0.0.1:9641/metrics | head -n 30

# CPU & Memory usage
docker stats --no-stream coturn
```
See `infrastructure/coturn/monitoring/prometheus/coturn-exporter.yml` to scrape from your homelab Prometheus.

---

## 10. Optional Dynamic Public IP Updater

If your ISP assigns a dynamic public IPv4 (not CGNAT), create `/root/.secrets/cloudflare-ddns.env`:
```env
CF_API_TOKEN=<CLOUDFLARE_DNS_EDIT_TOKEN>
CF_ZONE_ID=<KAVLIEN_STORE_ZONE_ID>
CF_RECORD_NAME=turn.kavlien.store
```
`chmod 600 /root/.secrets/cloudflare-ddns.env`, and schedule `/opt/strangerchat/infrastructure/coturn/scripts/update-public-ip.sh` every 5 minutes via a systemd timer.

---

## 11. Troubleshooting

See [coturn-troubleshooting.md](file:///d:/projects/Turn_server/docs/coturn-troubleshooting.md).

---

## 12. Backup & Secret Rotation

- **Back up** (encrypted offline/offsite):
  - `infrastructure/coturn/.env`
  - `infrastructure/coturn/secrets/turn_static_auth_secret`
  - `/etc/letsencrypt/` and `/root/.secrets/cloudflare.ini`
- **Do NOT back up** Docker container logs or tmpfs `/run/coturn`.
- Follow the low-downtime rotation steps in [coturn-security.md](file:///d:/projects/Turn_server/docs/coturn-security.md#L152-L166).

---

## 13. Updating `coturn` Safely

1. Read the release notes at `https://github.com/coturn/coturn/releases` for breaking directive changes.
2. Look up the new tag and SHA-256 digest on Docker Hub and update `FROM` in `infrastructure/coturn/Dockerfile`.
3. Test locally or validate config:
   ```bash
   cd /opt/strangerchat/infrastructure/coturn
   ./scripts/validate-config.sh
   docker compose build --pull
   docker compose up -d
   docker compose ps
   docker compose logs --tail=100 coturn
   ```
4. **Rollback:** Restore the previous `FROM coturn/coturn:<prev-tag>@sha256:<prev-digest>` in `Dockerfile` (or `git checkout HEAD~1 -- infrastructure/coturn/Dockerfile`) and run `docker compose build && docker compose up -d`.
