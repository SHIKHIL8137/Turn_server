import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';

const PLACEHOLDER_RE = /^(changeme|change_this_secret|change-this-secret|change-me|example|test|secret|placeholder|password)$/i;
const PLACEHOLDER_SUBSTR_RE = /(changeme|change_this_secret|change-this-secret|test-secret|replace-with|placeholder)/i;

/**
 * Pure coturn REST API credential generator matching StrangerChatApp's
 * backend/api/src/calls/ice-servers.ts (HMAC-SHA1 + Base64).
 */
export function createCoturnCredentials(
  secret,
  ttlSec,
  sessionId,
  nowMs = Date.now()
) {
  if (typeof secret !== 'string' || secret.length === 0) {
    throw new Error('TURN_STATIC_AUTH_SECRET is required');
  }
  if (!Number.isInteger(ttlSec) || ttlSec < 60 || ttlSec > 86_400) {
    throw new Error('TURN_CREDENTIAL_TTL_SEC must be an integer between 60 and 86400');
  }
  if (typeof sessionId !== 'string' || sessionId.length === 0 || sessionId.includes(':')) {
    throw new Error('sessionId must be a non-empty opaque identifier without ":"');
  }
  const expiresAt = Math.floor(nowMs / 1000) + ttlSec;
  const username = `${expiresAt}:${sessionId}`;
  const credential = crypto.createHmac('sha1', secret).update(username).digest('base64');
  return { username, credential, ttl: ttlSec, expiresAt };
}

export function generateOpaqueSessionId() {
  return crypto.randomBytes(8).toString('hex');
}

export function parseAndValidateTurnUrls(raw) {
  if (typeof raw !== 'string' || raw.trim().length === 0) {
    throw new Error('TURN_URLS must be a non-empty comma-separated list');
  }
  const entries = raw
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
  if (entries.length === 0) {
    throw new Error('TURN_URLS contained no valid entries');
  }
  for (const url of entries) {
    const match = /^(stun|turn|turns):([^:?/]+):([0-9]{1,5})(\?transport=(udp|tcp))?$/i.exec(url);
    if (!match) {
      throw new Error(`Invalid TURN/STUN URL format: ${url}`);
    }
    const scheme = match[1].toLowerCase();
    const port = Number(match[3]);
    const transport = match[5]?.toLowerCase();
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw new Error(`Invalid port in TURN URL: ${url}`);
    }
    if (scheme === 'turns' && transport !== 'tcp') {
      throw new Error(`turns: URLs must specify ?transport=tcp (${url})`);
    }
  }
  return entries;
}

export function validateTurnEnv(env) {
  const provider = env.TURN_PROVIDER ?? 'none';
  if (!['cloudflare', 'coturn', 'none'].includes(provider)) {
    return { valid: false, reason: `Unknown TURN_PROVIDER: ${provider}` };
  }
  if (provider === 'none') {
    return env.NODE_ENV === 'production'
      ? { valid: false, reason: 'TURN_PROVIDER=none disabled in production' }
      : { valid: true };
  }
  if (provider === 'cloudflare') {
    const ok = Boolean(env.CLOUDFLARE_TURN_KEY_ID?.trim() && env.CLOUDFLARE_TURN_API_TOKEN?.trim());
    return ok ? { valid: true } : { valid: false, reason: 'Missing Cloudflare TURN credentials' };
  }
  // coturn
  const secret = (env.TURN_STATIC_AUTH_SECRET ?? '').trim();
  if (secret.length < 32) {
    return { valid: false, reason: 'TURN_STATIC_AUTH_SECRET must be >= 32 characters' };
  }
  if (env.NODE_ENV === 'production' && (PLACEHOLDER_RE.test(secret) || PLACEHOLDER_SUBSTR_RE.test(secret))) {
    return { valid: false, reason: 'TURN_STATIC_AUTH_SECRET cannot be a placeholder in production' };
  }
  const ttl = Number(env.TURN_CREDENTIAL_TTL_SEC ?? 7200);
  if (!Number.isInteger(ttl) || ttl < 60 || ttl > 86_400) {
    return { valid: false, reason: 'TURN_CREDENTIAL_TTL_SEC out of bounds (60..86400)' };
  }
  try {
    parseAndValidateTurnUrls(env.TURN_URLS ?? '');
  } catch (err) {
    return { valid: false, reason: err.message };
  }
  return { valid: true };
}

test('known coturn HMAC-SHA1 Base64 test vectors', () => {
  // Vector 1: secret "test-secret-do-not-use", username "1735689600:test-session-1"
  const v1 = createCoturnCredentials('test-secret-do-not-use', 600, 'test-session-1', 1735689000 * 1000);
  assert.equal(v1.username, '1735689600:test-session-1');
  assert.equal(v1.credential, 'ex3GAlIpcco5jTrytxe64TswOA0=');

  // Vector 2: secret "0123456789abcdef0123456789abcdef", username "4102444800:abc123"
  const v2 = createCoturnCredentials('0123456789abcdef0123456789abcdef', 800, 'abc123', 4102444000 * 1000);
  assert.equal(v2.username, '4102444800:abc123');
  assert.equal(v2.credential, 'HdVYT3cuiUKA/G5UIt7CbQXfFls=');
});

test('username format regex and fixed-clock expiry calculation', () => {
  const fixedNowMs = 1_700_000_000_500;
  const sid = generateOpaqueSessionId();
  const res = createCoturnCredentials('0123456789abcdef0123456789abcdef', 7200, sid, fixedNowMs);
  assert.match(res.username, /^\d{10,}:[A-Za-z0-9_-]+$/);
  assert.equal(res.expiresAt, 1_700_007_200);
  assert.equal(res.ttl, 7200);
});

