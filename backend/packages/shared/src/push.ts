import { cert, getApps, initializeApp } from 'firebase-admin/app';
import { getMessaging } from 'firebase-admin/messaging';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import type { Db } from './db.js';
import { requireAuth } from './http.js';

export async function registerPush(
  app: FastifyInstance,
  pool: Db,
  service: 'events' | 'chat' | 'market' | 'food',
) {
  await pool.query(`CREATE TABLE IF NOT EXISTS device_push_tokens (
    service text NOT NULL, token text NOT NULL, user_id uuid NOT NULL,
    is_ops boolean NOT NULL, PRIMARY KEY(service, token))`);

  app.post(`/v1/${service}/devices`, async (req) => {
    const user = requireAuth(req);
    const { token } = z.object({ token: z.string().min(16).max(4096) }).parse(req.body);
    const roles = service === 'market'
      ? ['market_ops', 'market_moderator', 'platform_admin']
      : service === 'food'
      ? ['food_ops', 'platform_admin']
      : ['events_ops', 'platform_admin'];
    const ops = user.roles.some(role => roles.includes(role));
    await pool.query(
      `INSERT INTO device_push_tokens (service, token, user_id, is_ops) VALUES ($1,$2,$3,$4)
       ON CONFLICT(service, token) DO UPDATE SET user_id=EXCLUDED.user_id, is_ops=EXCLUDED.is_ops`,
      [service, token, user.sub, ops],
    );
    return { ok: true };
  });

  return async (recipient: string, body: string) => {
    try {
      const devices = await pool.query(
        recipient === 'ops'
          ? 'SELECT token FROM device_push_tokens WHERE service=$1 AND is_ops'
          : 'SELECT token FROM device_push_tokens WHERE service=$1 AND user_id=$2',
        recipient === 'ops' ? [service] : [service, recipient],
      );
      if (!devices.rows.length) return;
      const firebase = getApps()[0] ?? initializeFirebase();
      for (let offset = 0; offset < devices.rows.length; offset += 500) {
        const tokens = devices.rows.slice(offset, offset + 500).map(row => row.token as string);
        const sent = await getMessaging(firebase).sendEachForMulticast({
          tokens,
          notification: { title: 'Maekel', body },
        });
        const expired = tokens.filter((_, index) =>
          sent.responses[index]?.error?.code === 'messaging/registration-token-not-registered');
        if (expired.length) {
          await pool.query(
            'DELETE FROM device_push_tokens WHERE service=$1 AND token=ANY($2::text[])',
            [service, expired],
          );
        }
        if (sent.failureCount) app.log.warn({ failed: sent.failureCount }, 'Push delivery failed');
      }
    } catch {
      app.log.warn('Push delivery unavailable');
    }
  };
}

function initializeFirebase() {
  const raw = process.env.FIREBASE_SERVICE_ACCOUNT_JSON;
  if (raw?.trim()) {
    return initializeApp({ credential: cert(JSON.parse(raw)) });
  }
  return initializeApp();
}
