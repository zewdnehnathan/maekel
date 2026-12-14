import { AppError, type Db } from '@maekel/shared';
import { z } from 'zod';

const token = process.env.AFROMESSAGE_API_TOKEN?.trim();
const sender = process.env.AFROMESSAGE_SENDER?.trim();
const identifier = process.env.AFROMESSAGE_IDENTIFIER_ID?.trim();
const dailyLimit = Number(process.env.AFROMESSAGE_DAILY_SMS_LIMIT ?? 100);
const testPhones = new Set(
  (process.env.AFROMESSAGE_TEST_PHONES ?? '').split(',').map(phone => phone.trim()).filter(Boolean),
);
const ttlSeconds = 300;
const providerReply = z.discriminatedUnion('acknowledge', [
  z.object({ acknowledge: z.literal('success'), response: z.object({
    verificationId: z.string().min(1),
    to: z.string().optional(),
    phone: z.string().optional(),
  }) }),
  z.object({ acknowledge: z.literal('error'), response: z.object({
    errors: z.array(z.string()).optional(),
  }).optional() }),
]);

export const isAfroMessageTestPhone = (phone: string) => testPhones.has(phone);

export function validateAfroMessageConfig(mode: string, production: boolean) {
  if (mode === 'afromessage') {
    if (!token || !sender) throw new Error('AfroMessage SMS-only mode requires an API token and an approved sender');
    if (!Number.isSafeInteger(dailyLimit) || dailyLimit < 1 || dailyLimit > 2_147_483_647) {
      throw new Error('AFROMESSAGE_DAILY_SMS_LIMIT must be a positive integer');
    }
    return;
  }
  if (!testPhones.size) return;
  if (production || mode !== 'mock') {
    throw new Error('AfroMessage beta recipients require mock mode in a QA environment');
  }
  if (!token || [...testPhones].some(phone => !/^\+251[79]\d{8}$/.test(phone))) {
    throw new Error('AfroMessage beta requires an API token and Ethiopian mobile numbers in E.164 format');
  }
}

export const afroMessageMigration = `CREATE TABLE IF NOT EXISTS otp_afromessage_challenges (
  phone_e164 TEXT PRIMARY KEY,
  request_id UUID NOT NULL,
  verification_id TEXT,
  expires_at TIMESTAMPTZ NOT NULL,
  resend_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ
)`;

function unavailable() {
  return new AppError('Phone verification is temporarily unavailable. Please retry.', 503, 'otp_unavailable');
}

function rejectionCategory(errors: string[] = []) {
  const message = errors.join(' ');
  if (/sender|identifier|short.?code/i.test(message)) return 'sender_or_identifier';
  if (/balance|credit/i.test(message)) return 'insufficient_credit';
  if (/token|api key|unauthori[sz]ed|permission/i.test(message)) return 'authorization';
  if (/verif/i.test(message) && /recipient|contact|phone/i.test(message)) return 'recipient_verification';
  if (/recipient|contact|phone/i.test(message)) return 'recipient';
  return 'other_rejection';
}

async function callAfroMessage(path: 'challenge' | 'verify', params: Record<string, string>) {
  if (!token) throw unavailable();
  const url = new URL(`https://api.afromessage.com/api/${path}`);
  url.search = new URLSearchParams(params).toString();
  let status: number | undefined;
  try {
    const result = await fetch(url, {
      headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(8000),
    });
    status = result.status;
    if (result.status === 429) {
      throw new AppError('Too many verification attempts. Try again later.', 429, 'otp_rate_limited');
    }
    const reply = providerReply.safeParse(await result.json());
    if (!result.ok || !reply.success) {
      const reason = reply.success && reply.data.acknowledge === 'error'
        ? rejectionCategory(reply.data.response?.errors)
        : !result.ok ? 'http_error' : 'unexpected_response';
      console.warn('AfroMessage request failed', { path, status, reason });
      throw unavailable();
    }
    if (path === 'challenge' && reply.data.acknowledge === 'error') {
      console.warn('AfroMessage request rejected', { path, status, reason: rejectionCategory(reply.data.response?.errors) });
    }
    return reply.data;
  } catch (error) {
    // Provider URLs and response bodies can contain the live OTP.
    if (error instanceof AppError) throw error;
    console.warn('AfroMessage request failed', { path, status, reason: status === undefined ? 'network_or_timeout' : 'unreadable_response' });
    throw unavailable();
  }
}

