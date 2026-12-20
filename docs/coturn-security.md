# StrangerChatApp — Coturn Security & Network Hardening (Phase 5)

This guide covers network reachability verification, firewalling, TLS, secret lifecycle, and SSRF / open-relay defenses for self-hosting `coturn` (`4.19.2-r0-alpine`) on Ubuntu 26.04 LTS.

---

## 1. Public IPv4 vs. CGNAT Detection (Run First)

Many home broadband plans (especially Jio Fiber/AirFiber and some Airtel/ACT plans in India) place subscribers behind **Carrier-Grade NAT (CGNAT)**. A home server behind CGNAT **cannot** receive unsolicited inbound UDP/TCP traffic on ports `3478`, `5349`, or `49160–49200`.

### Check on the Ubuntu Server
```bash
# 1. Print your apparent public IPv4
curl -4 -s https://ifconfig.me ; echo

# 2. Trace the first few hops toward 1.1.1.1
traceroute -n -m 6 1.1.1.1
```
Then log in to your home router's admin UI and inspect its **WAN IPv4 address**.

- **Public IPv4 confirmed:** Router WAN IPv4 **equals** the `ifconfig.me` output AND is **not** in `100.64.0.0 – 100.127.255.255`.
- **CGNAT detected:** Router WAN IPv4 is in `100.64.0.0/10` (or `10.x`/`172.16.x`/`192.168.x`), differs from `ifconfig.me`, or `traceroute` shows multiple `100.64.x.x` / `10.x.x.x` hops after your router.

> [!CAUTION]
> If CGNAT is detected, **your home server is NOT publicly reachable for TURN**. Do not proceed with home deployment until you choose one of the alternatives below:
> 1. **Request a public/static IPv4 add-on** from your ISP (recommended if inexpensive).
> 2. **Run this identical Docker Compose stack on a small VPS** with a public IPv4 (recommended fallback — zero code changes).
> 3. **VPS + WireGuard/Tailscale DNAT forwarder to home:** adds latency and still consumes VPS egress bandwidth, so running `coturn` directly on the VPS is almost always better.
> 4. **IPv6-only TURN at home:** insufficient on its own because IPv4-only mobile/corporate clients cannot connect.

### Why Cloudflare Tunnel and Tailscale Funnel Cannot Replace Direct TURN
- **Cloudflare Tunnel (`cloudflared`)** does not expose arbitrary raw inbound UDP relay port ranges (`49160–49200`) for public WebRTC peers.
- **Tailscale Funnel** proxies HTTPS/TCP only and does not forward raw UDP TURN media.
- TURN requires direct inbound UDP (`3478` and `49160–49200`), TCP (`3478`), and TLS (`5349`).

---

## 2. Router Port Forwarding & LAN IP Reservation

1. Create a **DHCP reservation** in your router for the Ubuntu server's MAC address (e.g., `192.168.1.50`).
2. Forward **only** these ports to the server's LAN IP:

| Protocol | External Port(s) | Internal Port(s) | Purpose |
|---|---|---|---|
| `UDP` | `3478` | `3478` | STUN / TURN UDP |
| `TCP` | `3478` | `3478` | TURN TCP |
| `TCP` | `5349` | `5349` | TURNS (TLS 1.2+) |
| `UDP` | `49160–49200` | `49160–49200` | Relayed RTP/SRTP media |

- **NEVER forward `9641`** (Prometheus metrics) or `22` (SSH) to the public internet.
- **Hairpin NAT (NAT Loopback) Warning:** Testing `turn.kavlien.store` from inside the same home LAN fails on routers without hairpin NAT. Always perform external connectivity tests from **mobile data** or an external host.

---

## 3. Cloudflare DNS Configuration

In Cloudflare Dashboard → `kavlien.store` → **DNS**:
- **Type:** `A`
- **Name:** `turn` (creates `turn.kavlien.store`)
- **IPv4 address:** Your verified public IPv4
- **Proxy status:** **DNS only (grey cloud)** — Cloudflare's orange-cloud HTTP proxy does **not** carry STUN/TURN traffic.
- **TTL:** Auto
- *(Optional)* Only add an `AAAA` record if your ISP, router, Docker daemon, and `coturn` host are all explicitly configured for end-to-end IPv6.

