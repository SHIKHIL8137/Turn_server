# StrangerChatApp — Self-Hosted Coturn Architecture (Phase 2)

## 1. End-to-End Request & Media Flow

StrangerChatApp runs its API and WebSocket gateway on Render (`https://stranger-talk.onrender.com`), its frontend on Vercel (`https://heymingly.online`), and its self-hosted TURN/STUN media relay (`coturn`) on the home Ubuntu 26.04 LTS server (`turn.kavlien.store`).

```mermaid
flowchart LR
    BrowserA["Browser A (Peer 1)"] -->|"1. GET /v1/flags/public\n2. GET /v1/calls/ice-servers"| RenderAPI["Render Backend API\n(Node.js + TypeScript)"]
    BrowserB["Browser B (Peer 2)"] -->|"1. GET /v1/flags/public\n2. GET /v1/calls/ice-servers"| RenderAPI
    RenderAPI -.->|"No network connection needed!\nShared TURN_STATIC_AUTH_SECRET\n(HMAC-SHA1 local computation)"| Coturn

    BrowserA <-->|"3. SDP Offer/Answer + ICE via Render WS Gateway"| RenderAPI
    BrowserA <-->|"4. STUN/TURN Allocate & Relay\nUDP/TCP 3478, TLS 5349, UDP 49160-49200"| Router["Home Router\n(Port Forward -> LAN IP)"]
    BrowserB <-->|"4. STUN/TURN Allocate & Relay"| Router
    Router <-->|"5. Host LAN -> Docker DNAT"| Coturn["coturn Container\n172.30.53.10\n(coturn/coturn:4.19.2-r0-alpine)"]
```

### Key Architectural Properties
- **Zero Render-to-Home Control Plane Path:** Render never connects to `turn.kavlien.store` to mint credentials. Both Render and `coturn` hold the same `TURN_STATIC_AUTH_SECRET`, and Render computes short-lived TURN REST credentials (`username = "<unix_expiry>:<opaque_id>"`, `credential = Base64(HMAC-SHA1(secret, username))`) locally.
- **Privacy & Relay-Only Policy (`iceTransportPolicy: 'relay'`):** In production, `stranger_talk` forces `iceTransportPolicy: 'relay'` so peers never leak their home/mobile IP addresses to each other via host or `srflx` candidates.
- **Cache-Control:** `/v1/calls/ice-servers` returns `Cache-Control: no-store`. The frontend caches credentials in memory and automatically refreshes 5 minutes (`300s`) before TTL expiry.

---

## 2. Networking Decision: Dedicated Docker Bridge vs Host Networking

This deployment uses a **dedicated Docker bridge network (`turn_net`, subnet `172.30.53.0/24`)** with a static container IP (`172.30.53.10`) and explicit port publishing:
- `3478/udp` and `3478/tcp` (STUN / TURN)
- `5349/tcp` (TURNS over TLS 1.2+)
- `49160-49200/udp` (41 relay media ports)
- `127.0.0.1:9641/tcp` (optional Prometheus exporter, loopback/Tailscale only — never exposed publicly)

### Why Bridge Mode Works Here (and When to Switch to Host Mode)
- Docker's userland/iptables port publishing degrades and consumes excessive memory/startup time when publishing **thousands** of ports (e.g., `49152–65535`, 16,384 ports).
- Because our relay range is intentionally bounded to **41 ports (`49160–49200`)**, bridge mode works cleanly without `network_mode: host`, keeping container network isolation, `cap_drop: [ALL]`, and loopback-bound metrics intact.
- **Documented Fallback Threshold:** If you ever widen the relay port range beyond **~1,000 ports** (e.g., scaling past ~500 concurrent relayed calls on a dedicated VPS), switch `docker-compose.yml` to `network_mode: host`, remove `ports:` and `networks:`, bind `listening-ip`/`relay-ip` to the host interface IP, and ensure `DOCKER-USER` / UFW rules restrict port `9641`.

---

## 3. Double-NAT Chain & `external-ip` Mapping

