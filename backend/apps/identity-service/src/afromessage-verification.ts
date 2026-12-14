import { AppError, type Db } from '@maekel/shared';
import { z } from 'zod';

const token = process.env.AFROMESSAGE_API_TOKEN?.trim();
const sender = process.env.AFROMESSAGE_SENDER?.trim();
const identifier = process.env.AFROMESSAGE_IDENTIFIER_ID?.trim();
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
  z.object({ acknowledge: z.literal('error') }),
]);

export const usesAfroMessage = (phone: string) => testPhones.has(phone);

export function validateAfroMessageBeta(mode: string, production: boolean) {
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

async function callAfroMessage(path: 'challenge' | 'verify', params: Record<string, string>) {
  if (!token) throw unavailable();
  const url = new URL(`https://api.afromessage.com/api/${path}`);
  url.search = new URLSearchParams(params).toString();
  try {
    const result = await fetch(url, {
      headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(8000),
    });
    if (result.status === 429) {
      throw new AppError('Too many verification attempts. Try again later.', 429, 'otp_rate_limited');
    }
    if (!result.ok) throw unavailable();
    return providerReply.parse(await result.json());
  } catch (error) {
    // Provider URLs and response bodies can contain the live OTP.
    if (error instanceof AppError) throw error;
    throw unavailable();
  }
}

export async function requestAfroMessageCode(pool: Db, phone: string) {
  const requestId = crypto.randomUUID();
  const slot = await pool.query(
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

  const result = await callAfroMessage('challenge', {
    to: phone, len: '6', t: '0', ttl: String(ttlSeconds),
    pr: 'Your Maekel sign-in code is', sb: '1',
    ...(sender ? { sender } : {}),
    ...(identifier ? { from: identifier } : {}),
  });
  if (result.acknowledge !== 'success' || result.response.to !== phone) throw unavailable();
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
