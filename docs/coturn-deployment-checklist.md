# StrangerChatApp — Coturn Production Deployment Checklist & Readiness Report (Phase 8)

## 1. Pre-Flight Checklist (Ubuntu 26.04 LTS Server)

Run and verify every item in order before enabling `TURN_PROVIDER=coturn` in production:

- [ ] **CGNAT Check (`D1`):** `curl -4 -s https://ifconfig.me` matches your router's WAN IPv4 and is NOT in `100.64.0.0/10` (`traceroute -n -m 6 1.1.1.1` shows no carrier-grade NAT hops).
- [ ] **LAN IP & NTP (`D2`):** Router DHCP reservation configured for server MAC; `timedatectl status` reports `System clock synchronized: yes`.
- [ ] **Cloudflare DNS (`D3`):** `A` record `turn.kavlien.store` → public IPv4, **DNS only (grey cloud)**; `dig +short turn.kavlien.store @1.1.1.1` returns your public IPv4.
- [ ] **Router Port Forwarding (`D4`):** Forwarded `3478/udp`, `3478/tcp`, `5349/tcp`, `49160–49200/udp` → server LAN IP. Port `9641` and `22` are NOT forwarded.
- [ ] **UFW & Docker Firewall (`D5`):** UFW enabled allowing LAN SSH, `tailscale0`, and TURN ports; `TURN_METRICS_BIND` is `127.0.0.1` or Tailscale IP (never `0.0.0.0`).
- [ ] **TLS Certificate (`D6`):** Issued via `certbot --dns-cloudflare` for `turn.kavlien.store` with `--deploy-hook /opt/strangerchat/infrastructure/coturn/scripts/certbot-deploy-hook.sh`; `sudo certbot renew --dry-run` passes; `certs/fullchain.pem` (`0644`) & `certs/privkey.pem` (`0600`) owned by `65534:65533`.
- [ ] **Secret (`D7`):** Generated via `./scripts/generate-secret.sh` (`secrets/turn_static_auth_secret`, mode `600`, 64 hex chars); exact same secret pasted into Render `TURN_STATIC_AUTH_SECRET`.
- [ ] **Config Validation (`D8`):** `./scripts/validate-config.sh` passes with **0 FAIL**.
- [ ] **Container Healthy (`D8`):** `docker compose build --pull && docker compose up -d`; `docker compose ps` shows `healthy`; `docker compose logs` shows no errors and no secret.
- [ ] **Render Integration (`D9`):** Render env vars set (`TURN_PROVIDER=coturn`, `TURN_URLS`, `TURN_STATIC_AUTH_SECRET`, `TURN_CREDENTIAL_TTL_SEC=7200`), redeployed, `/v1/flags/public` returns `voiceCallsEnabled: true`.
- [ ] **External Tests 1–13 (`D10`):** Completed from mobile data (see [coturn-testing.md](file:///d:/projects/Turn_server/docs/coturn-testing.md)), including Trickle ICE `relay` candidates for UDP/TCP/TLS, `401` on bad/expired credentials, `403` on private peer IP, and a real Wi-Fi ↔ mobile data voice call verified in `chrome://webrtc-internals`.

---

## 2. Exact Render Backend Environment Variables

Set these on the **StrangerChatApp API** service on Render:

```env
TURN_PROVIDER=coturn
TURN_URLS=turn:turn.kavlien.store:3478?transport=udp,turn:turn.kavlien.store:3478?transport=tcp,turns:turn.kavlien.store:5349?transport=tcp
TURN_STATIC_AUTH_SECRET=<exact-contents-of-secrets/turn_static_auth_secret>
TURN_CREDENTIAL_TTL_SEC=7200
```

---

## 3. Known Limitations

1. **Concurrent Call Capacity:** `41` UDP relay ports (`49160–49200`) support **~20 concurrent fully-relayed voice calls** (because `stranger_talk` uses `iceTransportPolicy: 'relay'`, every call consumes 2 ports).
2. **Upload Bandwidth:** Every relayed call traverses the home server in both directions (`~120 kbit/s` upload + `~120 kbit/s` download per call). ISP upload speed is the hard ceiling; tune `TURN_BPS_CAPACITY` accordingly.
3. **Dynamic Public IP:** If your ISP changes your public IPv4, both Cloudflare DNS and `TURN_EXTERNAL_IP` must update (use optional `scripts/update-public-ip.sh` on a systemd timer).
4. **Hairpin NAT:** Testing `turn.kavlien.store` from inside the same home LAN fails on routers without NAT loopback; always test externally via mobile data.
5. **Single Secret Rotation Window:** `coturn` uses a single `static-auth-secret` in `turnserver.conf`. Rotating the secret requires updating Render first and restarting `coturn` promptly; sessions holding old credentials fail on their next ICE refresh.

---

## 4. NOT READY If...

Do **NOT** cut over production traffic if **any** of the following are true:
- CGNAT is detected on your home broadband line (`100.64.0.0/10` or router WAN IP != `ifconfig.me`).
- You do not have a reachable public IPv4 address.
- Cloudflare `turn.kavlien.store` has orange-cloud proxying enabled.
- TLS certificate is self-signed, expired, missing SAN `turn.kavlien.store`, or unreadable by UID `65534`.
- `./scripts/validate-config.sh` reports any `FAIL`.
- Any of the 13 external tests in [coturn-testing.md](file:///d:/projects/Turn_server/docs/coturn-testing.md) fail (especially Trickle ICE `relay` gathering, `403` private-IP refusal, or cross-network audio).

---

## 5. Rollback Plan

If production voice calls fail after cutover:
1. **Immediate Backend Rollback (Render):**
   - Switch `TURN_PROVIDER` back to `cloudflare` (or `none`), OR toggle `voiceCallsEnabled: false` in the StrangerChatApp admin flags console.
   - Trigger/wait for Render config apply (~1–2 min); `/v1/flags/public` immediately hides/re-routes voice calls without touching the home server.
2. **Home Server Teardown:**
   ```bash
   cd /opt/strangerchat/infrastructure/coturn
   docker compose down
   ```
