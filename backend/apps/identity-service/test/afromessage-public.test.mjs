import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import pg from 'pg';
import { databaseUrl, signAccessToken } from '../../../packages/shared/dist/index.js';

test('SMS-only sign-in accepts new recipients and rejects legacy demo sessions', {
  skip: process.env.RUN_AFROMESSAGE_INTEGRATION !== '1', timeout: 35_000,
}, async (t) => {
  const phone = '+251711000009';
  const qaPhone = '+251911111111';
  const qaKey = randomBytes(24).toString('base64url');
  const connectionString = databaseUrl('maekel_identity');
  assert.ok(['127.0.0.1', 'localhost'].includes(new URL(connectionString).hostname));
  const schema = 'afromessage_live_test_' + crypto.randomUUID().replaceAll('-', '');
  const owner = new pg.Pool({ connectionString });
  const pool = new pg.Pool({ connectionString, options: `-c search_path=${schema}` });
  let identity;
  t.after(async () => {
    if (identity && identity.exitCode === null && identity.signalCode === null) {
      const exit = once(identity, 'exit');
      identity.kill();
      await exit;
    }
    await pool.end();
    try { await owner.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`); }
    finally { await owner.end(); }
  });
  await owner.query(`CREATE SCHEMA ${schema}`);
  assert.equal((await pool.query('SELECT current_schema() AS name')).rows[0].name, schema);

  const socket = createServer().listen(0, '127.0.0.1');
  await once(socket, 'listening');
  const { port } = socket.address();
  await new Promise(resolve => socket.close(resolve));
  const secret = randomBytes(32).toString('hex');
  const fixture = `
    const fetchNetwork = globalThis.fetch;
    globalThis.fetch = (url, options) => {
      if (url.origin !== 'https://api.afromessage.com') return fetchNetwork(url, options);
      if (options.headers.Authorization !== 'Bearer fixture-only') throw new Error('Wrong fixture auth');
      const verificationId = 'sms-only-fixture';
      if (url.pathname === '/api/challenge' && url.searchParams.get('sender') === 'Maekel') {
        return Response.json({ acknowledge: 'success', response: { to: url.searchParams.get('to'), verificationId } });
      }
      if (url.pathname === '/api/verify' && url.searchParams.get('vc') === verificationId && url.searchParams.get('code') === '142857') {
        return Response.json({ acknowledge: 'success', response: { phone: ${JSON.stringify(phone)}, verificationId } });
      }
      return Response.json({ acknowledge: 'error' });
    };
  `;
  const file = fileURLToPath(new URL('../dist/main.js', import.meta.url));
  identity = spawn(process.execPath, ['--import', `data:text/javascript,${encodeURIComponent(fixture)}`, file], {
    env: { ...process.env, MAEKEL_ENV: 'test', AUTH_OTP_MODE: 'afromessage', MOCK_OTP_CODE: '827364',
      AFROMESSAGE_API_TOKEN: 'fixture-only', AFROMESSAGE_SENDER: 'Maekel', AFROMESSAGE_DAILY_SMS_LIMIT: '1',
      AFROMESSAGE_TEST_PHONES: '+251911000001', JWT_SECRET: secret, IDENTITY_PORT: String(port),
      QA_MOCK_ACCESS_KEY: qaKey,
      PGOPTIONS: `-c search_path=${schema}` },
    windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'],
  });
  let errors = '';
  identity.stderr.on('data', chunk => { errors = (errors + chunk).slice(-2000); });
  const base = `http://127.0.0.1:${port}`;
  let ready = false;
  for (let attempt = 0; attempt < 45 && identity.exitCode === null; attempt++) {
    try {
      if ((await fetch(`${base}/healthz`, { signal: AbortSignal.timeout(500) })).ok) { ready = true; break; }
    } catch { /* Identity is still starting. */ }
    await delay(200);
  }
  assert.ok(ready, errors);

  const userId = crypto.randomUUID();
  const sessionId = crypto.randomUUID();
  const legacyRefresh = randomBytes(32).toString('base64url');
  await pool.query('INSERT INTO users (id, phone_e164) VALUES ($1, $2)', [userId, phone]);
  await pool.query(`INSERT INTO auth_sessions (id, user_id, expires_at) VALUES ($1, $2, NOW() + INTERVAL '1 day')`, [sessionId, userId]);
  await pool.query(`INSERT INTO refresh_tokens (id, user_id, session_id, token_hash, expires_at)
    VALUES ($1, $2, $3, $4, NOW() + INTERVAL '1 day')`,
    [crypto.randomUUID(), userId, sessionId, createHash('sha256').update(legacyRefresh).digest('hex')]);
  await pool.query(`INSERT INTO otp_challenges (id, phone_e164, code, expires_at)
    VALUES ($1, $2, '827364', NOW() + INTERVAL '1 day')`, [crypto.randomUUID(), phone]);
  process.env.AUTH_OTP_MODE = 'mock';
  process.env.JWT_SECRET = secret;
  const legacyAccess = signAccessToken({ sub: userId, phone, roles: [], sessionId });

  async function request(path, status, body, accessToken) {
    const response = await fetch(`${base}${path}`, {
      method: body ? 'POST' : 'GET',
      body: body && JSON.stringify(body),
      headers: { ...(body && { 'content-type': 'application/json' }),
        ...(accessToken && { authorization: `Bearer ${accessToken}` }) },
      signal: AbortSignal.timeout(5000),
    });
    const result = await response.json();
    assert.equal(response.status, status, `${path}: ${result.error ?? response.status}`);
    return result;
  }

  await request('/v1/me', 401, undefined, legacyAccess);
  await request('/v1/auth/session/refresh', 401, { refreshToken: legacyRefresh });
  assert.equal((await request('/v1/auth/otp/request', 200, { phone: qaPhone })).qaAccessRequired, true);
  await request('/v1/auth/otp/verify', 401, { phone: qaPhone, code: '555555' });
  await request('/v1/auth/otp/verify', 401, { phone: qaPhone, code: '555555', qaKey: 'wrong-key' });
  const qaSession = await request('/v1/auth/otp/verify', 200, { phone: qaPhone, code: '555555', qaKey });
  await request('/v1/auth/session/refresh', 200, { refreshToken: qaSession.refreshToken });
  await request('/v1/auth/otp/request', 400, { phone: '+15551234567' });
  await request('/v1/auth/otp/request', 200, { phone });
  await request('/v1/auth/otp/verify', 401, { phone, code: '827364' });
  await request('/v1/auth/otp/verify', 401, { phone, code: '555555', qaKey });
  const limit = await request('/v1/auth/otp/request', 429, { phone: '+251911000010' });
  assert.equal(limit.error, 'otp_daily_limit');
  const session = await request('/v1/auth/otp/verify', 200, { phone, code: '142857' });
  assert.equal(session.userId, userId);
  await request('/v1/me', 200, undefined, session.accessToken);
  await request('/v1/auth/session/refresh', 200, { refreshToken: session.refreshToken });
});