test('different session IDs yield distinct usernames and credentials; ":" rejected', () => {
  const secret = '0123456789abcdef0123456789abcdef';
  const a = createCoturnCredentials(secret, 7200, 'session-a', 1_700_000_000_000);
  const b = createCoturnCredentials(secret, 7200, 'session-b', 1_700_000_000_000);
  assert.notEqual(a.username, b.username);
  assert.notEqual(a.credential, b.credential);
  assert.throws(() => createCoturnCredentials(secret, 7200, 'bad:id', 1_700_000_000_000));
});

test('TTL bounds validation (60..86400)', () => {
  const secret = '0123456789abcdef0123456789abcdef';
  assert.throws(() => createCoturnCredentials(secret, 59, 'abc'));
  assert.throws(() => createCoturnCredentials(secret, 86401, 'abc'));
  assert.doesNotThrow(() => createCoturnCredentials(secret, 60, 'abc'));
  assert.doesNotThrow(() => createCoturnCredentials(secret, 86400, 'abc'));
});

test('TURN_URLS parsing and validation', () => {
  const parsed = parseAndValidateTurnUrls(
    ' turn:turn.kavlien.store:3478?transport=udp , , turn:turn.kavlien.store:3478?transport=tcp, turns:turn.kavlien.store:5349?transport=tcp '
  );
  assert.deepEqual(parsed, [
    'turn:turn.kavlien.store:3478?transport=udp',
    'turn:turn.kavlien.store:3478?transport=tcp',
    'turns:turn.kavlien.store:5349?transport=tcp',
  ]);

  assert.throws(() => parseAndValidateTurnUrls(''));
  assert.throws(() => parseAndValidateTurnUrls('http://turn.kavlien.store:3478'));
  assert.throws(() => parseAndValidateTurnUrls('turn:turn.kavlien.store'));
  assert.throws(() => parseAndValidateTurnUrls('turns:turn.kavlien.store:5349?transport=udp'));
  assert.throws(() => parseAndValidateTurnUrls('turns:turn.kavlien.store:5349'));
});

test('env validation and feature-flag availability', () => {
  const validSecret = 'a'.repeat(64);
  assert.equal(
    validateTurnEnv({
      NODE_ENV: 'production',
      TURN_PROVIDER: 'coturn',
      TURN_STATIC_AUTH_SECRET: validSecret,
      TURN_CREDENTIAL_TTL_SEC: '7200',
      TURN_URLS: 'turn:turn.kavlien.store:3478?transport=udp,turns:turn.kavlien.store:5349?transport=tcp',
    }).valid,
    true
  );

  // Missing secret -> invalid
  assert.equal(
    validateTurnEnv({
      NODE_ENV: 'production',
      TURN_PROVIDER: 'coturn',
      TURN_URLS: 'turn:turn.kavlien.store:3478?transport=udp',
    }).valid,
    false
  );

  // Short secret -> invalid
  assert.equal(
    validateTurnEnv({
      NODE_ENV: 'production',
      TURN_PROVIDER: 'coturn',
      TURN_STATIC_AUTH_SECRET: 'short',
      TURN_URLS: 'turn:turn.kavlien.store:3478?transport=udp',
    }).valid,
    false
  );

  // Placeholder secret in production -> invalid
  assert.equal(
    validateTurnEnv({
      NODE_ENV: 'production',
      TURN_PROVIDER: 'coturn',
      TURN_STATIC_AUTH_SECRET: 'CHANGE_THIS_SECRET_0000000000000000000',
      TURN_URLS: 'turn:turn.kavlien.store:3478?transport=udp',
    }).valid,
    false
  );

  // Unknown provider -> invalid
  assert.equal(
    validateTurnEnv({
      NODE_ENV: 'production',
      TURN_PROVIDER: 'unknown',
    }).valid,
    false
  );

  // Cloudflare path unchanged
  assert.equal(
    validateTurnEnv({
      NODE_ENV: 'production',
      TURN_PROVIDER: 'cloudflare',
      CLOUDFLARE_TURN_KEY_ID: 'key-1',
      CLOUDFLARE_TURN_API_TOKEN: 'tok-1',
    }).valid,
    true
  );
});

test('static auth secret never appears in serialized ICE response or validation errors', () => {
  const secret = '9f8e7d6c5b4a392817161514131211109f8e7d6c5b4a39281716151413121110';
  const creds = createCoturnCredentials(secret, 7200, generateOpaqueSessionId());
  const payload = {
    iceServers: [
      { urls: ['stun:turn.kavlien.store:3478'] },
      {
        urls: [
          'turn:turn.kavlien.store:3478?transport=udp',
          'turns:turn.kavlien.store:5349?transport=tcp',
        ],
        username: creds.username,
        credential: creds.credential,
      },
    ],
    iceTransportPolicy: 'relay',
    ttlSec: creds.ttl,
  };
  const serialized = JSON.stringify(payload);
  assert.equal(serialized.includes(secret), false);

  const invalid = validateTurnEnv({
    NODE_ENV: 'production',
    TURN_PROVIDER: 'coturn',
    TURN_STATIC_AUTH_SECRET: secret,
    TURN_URLS: 'invalid-url',
  });
  assert.equal(invalid.valid, false);
  assert.equal(invalid.reason.includes(secret), false);
});
