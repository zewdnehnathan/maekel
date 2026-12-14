import assert from 'node:assert/strict';
import test from 'node:test';
import pg from 'pg';
import { databaseUrl } from '../../../packages/shared/dist/index.js';

test('QA isolates real SMS numbers and enforces challenge expiry and single use', {
  skip: process.env.RUN_AFROMESSAGE_INTEGRATION !== '1',
}, async (t) => {
  const betaPhone = '+251911000001';
  const demoPhone = '+251711000002';
  process.env.MAEKEL_ENV = 'test';
  process.env.AUTH_OTP_MODE = 'mock';
  process.env.MOCK_OTP_CODE = '827364';
  process.env.AFROMESSAGE_TEST_PHONES = betaPhone;
  process.env.AFROMESSAGE_API_TOKEN = 'fixture-only';
  delete process.env.AFROMESSAGE_SENDER;
  delete process.env.AFROMESSAGE_IDENTIFIER_ID;
  const { verificationMigrations, validateVerificationConfig, requestPhoneCode, verifyPhoneCode } =
    await import('../dist/phone-verification.js');
  assert.doesNotThrow(validateVerificationConfig);

  const connectionString = databaseUrl('maekel_identity');
  assert.ok(['127.0.0.1', 'localhost'].includes(new URL(connectionString).hostname));
  const owner = new pg.Pool({ connectionString });
  const schema = 'afromessage_test_' + crypto.randomUUID().replaceAll('-', '');
  const pool = new pg.Pool({ connectionString, options: `-c search_path=${schema}` });
  t.after(async () => {
    await pool.end();
    try { await owner.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`); }
    finally { await owner.end(); }
  });
  await owner.query(`CREATE SCHEMA ${schema}`);
  assert.equal((await pool.query('SELECT current_schema() AS name')).rows[0].name, schema);
  await pool.query(`CREATE TABLE otp_challenges (
    id UUID PRIMARY KEY, phone_e164 TEXT, code TEXT, expires_at TIMESTAMPTZ,
    consumed_at TIMESTAMPTZ, created_at TIMESTAMPTZ DEFAULT NOW()
  )`);
  for (const statement of verificationMigrations) await pool.query(statement);

  let challengeCount = 0;
  let providerFailed = false;
  const call = t.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(url.origin, 'https://api.afromessage.com');
    assert.equal(options.headers.Authorization, 'Bearer fixture-only');
    if (url.pathname === '/api/challenge') {
      challengeCount++;
      assert.equal(url.searchParams.get('to'), betaPhone);
      assert.equal(url.searchParams.get('len'), '6');
      assert.equal(url.searchParams.get('ttl'), '300');
      assert.equal(url.searchParams.has('sender'), false);
      if (providerFailed) return Response.json({ acknowledge: 'error', response: {
        errors: [`Verify phone ${betaPhone} with code 142857`],
      } });
      return Response.json({ acknowledge: 'success', response: {
        to: betaPhone, verificationId: `verification-${challengeCount}`, code: '142857',
      } });
    }
    assert.equal(url.pathname, '/api/verify');
    assert.equal(url.searchParams.get('vc'), `verification-${challengeCount}`);
    if (url.searchParams.get('code') !== '142857') return Response.json({ acknowledge: 'error' });
    return Response.json({ acknowledge: 'success', response: {
      phone: betaPhone, verificationId: `verification-${challengeCount}`,
    } });
  });

  const address = '127.0.0.1';
  await requestPhoneCode(pool, demoPhone, address);
  await requestPhoneCode(pool, betaPhone, address);
  assert.equal(challengeCount, 1);
  assert.equal((await pool.query('SELECT phone_e164 FROM otp_challenges')).rows[0].phone_e164, demoPhone);
  await assert.rejects(requestPhoneCode(pool, betaPhone, address), { statusCode: 429 });
  assert.equal(challengeCount, 1);
  assert.equal(await verifyPhoneCode(pool, demoPhone, '827364', address), true);
  assert.equal(await verifyPhoneCode(pool, betaPhone, '827364', address), false);

  const uses = await Promise.all([
    verifyPhoneCode(pool, betaPhone, '142857', address),
    verifyPhoneCode(pool, betaPhone, '142857', address),
  ]);
  assert.equal(uses.filter(Boolean).length, 1);
  const beforeReplay = call.mock.callCount();
  assert.equal(await verifyPhoneCode(pool, betaPhone, '142857', address), false);
  assert.equal(call.mock.callCount(), beforeReplay);

  await pool.query('UPDATE otp_afromessage_challenges SET resend_at = NOW()');
  await requestPhoneCode(pool, betaPhone, address);
  await pool.query('UPDATE otp_afromessage_challenges SET expires_at = NOW(), resend_at = NOW()');
  assert.equal(await verifyPhoneCode(pool, betaPhone, '142857', address), false);
  providerFailed = true;
  const warn = t.mock.method(console, 'warn', () => {});
  await assert.rejects(requestPhoneCode(pool, betaPhone, address), { code: 'otp_unavailable' });
  assert.deepEqual(warn.mock.calls[0].arguments, ['AfroMessage request rejected', {
    path: 'challenge', status: 200, reason: 'recipient_verification',
  }]);
  assert.equal(await verifyPhoneCode(pool, betaPhone, '827364', address), false);
});
