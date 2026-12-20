# StrangerChatApp — Coturn Verification & Testing Runbook (Phase 7)

> [!IMPORTANT]
> **STUN success does NOT prove TURN relay works.** STUN only tests UDP/TCP reachability to port `3478`. A working TURN setup is only proven when `relay` ICE candidates are gathered, selected by WebRTC, and carry two-way audio across distinct networks.

---

## Part 1 — Automated Local Tests (Run in Repo)

```bash
# 1. Node unit tests (HMAC vectors, URL validation, env validation, no-secret-leak)
node --test tests/coturn-credentials.test.mjs

# 2. Shell validation harness (tests valid & intentionally broken configs)
sh tests/validate-config.test.sh

# 3. Full local Docker dev-profile integration test (build, health, turnutils_uclient auth + 401)
RUN_DOCKER_INTEGRATION=true sh tests/coturn-docker-integration.test.sh
```

---

## Part 2 — Real Production Environment Tests (Run on/against Ubuntu Server)

Run tests **3–13** from an **external network** (e.g., mobile data hotspot or a remote VPS), **not** from inside your home LAN, to avoid hairpin NAT false negatives/positives.

### 1. Container Startup and Health
On the Ubuntu server:
```bash
cd /opt/strangerchat/infrastructure/coturn
./scripts/validate-config.sh
docker compose ps
# Expected: coturn ... Up ... (healthy)
docker compose logs --tail=50 coturn
# Verify: no ERROR lines, no static-auth-secret printed
```

### 2. DNS Resolution (Grey Cloud Verification)
```bash
dig +short turn.kavlien.store @1.1.1.1
# Expected: YOUR public IPv4 (NOT Cloudflare proxy IPs like 104.21.x.x / 172.67.x.x)
```

### 3. UDP Reachability (External)
```bash
turnutils_stunclient turn.kavlien.store
# Expected: "IPv4. UDP reflexive addr: <YOUR_CLIENT_PUBLIC_IP>:<PORT>"
```

### 4. TCP Reachability (External)
```bash
nc -vz turn.kavlien.store 3478
nc -vz turn.kavlien.store 5349
# Expected: Connection to turn.kavlien.store 3478/5349 port [tcp/*] succeeded!
```

### 5. TLS Certificate Validity (External)
```bash
openssl s_client -connect turn.kavlien.store:5349 -servername turn.kavlien.store </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates -ext subjectAltName
# Expected: Verify return code: 0 (ok), issuer Let's Encrypt, DNS:turn.kavlien.store, valid dates
```

### 6. Authentication Success (External)
On the Ubuntu server, generate a short-lived test credential:
```bash
cd /opt/strangerchat/infrastructure/coturn
./scripts/test-credentials.sh --ttl 300 --session-id extverify1
```
From the external host (requires `coturn` package installed locally or via `docker run --rm --entrypoint turnutils_uclient coturn/coturn:4.19.2-r0-alpine ...`):
```bash
turnutils_uclient -n 1 -m 1 -l 64 -y -u "<USERNAME>" -w "<CREDENTIAL>" turn.kavlien.store
# Also test TLS transport:
turnutils_uclient -S -n 1 -m 1 -l 64 -y -u "<USERNAME>" -w "<CREDENTIAL>" turn.kavlien.store
# Expected: allocation created and packets relayed cleanly (0 errors)
```

### 7. Authentication Failure (Wrong Password -> 401)
```bash
turnutils_uclient -n 1 -m 1 -l 64 -u "<USERNAME>" -w "wrong-password-test" turn.kavlien.store
# Expected: 401 Unauthorized error
```

### 8. Credential Expiry (Expired TTL -> 401)
Generate a credential with `--ttl 60`, wait 65 seconds, and retry:
```bash
./scripts/test-credentials.sh --ttl 60 --session-id expiretest1
# Wait 65s, then run turnutils_uclient with that USERNAME & CREDENTIAL:
# Expected: 401 Unauthorized (coturn metric turn_auth_credential_failures{cause="expired"} increments)
```

### 9. Browser ICE Gathering (Trickle ICE)
1. On a device connected to **mobile data**, open `https://webrtc.github.io/samples/src/content/peerconnection/trickle-ice/`.
2. Remove default Google STUN servers.
3. Add each URL with `<USERNAME>` and `<CREDENTIAL>` from `scripts/test-credentials.sh`:
   - `turn:turn.kavlien.store:3478?transport=udp`
   - `turn:turn.kavlien.store:3478?transport=tcp`
   - `turns:turn.kavlien.store:5349?transport=tcp`
4. Click **Gather candidates**.
5. **Pass criteria:** You must see `relay` candidates returned for **all three** transports (UDP, TCP, TLS).

### 10. WebRTC Through TURN (`chrome://webrtc-internals`)
1. Start a StrangerChatApp voice call while Render is configured with `TURN_PROVIDER=coturn`.
2. Open `chrome://webrtc-internals` in a new tab.
3. Inspect the active `RTCIceCandidatePairStats` (`succeeded` / `selected`):
   - **Pass criteria:** `localCandidateType` and `remoteCandidateType` show `relay`, and `bytesSent`/`bytesReceived` increase steadily.

### 11. Cross-Network Real Call (Wi-Fi <-> Mobile Data)
1. Connect Peer A on home/office Wi-Fi and Peer B on 4G/5G mobile data.
2. Start a voice call and verify clear two-way audio for at least 60 seconds, mute/unmute, and clean hangup.

### 12. Forced Relay Verification
StrangerChatApp already enforces `iceTransportPolicy: 'relay'` in production (`backend/api/src/calls/ice-servers.ts`). Confirm in `GET /v1/calls/ice-servers` response JSON that `"iceTransportPolicy": "relay"` is returned and the call connects across mobile data <-> Wi-Fi.

### 13. SSRF Deny-List Check (Private IP Refused -> 403)
Attempt to relay to a private LAN IP (`192.168.1.1`) using `turnutils_uclient -e 192.168.1.1`:
```bash
turnutils_uclient -n 1 -m 1 -l 64 -e 192.168.1.1 -u "<USERNAME>" -w "<CREDENTIAL>" turn.kavlien.store
# Expected: CreatePermission / Connect refused with 403 Forbidden IP
```
