# StrangerChatApp — Coturn Integration Audit (Phase 1)

Audit target: `d:\projects\stranger_talk` (inspected read-only)  
Infrastructure repository: `d:\projects\Turn_server`  
Audit date: 2026-12-20

## 1. Summary

The StrangerChatApp backend (`backend/api`) already implements `TURN_PROVIDER=coturn` support, ephemeral REST credentials (`HMAC-SHA1` + `Base64`), `Cache-Control: no-store`, and opaque session identifiers. No breaking credential format mismatches exist against the coturn `use-auth-secret` specification.

Two operational findings stand out from inspecting the backend and frontend:
1. **Relay-only policy (`iceTransportPolicy: 'relay'`)**: In `backend/api/src/calls/ice-servers.ts` and `frontend/web/src/lib/voiceCall/peerSession.ts`, every production voice call enforces `iceTransportPolicy: 'relay'` (to protect peer IP privacy). Consequently, **100% of production voice calls** traverse coturn (2 relay ports per call), not just P2P-fallback calls.
2. **Backend validation gaps (non-blocking, documented for future hardening)**: `callsAvailable()` checks only non-emptiness of `TURN_URLS` and `TURN_STATIC_AUTH_SECRET` without validating URL syntax, secret length/placeholders, or upper TTL bounds.

---

## 2. File-by-File Findings (`d:\projects\stranger_talk`)

### 2.1 Environment Variables & Validation
Inspected:
- `backend/api/src/app.ts` (`ApiEnvSchema`, lines 163–185; `iceCfg` assembly, lines 213–227)
- `shared/security/src/index.ts` (`validateServiceEnv`, `validateProductionSecurityEnv`)
- `.env.example`, `backend/api/.env.example`, `production.env`

Exact environment variable names in `ApiEnvSchema`:
| Variable | Zod Schema | Default | Notes |
|---|---|---|---|
| `TURN_PROVIDER` | `z.enum(['cloudflare', 'coturn', 'none'])` | `'none'` | Switches provider |
| `CLOUDFLARE_TURN_KEY_ID` | `z.string().optional()` | — | Used when `TURN_PROVIDER=cloudflare` |
| `CLOUDFLARE_TURN_API_TOKEN` | `z.string().optional()` | — | Used when `TURN_PROVIDER=cloudflare` |
| `TURN_URLS` | `z.string().optional()` | — | Comma-separated, trimmed, empty filtered |
| `TURN_STATIC_AUTH_SECRET` | `z.string().optional()` | — | Trimmed in `resolveIceServers` |
| `TURN_CREDENTIAL_TTL_SEC` | `z.coerce.number().int().positive()` | `7200` (`CALL_LIMITS.iceCredentialTtlSec`) | Clamped `Math.max(60, ...)` |

`validateProductionSecurityEnv()` validates `SESSION_HMAC_SECRET`, `SPONSOR_TOKEN_SECRET`, `ADMIN_SESSION_SECRET`, and `DEVICE_FINGERPRINT_SALT`, but does **not** validate `TURN_STATIC_AUTH_SECRET` or `TURN_URLS`.

### 2.2 Credential Generation (`backend/api/src/calls/ice-servers.ts`)
- Function: `buildCoturnIceServer(secret, urls, ref, ttlSec, nowSec)` (lines 62–74)
- Username: `` `${nowSec + ttlSec}:${ref}` `` (Unix expiry in **seconds**, matching coturn)
- Credential: `crypto.createHmac('sha1', secret).update(username).digest('base64')` (**Base64**, matching coturn)
- Session identifier (`ref` in `backend/api/src/app.ts`, lines 794–798):
  - `crypto.createHash('sha256').update(`${session.sessionId}${fpSalt}`).digest('hex').slice(0, 16)`
  - 16 lowercase hex chars (`[0-9a-f]{16}`): opaque, no PII, no `:` character.
- Secret exposure check:
  - `TURN_STATIC_AUTH_SECRET` is never returned in `/v1/calls/ice-servers` or `/v1/flags/public`.
  - `CallsUnavailableError` messages are generic (`'TURN provider is not configured'`).

### 2.3 Provider Switching & Public Feature Flag
- `GET /v1/flags/public` (`backend/api/src/app.ts`, line 766):
  - Returns `voiceCallsEnabled: flags.voiceCallsEnabled && callsAvailable(iceCfg)`.