Verify propagation:
```bash
dig +short turn.kavlien.store @1.1.1.1
# Must output your public IPv4, NOT a Cloudflare 104.x / 172.67.x proxy IP
```

---

## 4. Firewall Setup: UFW + Docker Bypass Mitigation

### UFW Rules (Host Traffic)
```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 192.168.1.0/24 to any port 22 proto tcp   # Adjust to your LAN CIDR
sudo ufw allow in on tailscale0                               # Allow Tailscale management/scraping
sudo ufw allow 3478/udp
sudo ufw allow 3478/tcp
sudo ufw allow 5349/tcp
sudo ufw allow 49160:49200/udp
sudo ufw enable
sudo ufw status verbose
```

### Critical Warning: Docker Published Ports Bypass UFW
Docker inserts `DNAT` and `FORWARD` rules into `iptables` **before** UFW's chains. Any port published in `docker-compose.yml` is reachable from the network regardless of `ufw deny` rules!

Mitigations implemented in this setup:
1. `docker-compose.yml` publishes **only** the required TURN ports (`3478`, `5349`, `49160–49200`) and binds metrics (`9641`) strictly to `127.0.0.1` (or your Tailscale IP via `TURN_METRICS_BIND`).
2. `validate-config.sh` **fails** if `TURN_METRICS_BIND` is `0.0.0.0` or `::`.
3. If you want explicit host-level filtering on the Docker bridge too, add `DOCKER-USER` rules in `/etc/ufw/after.rules` (replace `eth0` with your WAN/LAN interface):
```text
# /etc/ufw/after.rules (add before COMMIT inside *filter)
-A DOCKER-USER -i eth0 -p tcp --dport 9641 -j DROP
-A DOCKER-USER -j RETURN
```
Then reload UFW: `sudo ufw reload`.

---

## 5. TLS Certificates (Certbot + Cloudflare DNS-01)

`turns:turn.kavlien.store:5349?transport=tcp` requires a publicly trusted certificate (browsers reject self-signed certificates). Using DNS-01 avoids opening port 80 on your home router.

1. In Cloudflare → **My Profile → API Tokens → Create Token**:
   - Template: **Edit zone DNS**
   - Permissions: `Zone` → `DNS` → `Edit`
   - Zone Resources: Include → Specific zone → `kavlien.store`
2. Issue the certificate and wire the deploy hook:
```bash
sudo apt update
sudo apt install -y certbot python3-certbot-dns-cloudflare

sudo mkdir -p /root/.secrets
sudo sh -c 'umask 077 && printf "dns_cloudflare_api_token = <PASTE_TOKEN>\n" > /root/.secrets/cloudflare.ini'
sudo chmod 600 /root/.secrets/cloudflare.ini

sudo chmod +x /opt/strangerchat/infrastructure/coturn/scripts/certbot-deploy-hook.sh

sudo certbot certonly --dns-cloudflare \
  --dns-cloudflare-credentials /root/.secrets/cloudflare.ini \
  -d turn.kavlien.store --key-type ecdsa \
  --deploy-hook /opt/strangerchat/infrastructure/coturn/scripts/certbot-deploy-hook.sh

# Test automatic renewal
sudo certbot renew --dry-run
```
- **Why not mount `/etc/letsencrypt` directly?** `/etc/letsencrypt/live/` contains symlinks to `/etc/letsencrypt/archive/` with root-only permissions (`0700`/`0600`), which the non-root container (`uid=65534`) cannot read.
- `certbot-deploy-hook.sh` copies `fullchain.pem` (`0644`) and `privkey.pem` (`0600`) owned by `65534:65533` into `infrastructure/coturn/certs/` and sends `SIGUSR2` to `coturn` (verified in `coturn 4.19.2` to hot-reload TLS certs without dropping calls).

---

## 6. NTP Clock Synchronization

Ephemeral TURN REST credentials embed a Unix expiry timestamp (`<expiry>:<opaque_id>`). Clock drift on the Ubuntu host causes premature `401 Unauthorized` rejections or stale credential acceptance.

```bash
timedatectl status
# Ensure: "System clock synchronized: yes" and "NTP service: active"
sudo timedatectl set-ntp true
```