async function reserveChallenge(pool: Db, phone: string, requestId: string, publicMode: boolean) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const slot = await client.query(
      `INSERT INTO otp_afromessage_challenges (phone_e164, request_id, expires_at, resend_at)
       VALUES ($1, $2, NOW() + make_interval(secs => $3), NOW() + INTERVAL '30 seconds')
       ON CONFLICT (phone_e164) DO UPDATE SET request_id = EXCLUDED.request_id,
         verification_id = NULL, expires_at = EXCLUDED.expires_at,
         resend_at = EXCLUDED.resend_at, consumed_at = NULL
       WHERE otp_afromessage_challenges.resend_at <= NOW()
       RETURNING request_id`,
      [phone, requestId, ttlSeconds],
    );
    if (!slot.rowCount) {
      throw new AppError('Wait 30 seconds before requesting another code.', 429, 'otp_rate_limited');
    }
    if (publicMode) {
      const budget = await client.query(
        `INSERT INTO otp_limits (scope, subject, window_start, attempts)
         VALUES ('afromessage_daily', 'all', date_trunc('day', NOW(), 'Africa/Addis_Ababa'), 1)
         ON CONFLICT (scope, subject, window_start) DO UPDATE SET attempts = otp_limits.attempts + 1
         WHERE otp_limits.attempts < $1 RETURNING attempts`,
        [dailyLimit],
      );
      if (!budget.rowCount) {
        throw new AppError('The daily SMS limit has been reached. Please try again tomorrow.', 429, 'otp_daily_limit');
      }
    }
    await client.query('COMMIT');
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    client.release();
  }
}

export async function requestAfroMessageCode(pool: Db, phone: string, publicMode: boolean) {
  const requestId = crypto.randomUUID();
  await reserveChallenge(pool, phone, requestId, publicMode);

  const result = await callAfroMessage('challenge', {
    to: phone, len: '6', t: '0', ttl: String(ttlSeconds),
    pr: 'Your Maekel sign-in code is', sb: '1',
    ...(sender ? { sender } : {}),
    ...(identifier ? { from: identifier } : {}),
  });
  if (result.acknowledge !== 'success') throw unavailable();
  if (result.response.to !== phone) {
    console.warn('AfroMessage request failed', { path: 'challenge', reason: 'unexpected_recipient' });
    throw unavailable();
  }
  const saved = await pool.query(
    `UPDATE otp_afromessage_challenges SET verification_id = $3
     WHERE phone_e164 = $1 AND request_id = $2 AND expires_at > NOW()`,
    [phone, requestId, result.response.verificationId],
  );
  if (!saved.rowCount) throw unavailable();
}

export async function verifyAfroMessageCode(pool: Db, phone: string, code: string) {
  if (!/^\d{6}$/.test(code)) return false;
  const { rows: [challenge] } = await pool.query<{ request_id: string; verification_id: string }>(
    `SELECT request_id, verification_id FROM otp_afromessage_challenges
     WHERE phone_e164 = $1 AND verification_id IS NOT NULL AND consumed_at IS NULL AND expires_at > NOW()`,
    [phone],
  );
  if (!challenge) return false;
  const result = await callAfroMessage('verify', { vc: challenge.verification_id, code });
  if (result.acknowledge !== 'success' || result.response.phone !== phone ||
      result.response.verificationId !== challenge.verification_id) return false;

  const consumed = await pool.query(
    `UPDATE otp_afromessage_challenges SET consumed_at = NOW()
     WHERE phone_e164 = $1 AND request_id = $2 AND consumed_at IS NULL AND expires_at > NOW()`,
    [phone, challenge.request_id],
  );
  return consumed.rowCount === 1;
}