- `callsAvailable(cfg)` (`backend/api/src/calls/ice-servers.ts`, lines 50–60):
  - `cloudflare`: requires non-empty `cloudflareKeyId` and `cloudflareApiToken`.
  - `coturn`: requires `coturnUrls.length > 0` and non-empty `coturnSecret`.
  - `none`: `cfg.nodeEnv !== 'production'` (returns `false` in production).
- When `TURN_PROVIDER=coturn` and config is missing, `voiceCallsEnabled` becomes `false` on `/v1/flags/public`, and `/v1/calls/ice-servers` returns HTTP `503` (`CALLS_UNAVAILABLE`) without crashing the API process.

### 2.4 HTTP Response Shape & Cache Headers (`GET /v1/calls/ice-servers`)
- `backend/api/src/app.ts`, lines 770–814:
  - Requires authenticated anonymous session (`requirePublicSession`).
  - Rate-limited to `CALL_LIMITS.iceEndpointPerMinute` (`10` req/min per session).
  - Sets `Cache-Control: no-store` on line 802.
  - For `TURN_PROVIDER=coturn`, returns:
    ```json
    {
      "iceServers": [
        {
          "urls": ["turn:turn.kavlien.store:3478?transport=udp", "..."],
          "username": "<unix_expiry_sec>:<16_hex_ref>",
          "credential": "<base64_hmac_sha1>"
        }
      ],
      "iceTransportPolicy": "relay",
      "ttlSec": 7200
    }
    ```

### 2.5 Frontend Usage
- `frontend/web/src/lib/chatClient.ts` (`fetchIceServers`, lines 74–98): fetches `/v1/calls/ice-servers` with `cache: 'no-store'`.
- `frontend/web/src/hooks/useVoiceCall.ts` (`getFreshIceConfig`, lines 242–259; `runReconnectCheck`, lines 799–813):
  - Caches fetched ICE config in memory (`iceConfigRef`) and refreshes automatically when `ageMs >= Math.max(60, cached.ttlSec - 300) * 1000` (5 minutes before expiry).
- `frontend/web/src/lib/voiceCall/peerSession.ts` (lines 117–123, 148–151):
  - Constructs `new RTCPeerConnection({ iceServers, iceTransportPolicy, bundlePolicy: 'max-bundle', rtcpMuxPolicy: 'require' })`.
  - When `iceTransportPolicy === 'relay'`, drops non-relay ICE candidates in `onicecandidate`.

### 2.6 Existing Test Suite
- Runner: `vitest` (`vitest.config.ts`, `pnpm test`).
- Relevant test file: `tests/integration/voice-call-ice.spec.ts` (tests `requires_session`, `flag_off_403`, `dev_none_returns_stun_all`, `prod_none_unavailable`, `coturn_hmac_vector`, `cloudflare_maps_and_filters_port_53`, `cloudflare_failure_503`, `rate_limited_after_10`).

---

## 3. Mismatches & Recommended Backend Hardening (Optional in `stranger_talk`)

Because this workspace (`Turn_server`) is dedicated to the coturn infrastructure and `stranger_talk` is audited read-only, no edits were applied to `stranger_talk`. If you later harden `stranger_talk/backend/api/src/calls/ice-servers.ts`, consider:

1. **Validate `TURN_URLS` & `TURN_STATIC_AUTH_SECRET` in `callsAvailable()`**:
   - Reject malformed URLs (require `stun:|turn:|turns:`, non-empty host, numeric port `1..65535`, `transport` in `{udp,tcp}`, and disallow `turns:` with `transport=udp`).
   - In `production`, require `coturnSecret.trim().length >= 32` and reject known placeholders (`changeme`, `CHANGE_THIS_SECRET`, `test-secret`, etc.), logging an error without printing the secret so `voiceCallsEnabled` degrades cleanly to `false`.
2. **Upper bound on TTL**:
   - Clamp `ttlSec` to `Math.min(86_400, Math.max(60, cfg.ttlSec || CALL_LIMITS.iceCredentialTtlSec))`.
3. **Relay-only capacity note**:
   - Because `stranger_talk` sets `iceTransportPolicy: 'relay'`, every active voice call consumes 2 relay ports on coturn. The default 41-port range (`49160–49200`) supports up to ~20 simultaneous calls.
4. **STUN entry in `TURN_URLS`**:
   - `resolveIceServers` passes `cfg.coturnUrls` directly into the single `IceServerLike` entry with `username`/`credential`. Keep `TURN_URLS` to `turn:` and `turns:` URLs (which browsers can also use for srflx if policy were `'all'`), or if you ever switch `iceTransportPolicy` to `'all'` and want an unauthenticated `stun:` entry, split `stun:` entries out without credentials.