---

## 7. Secret Generation, Storage & Rotation

### Generation & Storage
```bash
cd /opt/strangerchat/infrastructure/coturn
./scripts/generate-secret.sh
# Creates 64-char hex secret at secrets/turn_static_auth_secret (mode 600) without printing it
```
Set the **exact same** value on Render as `TURN_STATIC_AUTH_SECRET`.

### Secret Rotation Procedure
`coturn` configured via `static-auth-secret` in `turnserver.conf` holds one active secret per config file (file-based static config does not accept multiple active secrets without a database/reload). With `TURN_CREDENTIAL_TTL_SEC=7200` (and frontend refresh at `TTL - 300s`), rotating the secret invalidates existing ephemeral credentials issued before the restart.

Low-downtime rotation steps (run during low-traffic hours):
1. Generate a new 64-hex secret locally: `openssl rand -hex 32` (do not overwrite the old file until step 3).
2. Update `TURN_STATIC_AUTH_SECRET` in the Render dashboard for the API service and trigger redeploy so new `/v1/calls/ice-servers` requests mint credentials with the new secret.
3. As soon as Render finishes deploying, write the new secret to `secrets/turn_static_auth_secret` (mode `600`) on the Ubuntu server and run:
   ```bash
   cd /opt/strangerchat/infrastructure/coturn
   ./scripts/validate-config.sh
   docker compose restart coturn
   ```
4. **TTL Tradeoff:** Lowering `TURN_CREDENTIAL_TTL_SEC` (e.g., to `1800`s / 30 min) shrinks the window during which stale leaked credentials remain valid, at the cost of slightly more frequent `/v1/calls/ice-servers` refreshes on long calls. Keep `>= 600`s for stability.

---

## 8. Log Hygiene

- `log-file=stdout` + `simple-log` logs to Docker's `json-file` driver (`max-size: 10m`, `max-file: 5`, max 50 MB).
- `entrypoint.sh` refuses `TURN_LOG_LEVEL=Verbose` (extra-verbose mode logs full packet payloads). Keep `TURN_LOG_LEVEL=info` in production.
- Usernames in logs follow `<expiry>:<16_hex_sha256>` — zero user IDs, emails, or IPs.

---

## 9. Open-Relay / SSRF Prevention Checklist

| Threat | Directive / Control | Coturn Version |
|---|---|---|
| Unauthenticated open relay | `lt-cred-mech` + `use-auth-secret` + `static-auth-secret` + `realm` | All |
| SSRF to LAN / Router / Tailscale / Cloud Metadata | Complete `denied-peer-ip` list (RFC1918, `127/8`, `100.64/10`, `169.254/16`, `0.0.0.0/8`, IPv6 ULA/link-local/NAT64/mapped, plus `TURN_EXTERNAL_IP`) | All |
| Loopback bypass (CVE-2020-26262) | Pinned `coturn/coturn:4.19.2-r0-alpine` (`>= 4.18.0`); never enable `allow-loopback-peers` | `>= 4.18.0` |
| TCP relay pivoting (RFC 6062) | `no-tcp-relay` (clients still connect over TCP/TLS; server only relays UDP media) | All |
| STUN reflection / amplification | `no-rfc5780` (default off in 4.19.2), `--stun-backward-compatibility` kept off | `>= 4.18.0` |
| UDP 401 amplification DoS | `unauthorized-ratelimit` + `unauthorized-ratelimit-rps=10` | `>= 4.14.0` |
| Broadcast/multicast amplification | `no-multicast-peers` | All |
| Admin takeover | CLI off by default (no `--cli`), no web-admin, no SQLite/Redis `userdb` | All |
| Single-user exhaustion (486 DoS) | `user-quota=10`, `total-quota=41`, `max-bps=64000`, `stale-nonce=600`, `max-allocate-lifetime=3600` | All |
| Container breakout | `read_only: true`, `cap_drop: [ALL]` + `cap_add: [NET_BIND_SERVICE]` (needed for `/usr/bin/turnserver` file caps under `no-new-privileges: true`), `uid=65534(nobody)`, tmpfs `/run/coturn` (`0600` conf) | Docker |