Because `coturn` sits behind two NAT layers (the home router and Docker's bridge NAT), `coturn` must know both its public IPv4 address and its internal container listening IP:

```
Internet Client
   │
   ▼  (Destination: <PUBLIC_IP>:3478 / 5349 / 49160-49200)
Home Router (WAN <PUBLIC_IP> ──► Port Forward ──► Server LAN IP)
   │
   ▼  (Destination: <SERVER_LAN_IP>:3478 / 5349 / 49160-49200)
Ubuntu Host Docker Engine (iptables DNAT ──► 172.30.53.10)
   │
   ▼  (Destination: 172.30.53.10:3478 / 5349 / 49160-49200)
coturn Process
   ├── listening-ip=172.30.53.10
   ├── relay-ip=172.30.53.10
   └── external-ip=<PUBLIC_IP>/172.30.53.10
```

Setting `external-ip=${TURN_EXTERNAL_IP}/${TURN_CONTAINER_IP}` tells `coturn` to advertise `<PUBLIC_IP>` in `XOR-RELAYED-ADDRESS` and `XOR-MAPPED-ADDRESS` responses while binding sockets to `172.30.53.10`. Pinning `172.30.53.10` in Compose prevents container restarts from shifting the bridge IP.

---

## 4. Capacity & Bandwidth Math

- **Relay Ports:** Each TURN allocation binds **1 UDP relay port**.
- **Per-Call Allocation:**
  - Because `stranger_talk` uses `iceTransportPolicy: 'relay'`, **both** callers allocate through TURN, consuming **2 relay ports per active call** (1 port per peer).
  - With `49160–49200` (**41 ports**), maximum capacity is **~20 concurrent fully-relayed voice calls**.
  - Note: `total-quota` (`TURN_MAX_ALLOCATIONS`) should be `<= 41` (the validator warns if `total-quota > relay_port_count`) so port exhaustion doesn't surprise operators.
- **Bandwidth Cap:**
  - An Opus WebRTC voice stream uses roughly **30–60 kbit/s** per direction (`~3.75–7.5 KB/s`).
  - A relayed call traverses the home server **in and out** for both peers (`2 × ~60 kbit/s = ~120 kbit/s` upload + `~120 kbit/s` download per call, or `~2.4 Mbit/s` symmetric for 20 concurrent calls).
  - `max-bps=64000` (bytes/sec = 512 kbit/s per session) comfortably covers Opus audio + RTCP/FEC spikes while capping video/abuse tunneling.
  - Set `TURN_BPS_CAPACITY` from your ISP's real **upload** speed (e.g., for 50 Mbit/s upload, reserve ~80% = `40 Mbit/s = 5,000,000 bytes/s`).

---

## 5. Credential Compatibility Proof (TURN REST API)

Both Render (`backend/api/src/calls/ice-servers.ts`) and `coturn` (`lt-cred-mech` + `use-auth-secret`) implement RFC-aligned TURN REST ephemeral credentials:

```text
username   = "<unix_expiry_seconds>:<opaque_session_id>"
credential = Base64( HMAC-SHA1( TURN_STATIC_AUTH_SECRET, username ) )
```

- **Clock Requirement:** `coturn` compares `<unix_expiry_seconds>` against its system UTC clock; the Ubuntu host **must** maintain NTP synchronization (`timedatectl`).
- **Log Hygiene:** `coturn` logs usernames on auth events, so `<opaque_session_id>` must be an opaque hash/token without `:` or PII (in `stranger_talk`, it is `sha256(sessionId + fpSalt).slice(0, 16)`).

### Verified Test Vectors
Computed identically by Node.js `crypto.createHmac('sha1', ...).digest('base64')` and `coturn`:

| Secret | Username | Expected Credential (Base64) |
|---|---|---|
| `test-secret-do-not-use` | `1735689600:test-session-1` | `ex3GAlIpcco5jTrytxe64TswOA0=` |
| `0123456789abcdef0123456789abcdef` | `4102444800:abc123` | `HdVYT3cuiUKA/G5UIt7CbQXfFls=` |
