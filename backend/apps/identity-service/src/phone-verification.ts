import { createHash, timingSafeEqual } from 'node:crypto';
import { AppError, type Db } from '@maekel/shared';
import {
  afroMessageMigration, isAfroMessageTestPhone, requestAfroMessageCode,
  validateAfroMessageConfig, verifyAfroMessageCode,
} from './afromessage-verification.js';

const mode = process.env.AUTH_OTP_MODE ?? 'disabled';
const mockCode = process.env.MOCK_OTP_CODE;
const verifyService = process.env.TWILIO_VERIFY_SERVICE_SID;
const account = process.env.TWILIO_ACCOUNT_SID;
const authToken = process.env.TWILIO_AUTH_TOKEN;
export const requiresAfroMessage = mode === 'afromessage';
const qaPhones = new Set([
  '+251999999999', '+251911111111', '+251977777777', '+251911111112',
  '+251922222222', '+251944444444', '+251955555555', '+251966666666',
  '+251988888888', '+251900000010',
]);
const qaAccessKey = process.env.QA_MOCK_ACCESS_KEY;
export const qaMockEnabled = requiresAfroMessage && process.env.MAEKEL_ENV !== 'production';
const digest = (value: string) => createHash('sha256').update(value).digest();
const qaAccessDigest = qaAccessKey ? digest(qaAccessKey) : null;

export const requiresQaAccess = (phone: string) => qaMockEnabled && qaPhones.has(phone);

export function verificationProvider(phone: string) {
  if (requiresQaAccess(phone)) return 'qa_mock';
  return requiresAfroMessage || (mode === 'mock' && isAfroMessageTestPhone(phone))
    ? 'afromessage' : mode;
}

export function validateVerificationConfig() {
  const production = process.env.MAEKEL_ENV === 'production';
  if (production && mode !== 'twilio' && !requiresAfroMessage) {
    throw new Error('Production requires a real SMS verification provider');
  }
  const secret = process.env.JWT_SECRET;
  if ((production || requiresAfroMessage) && (!secret || secret === 'maekel-dev-secret-change-me')) {
    throw new Error('SMS-only sign-in requires a deployment JWT secret');
  }
  if (qaMockEnabled && (!qaAccessKey || qaAccessKey.length < 24 || qaAccessKey.length > 256)) {
    throw new Error('Set a private QA_MOCK_ACCESS_KEY of 24 to 256 characters for the QA roster');
  }
  if (mode === 'twilio' && (!/^VA[\da-f]{32}$/i.test(verifyService ?? '') || !account || !authToken)) {
    throw new Error('Twilio Verify requires service and account credentials');
  }
  if (mode === 'mock' && !/^\d{6}$/.test(mockCode ?? '')) {
    throw new Error('Mock sign-in requires an explicit six-digit QA code');
  }
  if (!['afromessage', 'twilio', 'mock', 'disabled'].includes(mode)) throw new Error('Unknown AUTH_OTP_MODE');
  validateAfroMessageConfig(mode, production);
}

export const verificationMigrations = [`CREATE TABLE IF NOT EXISTS otp_limits (
  scope TEXT NOT NULL,
  subject TEXT NOT NULL,
  window_start TIMESTAMPTZ NOT NULL,
  attempts INT NOT NULL,
  PRIMARY KEY (scope, subject, window_start)
)`, afroMessageMigration];

async function limit(pool: Db, scope: string, phone: string, address: string, attempts: number) {
  const result = await pool.query(
    `INSERT INTO otp_limits (scope, subject, window_start, attempts)
     SELECT $1, subject, date_bin(INTERVAL '10 minutes', NOW(), TIMESTAMPTZ '2000-01-01'), 1
     FROM unnest(ARRAY[$2::text, $3::text]) AS subject WHERE subject IS NOT NULL
     ON CONFLICT (scope, subject, window_start) DO UPDATE SET attempts = otp_limits.attempts + 1
     RETURNING subject, attempts`,
    [scope, `phone:${phone}`, /^(?:127\.|::1$|::ffff:127\.)/.test(address) ? null : `address:${address}`],
  );
  if (result.rows.some(row => row.attempts > (row.subject.startsWith('phone:') ? attempts : attempts * 6))) {
    throw new AppError('Too many verification attempts. Try again later.', 429, 'otp_rate_limited');
  }
}

async function provider(path: string, fields: Record<string, string>) {
  try {
    const response = await fetch(`https://verify.twilio.com/v2/Services/${verifyService}/${path}`, {
      method: 'POST',
      headers: {
        authorization: `Basic ${Buffer.from(`${account}:${authToken}`).toString('base64')}`,
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: new URLSearchParams(fields),
      signal: AbortSignal.timeout(8000),
    });
    if (response.status === 429) throw new AppError('Try again later', 429, 'otp_rate_limited');
    if (path === 'VerificationCheck' && [400, 404].includes(response.status)) return 'rejected';
    if (!response.ok) throw new Error('Verification provider error');
    return ((await response.json()) as { status: string }).status;
  } catch (error) {
    if (error instanceof AppError) throw error;
    throw new AppError('Phone verification is temporarily unavailable', 503, 'otp_unavailable');
  }
}

export async function requestPhoneCode(pool: Db, phone: string, address: string) {
  if (mode === 'disabled') throw new AppError('Phone verification is not configured', 503, 'otp_unavailable');
  if (requiresAfroMessage && !/^\+251[79]\d{8}$/.test(phone)) {
    throw new AppError('Enter a valid Ethiopian mobile number.', 400, 'invalid_phone');
  }
  await limit(pool, 'send', phone, address, 5);
  if (verificationProvider(phone) === 'afromessage') {
    await requestAfroMessageCode(pool, phone, requiresAfroMessage);
    return;
  }
  if (mode === 'twilio') {
    if (await provider('Verifications', { To: phone, Channel: 'sms' }) !== 'pending') {
      throw new AppError('Could not send a verification code', 503, 'otp_unavailable');
    }
    return;
  }
  await pool.query(
    `INSERT INTO otp_challenges (id, phone_e164, code, expires_at)
     VALUES ($1, $2, $3, NOW() + INTERVAL '10 minutes')`,
    [crypto.randomUUID(), phone, requiresQaAccess(phone) ? '555555' : mockCode],
  );
}

export async function verifyPhoneCode(pool: Db, phone: string, code: string, address: string, qaKey?: string) {
  if (mode === 'disabled') throw new AppError('Phone verification is not configured', 503, 'otp_unavailable');
  await limit(pool, 'check', phone, address, 10);
  if (verificationProvider(phone) === 'afromessage') return verifyAfroMessageCode(pool, phone, code);
  if (mode === 'twilio') return await provider('VerificationCheck', { To: phone, Code: code }) === 'approved';
  if (requiresQaAccess(phone) && (!qaKey || !qaAccessDigest ||
      !timingSafeEqual(qaAccessDigest, digest(qaKey)))) return false;
  const result = await pool.query(
    `UPDATE otp_challenges SET consumed_at = NOW()
     WHERE id = (SELECT id FROM otp_challenges WHERE phone_e164 = $1
                 ORDER BY created_at DESC, id DESC LIMIT 1)
       AND code = $2 AND consumed_at IS NULL AND expires_at > NOW()`,
    [phone, code],
  );
  return result.rowCount === 1;
}
