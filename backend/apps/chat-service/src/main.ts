import {
  AppError,
  createPool,
  registerPush,
  createService,
  databaseUrl,
  env,
  envInt,
  listen,
  migrate,
  requireAuth,
} from '@maekel/shared';
import { z } from 'zod';

const port = envInt('CHAT_PORT', 3005);
const pool = createPool(databaseUrl('maekel_chat'));
const marketUrl = env('MARKET_URL', 'http://127.0.0.1:3002');

async function boot() {
  await migrate(pool, [
    `CREATE TABLE IF NOT EXISTS threads (
      id UUID PRIMARY KEY,
      ad_id UUID NOT NULL,
      buyer_id UUID NOT NULL,
      seller_id UUID NOT NULL,
      updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      UNIQUE (ad_id, buyer_id)
    )`,
    `CREATE TABLE IF NOT EXISTS messages (
      id UUID PRIMARY KEY,
      thread_id UUID NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
      sender_id TEXT NOT NULL,
      body TEXT NOT NULL,
      sent_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE messages ADD COLUMN IF NOT EXISTS read_at timestamptz`,
    `CREATE INDEX IF NOT EXISTS messages_thread_sent_idx ON messages (thread_id, sent_at DESC, id DESC)`,
  ]);

  const app = await createService({ name: 'chat-service', port });

  const notify = await registerPush(app, pool, 'chat');
  app.post('/v1/chat/threads', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({
        adId: z.string().uuid(),
        buyerId: z.string().uuid(),
        sellerId: z.string().uuid(),
      })
      .parse(req.body ?? {});

    if (body.buyerId !== user.sub || body.sellerId === user.sub) {
      throw new AppError('Only buyers can start a conversation', 403, 'forbidden');
    }
    const listing = await fetch(`${marketUrl}/v1/market/ads/${body.adId}`);
    if (listing.status === 404) throw new AppError('Listing not found', 404, 'not_found');
    if (!listing.ok) throw new AppError('Listing unavailable', 502, 'market_unavailable');
    const { sellerId } = await listing.json() as { sellerId: string };
    if (sellerId !== body.sellerId) {
      throw new AppError('Listing seller does not match', 400, 'invalid_seller');
    }

    await pool.query(
      `WITH created AS (
         INSERT INTO threads (id, ad_id, buyer_id, seller_id) VALUES ($1,$2,$3,$4)
         ON CONFLICT (ad_id, buyer_id) DO NOTHING RETURNING id
       )
       INSERT INTO messages (id, thread_id, sender_id, body)
       SELECT $5, id, 'system', $6 FROM created`,
      [
        crypto.randomUUID(), body.adId, user.sub, sellerId, crypto.randomUUID(),
        'Safety tip: Meet in a public place. Inspect before you pay. Maekel never asks for fees via chat.',
      ],
    );
    const res = await pool.query(
      `SELECT * FROM threads WHERE ad_id = $1 AND buyer_id = $2 AND seller_id = $3`,
      [body.adId, user.sub, sellerId],
    );
    if (!res.rowCount) throw new AppError('Thread not found', 404, 'not_found');
    return mapThread(res.rows[0]);
  });

  app.get('/v1/chat/threads', async (req) => {
    const user = requireAuth(req);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { updatedAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid thread cursor', 400, 'validation_error'); }
      if (!cursor?.updatedAt || !cursor.id) throw new AppError('Invalid thread cursor', 400, 'validation_error');
    }
    const params: unknown[] = [user.sub];
    let after = '';
    if (cursor) {
      params.push(cursor.updatedAt, cursor.id);
      after = `AND (t.updated_at, t.id) < ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT t.*, latest.body AS last_message, (SELECT count(*)::int FROM messages m WHERE m.thread_id=t.id AND m.sender_id <> $1::uuid::text AND m.sender_id <> 'system' AND m.read_at IS NULL) AS unread FROM threads t
       LEFT JOIN LATERAL (
         SELECT body FROM messages WHERE thread_id = t.id AND sender_id <> 'system'
         ORDER BY sent_at DESC, id DESC LIMIT 1
       ) latest ON TRUE
       WHERE (t.buyer_id = $1 OR t.seller_id = $1) ${after}
       ORDER BY t.updated_at DESC, t.id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const last = rows.at(-1);
    return { items: rows.map(mapThread), next: hasMore && last ? Buffer.from(JSON.stringify({ updatedAt: last.updated_at, id: last.id })).toString('base64url') : null };
  });

  app.get('/v1/chat/threads/:id/messages', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    await requireParticipant(id, user.sub);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(50), cursor: z.string().optional(), read: z.string().optional() }).parse(req.query ?? {});
    let cursor: { sentAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid message cursor', 400, 'validation_error'); }
      if (!cursor?.sentAt || !cursor.id) throw new AppError('Invalid message cursor', 400, 'validation_error');
    }
    const params: unknown[] = [id];
    let before = '';
    if (cursor) {
      params.push(cursor.sentAt, cursor.id);
      before = `AND (sent_at, id) < ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM messages WHERE thread_id = $1 ${before} ORDER BY sent_at DESC, id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const oldest = rows.at(-1);
    if (q.read === 'true' && rows.length) {
      await pool.query(`UPDATE messages SET read_at=NOW() WHERE thread_id=$1 AND sender_id <> $2 AND sender_id <> 'system' AND read_at IS NULL AND id=ANY($3::uuid[])`,
        [id,user.sub,rows.map(m => m.id)]);
    }
    return {
      items: [...rows].reverse().map((m) => ({
        id: m.id,
        threadId: m.thread_id,
        senderId: m.sender_id,
        body: m.body,
        sentAt: m.sent_at,
        read: m.read_at != null,
      })),
      next: hasMore && oldest ? Buffer.from(JSON.stringify({ sentAt: oldest.sent_at, id: oldest.id })).toString('base64url') : null,
    };
  });

  app.post('/v1/chat/threads/:id/messages', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const body = z.object({ body: z.string().trim().min(1) }).parse(req.body ?? {});
    const thread = await requireParticipant(id, user.sub);

    const msgId = crypto.randomUUID();
    await pool.query(
      `INSERT INTO messages (id, thread_id, sender_id, body) VALUES ($1,$2,$3,$4)`,
      [msgId, id, user.sub, body.body.trim()],
    );
    await pool.query(`UPDATE threads SET updated_at = NOW() WHERE id = $1`, [id]);

    void notify(user.sub === thread.buyer_id ? thread.seller_id : thread.buyer_id, 'New marketplace message');
    return {
      id: msgId,
      threadId: id,
      senderId: user.sub,
      body: body.body.trim(),
      sentAt: new Date().toISOString(),
    };
  });

  await listen(app, port);
}

async function requireParticipant(threadId: string, userId: string) {
  const result = await pool.query(
    `SELECT buyer_id,seller_id FROM threads WHERE id = $1 AND (buyer_id = $2 OR seller_id = $2)`,
    [threadId, userId],
  );
  if (!result.rowCount) throw new AppError('Thread not found', 404, 'not_found');
  return result.rows[0];
}

function mapThread(row: Record<string, unknown>) {
  return {
    id: row.id,
    adId: row.ad_id,
    buyerId: row.buyer_id,
    sellerId: row.seller_id,
    unread: row.unread ?? 0,
    updatedAt: row.updated_at,
    lastMessage: row.last_message,
  };
}

boot().catch((err) => {
  console.error(err);
  process.exit(1);
});
