import multipart from '@fastify/multipart';
import crypto from 'node:crypto';
import {
  AppError,
  createPool,
  registerPush,
  createService,
  databaseUrl,
  ensureDatabase,
  env,
  envInt,
  listen,
  migrate,
  requireAuth,
  requireRole,
} from '@maekel/shared';
import { z } from 'zod';

const port = envInt('EVENTS_PORT', 3007);
const publicApiBase = env(
  'PUBLIC_API_BASE',
  `http://127.0.0.1:${envInt('GATEWAY_PORT', 8080)}`,
);
let pool: ReturnType<typeof createPool>;

const opsStaff = ['events_ops', 'platform_admin'] as const;

const ADDIS_SUBCITIES = [
  'Bole',
  'Kirkos',
  'Yeka',
  'Lideta',
  'Nifas Silk',
  'Addis Ketema',
  'Arada',
  'Gulele',
] as const;

const eventStatusSchema = z.enum([
  'draft',
  'pending',
  'approved',
  'rejected',
  'returned',
  'cancelled',
  'ended',
]);

const paymentModeSchema = z.enum(['free', 'pay_at_door', 'prepaid']);
const mediaIdSchema = z.string().regex(/^[a-f0-9-]+\.(jpg|png|webp|gif)$/i);
const licenceIdsSchema = z.array(mediaIdSchema).max(8);
const supportedImages = new Set(['image/jpeg', 'image/png', 'image/webp', 'image/gif']);

type EventDb = Pick<typeof pool, 'query'>;

async function transaction<T>(run: (db: EventDb) => Promise<T>): Promise<T> {
  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    const result = await run(db);
    await db.query('COMMIT');
    return result;
  } catch (error) {
    await db.query('ROLLBACK');
    throw error;
  } finally {
    db.release();
  }
}

async function lockEvent(db: EventDb, id: string) {
  const result = await db.query(
    `SELECT e.*, o.suspended_at FROM events e JOIN organizers o ON o.id = e.organizer_id
     WHERE e.id = $1 FOR UPDATE OF e`,
    [id],
  );
  const event = result.rows[0];
  if (!event) throw new AppError('Event not found', 404, 'not_found');
  return event;
}

async function assertMedia(db: EventDb, owner: string, scope: string, ids: string[]) {
  if (!ids.length) return;
  const result = await db.query(
    `SELECT id FROM media_objects WHERE owner_id = $1 AND scope = $2 AND id = ANY($3)`,
    [owner, scope, ids],
  );
  if (result.rowCount !== new Set(ids).size) {
    throw new AppError('Invalid screenshot attachment', 400, 'invalid_media');
  }
}

async function boot() {
  await ensureDatabase('maekel_events');
  pool = createPool(databaseUrl('maekel_events'));
  await migrate(pool, [
    `CREATE TABLE IF NOT EXISTS categories (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      icon_name TEXT NOT NULL DEFAULT 'event'
    )`,
    `CREATE TABLE IF NOT EXISTS organizers (
      id UUID PRIMARY KEY,
      phone_e164 TEXT NOT NULL,
      display_name TEXT NOT NULL DEFAULT '',
      suspended_at TIMESTAMPTZ,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE TABLE IF NOT EXISTS events (
      id UUID PRIMARY KEY,
      organizer_id UUID NOT NULL REFERENCES organizers(id),
      category_id TEXT NOT NULL REFERENCES categories(id),
      title TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      venue_name TEXT NOT NULL,
      venue_address TEXT NOT NULL DEFAULT '',
      subcity TEXT NOT NULL,
      starts_at TIMESTAMPTZ NOT NULL,
      ends_at TIMESTAMPTZ,
      capacity INT NOT NULL CHECK (capacity > 0),
      price_etb INT NOT NULL DEFAULT 0 CHECK (price_etb >= 0),
      payment_mode TEXT NOT NULL DEFAULT 'free'
        CHECK (payment_mode IN ('free', 'pay_at_door')),
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('draft','pending','approved','rejected','cancelled','ended')),
      cover_url TEXT,
      check_in_code TEXT NOT NULL,
      rejection_reason TEXT,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE INDEX IF NOT EXISTS events_status_starts_idx
      ON events (status, starts_at)`,
    `CREATE INDEX IF NOT EXISTS events_organizer_idx ON events (organizer_id)`,
    `CREATE TABLE IF NOT EXISTS tickets (
      id UUID PRIMARY KEY,
      event_id UUID NOT NULL REFERENCES events(id) ON DELETE CASCADE,
      user_id UUID NOT NULL,
      qty INT NOT NULL DEFAULT 1 CHECK (qty > 0),
      status TEXT NOT NULL DEFAULT 'reserved'
        CHECK (status IN ('reserved', 'checked_in', 'cancelled')),
      ticket_code TEXT NOT NULL UNIQUE,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE INDEX IF NOT EXISTS tickets_user_idx ON tickets (user_id)`,
    `CREATE INDEX IF NOT EXISTS tickets_event_idx ON tickets (event_id)`,
    `ALTER TABLE tickets ADD COLUMN IF NOT EXISTS guest_codes text[] NOT NULL DEFAULT '{}',
       ADD COLUMN IF NOT EXISTS admitted text[] NOT NULL DEFAULT '{}',
       ADD COLUMN IF NOT EXISTS review text`,
    `UPDATE tickets t SET guest_codes = ARRAY(SELECT upper(left(replace(gen_random_uuid()::text,'-',''),16))
       FROM generate_series(2,t.qty)) WHERE qty > 1 AND cardinality(guest_codes)=0`,
    `ALTER TABLE tickets ADD COLUMN IF NOT EXISTS door_id TEXT`,
    `ALTER TABLE tickets ADD COLUMN IF NOT EXISTS checked_in_at TIMESTAMPTZ`,
    `ALTER TABLE tickets ADD COLUMN IF NOT EXISTS checked_in_by UUID`,
    `ALTER TABLE events ADD COLUMN IF NOT EXISTS image_urls TEXT[] NOT NULL DEFAULT '{}'`,
    // Survive Render ephemeral disk: store event photos in Postgres BYTEA.
    `CREATE TABLE IF NOT EXISTS media_objects (
      id TEXT PRIMARY KEY,
      content_type TEXT NOT NULL,
      bytes BYTEA NOT NULL,
      byte_len INT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE events DROP CONSTRAINT IF EXISTS events_payment_mode_check,
       ADD CONSTRAINT events_payment_mode_check CHECK (payment_mode IN ('free', 'pay_at_door', 'prepaid')),
       DROP CONSTRAINT IF EXISTS events_status_check,
       ADD CONSTRAINT events_status_check CHECK (status IN ('draft','pending','approved','rejected','returned','cancelled','ended')),
       ADD COLUMN IF NOT EXISTS licence_ids TEXT[] NOT NULL DEFAULT '{}'`,
    `ALTER TABLE tickets DROP CONSTRAINT IF EXISTS tickets_event_id_user_id_key,
       DROP CONSTRAINT IF EXISTS tickets_status_check,
       ADD CONSTRAINT tickets_status_check CHECK (status IN ('pending','reserved','checked_in','cancelled'))`,
    `CREATE UNIQUE INDEX IF NOT EXISTS tickets_active_reservation_idx
       ON tickets (event_id, user_id) WHERE status <> 'cancelled'`,
    `ALTER TABLE media_objects ADD COLUMN IF NOT EXISTS owner_id UUID,
       ADD COLUMN IF NOT EXISTS scope TEXT NOT NULL DEFAULT 'public'`,
    `CREATE TABLE IF NOT EXISTS reservation_messages (
      id UUID PRIMARY KEY,
      ticket_id UUID NOT NULL REFERENCES tickets(id) ON DELETE CASCADE,
      sender_id UUID NOT NULL,
      body TEXT NOT NULL,
      media_id TEXT UNIQUE REFERENCES media_objects(id),
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE reservation_messages ADD COLUMN IF NOT EXISTS read_at timestamptz`,
    `CREATE INDEX IF NOT EXISTS reservation_messages_ticket_idx
       ON reservation_messages (ticket_id, created_at, id)`,
    `CREATE TABLE IF NOT EXISTS host_reports (
      id UUID PRIMARY KEY,
      event_id UUID NOT NULL REFERENCES events(id),
      reporter_id UUID NOT NULL,
      reason TEXT NOT NULL,
      action TEXT CHECK (action IN ('warn','suspend','dismiss')),
      resolution_note TEXT,
      resolved_by UUID,
      resolved_at TIMESTAMPTZ,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE UNIQUE INDEX IF NOT EXISTS host_reports_open_idx
       ON host_reports (event_id, reporter_id) WHERE action IS NULL`,
  ]);
  await seed();

  const app = await createService({
    name: 'events-service',
    port,
    bodyLimit: 12 * 1024 * 1024,
  });

  await app.register(multipart, {
    limits: {
      fileSize: 8 * 1024 * 1024,
      files: 1,
    },
  });

  const notify = await registerPush(app, pool, 'events');
  app.post('/v1/events/media', async (req) => {
    const user = requireAuth(req);
    const { scope } = z.object({
      scope: z.enum(['public', 'licence', 'payment']).default('public'),
    }).parse(req.query);
    const file = await req.file();
    if (!file) {
      throw new AppError('No file uploaded', 400, 'validation_error');
    }
    const mime = file.mimetype || '';
    if (!supportedImages.has(mime)) {
      throw new AppError('Only image uploads are allowed', 400, 'invalid_media');
    }
    const bytes = await file.toBuffer();
    if (file.file.truncated) {
      throw new AppError('File too large (max 8MB)', 413, 'file_too_large');
    }
    const ext = extensionForMime(mime);
    const id = crypto.randomUUID();
    const filename = `${id}${ext}`;
    await pool.query(
      `INSERT INTO media_objects (id, content_type, bytes, byte_len, owner_id, scope)
       VALUES ($1,$2,$3,$4,$5,$6)`,
      [filename, mime, bytes, bytes.length, user.sub, scope],
    );
    return {
      id: filename,
      url: scope === 'public' ? `${publicApiBase}/v1/events/media/files/${filename}` : undefined,
      contentType: mime,
    };
  });

  app.get('/v1/events/media/files/:filename', async (req, reply) => {
    const { filename } = req.params as { filename: string };
    if (!/^[a-f0-9-]+\.(jpe?g|png|webp|gif)$/i.test(filename)) {
      throw new AppError('Invalid media path', 400, 'validation_error');
    }
    const res = await pool.query(
      `SELECT content_type, bytes FROM media_objects WHERE id = $1 AND scope = 'public'`,
      [filename],
    );
    if (!res.rowCount) {
      throw new AppError('Media not found', 404, 'not_found');
    }
    const row = res.rows[0] as { content_type: string; bytes: Buffer };
    reply.header('Cache-Control', 'public, max-age=86400');
    return reply.type(row.content_type).send(row.bytes);
  });

  app.get('/v1/events/media/private/:filename', async (req, reply) => {
    const user = requireAuth(req);
    const { filename } = z.object({ filename: mediaIdSchema }).parse(req.params);
    const isOps = opsStaff.some((role) => user.roles.includes(role));
    const result = await pool.query(
      `SELECT m.content_type, m.bytes FROM media_objects m
       WHERE m.id = $1 AND (
         (m.scope = 'licence' AND (m.owner_id = $2 OR ($3 AND EXISTS (
           SELECT 1 FROM events e WHERE m.id = ANY(e.licence_ids)
         ))))
         OR (m.scope = 'payment' AND EXISTS (
           SELECT 1 FROM reservation_messages rm
           JOIN tickets t ON t.id = rm.ticket_id
           JOIN events e ON e.id = t.event_id
           WHERE rm.media_id = m.id AND $2 IN (t.user_id, e.organizer_id)
         ))
       )`,
      [filename, user.sub, isOps],
    );
    const row = result.rows[0];
    if (!row) throw new AppError('Media not found', 404, 'not_found');
    return reply.header('Cache-Control', 'private, no-store')
      .header('X-Content-Type-Options', 'nosniff').type(row.content_type).send(row.bytes);
  });

  app.get('/v1/events/categories', async () => {
    const res = await pool.query(
      `SELECT id, name, icon_name FROM categories ORDER BY name`,
    );
    return {
      items: res.rows.map((r) => ({
        id: r.id,
        name: r.name,
        iconName: r.icon_name,
      })),
    };
  });

  app.get('/v1/events/subcities', async () => ({
    items: [...ADDIS_SUBCITIES],
  }));

  app.get('/v1/events/events', async (req) => {
    const q = z
      .object({
        query: z.string().optional(),
        categoryId: z.string().optional(),
        subcity: z.string().optional(),
        from: z.string().optional(),
        to: z.string().optional(),
        limit: z.coerce.number().int().min(1).max(100).default(24),
        cursor: z.string().optional(),
      })
      .parse(req.query ?? {});

    // Browse: live/upcoming only — hide past-dated events.
    const clauses = [
      `e.status = 'approved'`,
      `COALESCE(e.ends_at, e.starts_at) >= NOW()`,
    ];
    const params: unknown[] = [];
    if (q.categoryId) {
      params.push(q.categoryId);
      clauses.push(`e.category_id = $${params.length}`);
    }
    if (q.subcity) {
      params.push(q.subcity);
      clauses.push(`e.subcity = $${params.length}`);
    }
    if (q.query?.trim()) {
      params.push(`%${q.query.trim()}%`);
      clauses.push(
        `(e.title ILIKE $${params.length} OR e.venue_name ILIKE $${params.length} OR e.description ILIKE $${params.length})`,
      );
    }
    if (q.from) {
      params.push(q.from);
      clauses.push(`e.starts_at >= $${params.length}::timestamptz`);
    }
    if (q.to) {
      params.push(q.to);
      clauses.push(`e.starts_at <= $${params.length}::timestamptz`);
    }
    if (q.cursor) {
      let cursor: { createdAt?: string; id?: string };
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid event cursor', 400, 'validation_error'); }
      if (!cursor.createdAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.createdAt).success)
        throw new AppError('Invalid event cursor', 400, 'validation_error');
      params.push(cursor.createdAt, cursor.id);
      clauses.push(`(e.created_at, e.id) < ($${params.length - 1}::timestamptz, $${params.length})`);
    }
    params.push(q.limit + 1);

    const res = await pool.query(
      `SELECT e.*, o.display_name AS organizer_name, o.phone_e164 AS organizer_phone,
              c.name AS category_name,
              COALESCE((
                SELECT SUM(t.qty) FROM tickets t
                WHERE t.event_id = e.id AND t.status <> 'cancelled'
              ), 0)::int AS tickets_sold
       FROM events e
       JOIN organizers o ON o.id = e.organizer_id
       JOIN categories c ON c.id = e.category_id
       WHERE ${clauses.join(' AND ')}
         AND o.suspended_at IS NULL
       ORDER BY e.created_at DESC, e.id DESC
         LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const last = rows.at(-1);
    return {
      items: rows.map((r) => mapEvent(r)),
      next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null,
    };
  });

  app.get('/v1/events/events/:id', async (req) => {
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const event = await getEventRow(id);
    if (!event) throw new AppError('Event not found', 404, 'not_found');
    if (
      event.status !== 'approved' &&
      event.status !== 'cancelled' &&
      event.status !== 'ended'
    ) {
      // Non-public statuses only for organizer / ops (optional auth).
      try {
        const user = requireAuth(req);
        const isOps = opsStaff.some((r) => user.roles.includes(r));
        if (event.organizer_id !== user.sub && !isOps) {
          throw new AppError('Event not found', 404, 'not_found');
        }
      } catch (e) {
        if (e instanceof AppError && e.code === 'not_found') throw e;
        throw new AppError('Event not found', 404, 'not_found');
      }
    }
    return mapEvent(event);
  });

  app.post('/v1/events/events', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({
        categoryId: z.string().min(1),
        title: z.string().min(3).max(120),
        description: z.string().max(4000).default(''),
        venueName: z.string().min(2).max(160),
        venueAddress: z.string().max(300).default(''),
        subcity: z.string().min(2),
        startsAt: z.string().min(4),
        endsAt: z.string().optional().nullable(),
        capacity: z.number().int().min(1).max(50000),
        priceEtb: z.number().int().min(0).max(1_000_000).default(0),
        paymentMode: paymentModeSchema.default('free'),
        coverUrl: z.string().url().optional().nullable(),
        imageUrls: z.array(z.string().url()).max(8).optional(),
        licenceIds: licenceIdsSchema.optional(),
      })
      .parse(req.body ?? {});

    const organizer = await ensureOrganizer(user.sub, user.phone);
    await assertCategory(body.categoryId);
    validatePayment(body.priceEtb, body.paymentMode);
    const licenceIds = [...new Set(body.licenceIds ?? [])];
    await assertMedia(pool, user.sub, 'licence', licenceIds);

    const imageUrls = normalizeImageUrls(body.imageUrls, body.coverUrl);
    const id = crypto.randomUUID();
    const checkInCode = randomCode(6);
    const res = await pool.query(
      `INSERT INTO events (
         id, organizer_id, category_id, title, description,
         venue_name, venue_address, subcity, starts_at, ends_at,
         capacity, price_etb, payment_mode, status, cover_url, image_urls, check_in_code, licence_ids
       ) SELECT $1,$2,$3,$4,$5,$6,$7,$8,$9::timestamptz,$10::timestamptz,
         $11,$12,$13,'pending',$14,$15,$16,$17
       FROM organizers WHERE id = $2 AND suspended_at IS NULL
       RETURNING *`,
      [
        id,
        organizer.id,
        body.categoryId,
        body.title.trim(),
        body.description.trim(),
        body.venueName.trim(),
        body.venueAddress.trim(),
        body.subcity,
        body.startsAt,
        body.endsAt ?? null,
        body.capacity,
        body.priceEtb,
        body.paymentMode,
        imageUrls[0] ?? null,
        imageUrls,
        checkInCode,
        licenceIds,
      ],
    );
    if (!res.rowCount) throw new AppError('Organizer suspended', 403, 'suspended');
    void notify('ops', 'Event awaiting review');
    return mapEvent(await enrichEvent(res.rows[0]), {
      includeCheckInCode: true,
      includeLicence: true,
    });
  });

  app.patch('/v1/events/events/:id', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const body = z
      .object({
        categoryId: z.string().min(1).optional(),
        title: z.string().min(3).max(120).optional(),
        description: z.string().max(4000).optional(),
        venueName: z.string().min(2).max(160).optional(),
        venueAddress: z.string().max(300).optional(),
        subcity: z.string().min(2).optional(),
        startsAt: z.string().min(4).optional(),
        endsAt: z.string().optional().nullable(),
        capacity: z.number().int().min(1).max(50000).optional(),
        priceEtb: z.number().int().min(0).max(1_000_000).optional(),
        paymentMode: paymentModeSchema.optional(),
        coverUrl: z.string().url().optional().nullable(),
        imageUrls: z.array(z.string().url()).max(8).optional(),
        licenceIds: licenceIdsSchema.optional(),
      })
      .parse(req.body ?? {});

    const row = await transaction(async (db) => {
      const existing = await lockEvent(db, id);
      const isOps = opsStaff.some((role) => user.roles.includes(role));
      const isHost = existing.organizer_id === user.sub;
      if (!isHost && !isOps) throw new AppError('Forbidden', 403, 'forbidden');
      if (existing.suspended_at && !isOps) {
        throw new AppError('Organizer suspended', 403, 'suspended');
      }
      if (['cancelled', 'ended'].includes(existing.status)) {
        throw new AppError('This event is closed', 409, 'invalid_status');
      }
      if (body.categoryId) await assertCategory(body.categoryId, db);
      const nextPrice = body.priceEtb ?? existing.price_etb;
      const nextPay = body.paymentMode ?? existing.payment_mode;
      validatePayment(nextPrice, nextPay);
      const sold = await ticketsSold(id, db);
      if (nextPay !== existing.payment_mode || nextPrice !== existing.price_etb) {
        const reservations = await db.query('SELECT 1 FROM tickets WHERE event_id = $1 LIMIT 1', [id]);
        if (reservations.rowCount) {
          throw new AppError('Price and reservation type are fixed once seats are reserved', 409, 'reservations_exist');
        }
      }
      const nextCapacity = body.capacity ?? existing.capacity;
      if (nextCapacity < sold) {
        throw new AppError(`Capacity cannot be below reserved seats (${sold})`, 400, 'capacity');
      }
      const licenceIds = body.licenceIds === undefined
        ? existing.licence_ids as string[]
        : [...new Set(body.licenceIds)];
      if (body.licenceIds !== undefined) {
        await assertMedia(db, existing.organizer_id, 'licence', licenceIds);
      }
      if (existing.status === 'returned' &&
          !licenceIds.some((id) => !existing.licence_ids.includes(id))) {
        throw new AppError('Attach a new business licence screenshot before resubmitting', 400, 'licence_required');
      }

      const imagesProvided =
        body.imageUrls !== undefined || body.coverUrl !== undefined;
      const nextImages = imagesProvided
        ? normalizeImageUrls(
            body.imageUrls ??
              ((existing.image_urls as string[] | null) ?? undefined),
            body.coverUrl,
          )
        : null;

      let nextStatus = existing.status as string;
      const materialEdit =
        body.title != null ||
        body.description != null ||
        body.venueName != null ||
        body.venueAddress != null ||
        body.subcity != null ||
        body.startsAt != null ||
        body.endsAt !== undefined ||
        body.categoryId != null ||
        body.priceEtb != null ||
        body.paymentMode != null ||
        imagesProvided || body.licenceIds !== undefined;
      if (existing.status === 'returned') nextStatus = 'pending';
      if (materialEdit && existing.organizer_id === user.sub && !isOps) {
        if (existing.status === 'approved' || existing.status === 'rejected') {
          nextStatus = 'pending';
        }
      }

      const res = await db.query(
        `UPDATE events SET
           category_id = COALESCE($2, category_id),
           title = COALESCE($3, title),
           description = COALESCE($4, description),
           venue_name = COALESCE($5, venue_name),
           venue_address = COALESCE($6, venue_address),
           subcity = COALESCE($7, subcity),
           starts_at = COALESCE($8::timestamptz, starts_at),
           ends_at = CASE WHEN $9::boolean THEN $10::timestamptz ELSE ends_at END,
           capacity = COALESCE($11, capacity),
           price_etb = COALESCE($12, price_etb),
           payment_mode = COALESCE($13, payment_mode),
           cover_url = CASE WHEN $14::boolean THEN $15 ELSE cover_url END,
           image_urls = CASE WHEN $14::boolean THEN $16 ELSE image_urls END,
           status = $17,
           licence_ids = $18,
           rejection_reason = CASE WHEN status = 'returned' THEN NULL ELSE rejection_reason END,
           updated_at = NOW()
         WHERE id = $1
         RETURNING *`,
        [
          id,
          body.categoryId ?? null,
          body.title?.trim() ?? null,
          body.description?.trim() ?? null,
          body.venueName?.trim() ?? null,
          body.venueAddress?.trim() ?? null,
          body.subcity ?? null,
          body.startsAt ?? null,
          body.endsAt !== undefined,
          body.endsAt ?? null,
          body.capacity ?? null,
          body.priceEtb ?? null,
          body.paymentMode ?? null,
          imagesProvided,
          nextImages?.[0] ?? null,
          nextImages ?? [],
          nextStatus,
          licenceIds,
        ],
      );
      return res.rows[0];
    });
    if (row.status === 'pending') void notify('ops', 'Event awaiting review');
    return mapEvent(await enrichEvent(row), { includeLicence: true });
  });

  app.patch('/v1/events/events/:id/status', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const body = z.object({
      status: eventStatusSchema,
      reason: z.string().trim().max(500).optional(),
    }).parse(req.body ?? {});
    const isOps = opsStaff.some((role) => user.roles.includes(role));

    const row = await transaction(async (db) => {
      const event = await lockEvent(db, id);
      if (!isOps && event.organizer_id !== user.sub) {
        throw new AppError('Forbidden', 403, 'forbidden');
      }
      const status = body.status;
      const review = ['approved', 'rejected', 'returned'].includes(status);
      if (review) requireRole(user, [...opsStaff]);
      const valid = review
        ? event.status === 'pending'
        : status === 'cancelled'
          ? ['pending', 'approved', 'returned'].includes(event.status)
          : status === 'ended' && event.status === 'approved';
      if (!valid) throw new AppError('Invalid status transition', 409, 'invalid_status');
      if (status === 'approved' && event.suspended_at) {
        throw new AppError('Organizer suspended', 403, 'suspended');
      }
      if (!isOps && event.payment_mode === 'prepaid') {
        throw new AppError('Events Ops must cancel or complete prepaid events', 403, 'prepaid_event');
      }
      if (status === 'ended' && new Date(event.ends_at ?? event.starts_at).getTime() > Date.now()) {
        throw new AppError('Only past events can be completed', 409, 'event_not_past');
      }
      const res = await db.query(
        `UPDATE events SET status = $2, rejection_reason = $3, updated_at = NOW()
         WHERE id = $1 RETURNING *`,
        [id, status, status === 'returned'
          ? body.reason || 'Upload business licence screenshots and resubmit.'
          : body.reason ?? null],
      );
      return res.rows[0];
    });
    if (row.status === 'pending') void notify('ops', 'Event awaiting review');
    return mapEvent(await enrichEvent(row), { includeLicence: true });
  });

  app.get('/v1/events/my-events', async (req) => {
    const user = requireAuth(req);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid event cursor', 400, 'validation_error'); }
      if (!cursor?.createdAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.createdAt).success) throw new AppError('Invalid event cursor', 400, 'validation_error');
    }
    const organizer = await ensureOrganizer(user.sub, user.phone);
    const warning = await pool.query(
      `SELECT r.resolution_note FROM host_reports r JOIN events e ON e.id = r.event_id
       WHERE e.organizer_id = $1 AND r.action = 'warn'
       ORDER BY r.resolved_at DESC LIMIT 1`,
      [user.sub],
    );
    const params: unknown[] = [user.sub];
    let after = '';
    if (cursor) {
      params.push(cursor.createdAt, cursor.id);
      after = `AND (e.created_at, e.id) < ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT e.*, o.display_name AS organizer_name, o.phone_e164 AS organizer_phone,
              c.name AS category_name,
              COALESCE((
                SELECT SUM(t.qty) FROM tickets t
                WHERE t.event_id = e.id AND t.status <> 'cancelled'
              ), 0)::int AS tickets_sold
       FROM events e
       JOIN organizers o ON o.id = e.organizer_id
       JOIN categories c ON c.id = e.category_id
       WHERE e.organizer_id = $1 ${after}
       ORDER BY e.created_at DESC, e.id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const last = rows.at(-1);
    return {
      items: rows.map((r) => mapEvent(r, { includeCheckInCode: true, includeLicence: true })),
      next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null,
      warning: warning.rows[0]?.resolution_note ?? null,
      suspended: !!organizer.suspended_at,
    };
  });

  app.get('/v1/events/my-tickets', async (req) => {
    const user = requireAuth(req);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { startsAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid ticket cursor', 400, 'validation_error'); }
      if (!cursor?.startsAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.startsAt).success) throw new AppError('Invalid ticket cursor', 400, 'validation_error');
    }
    const params: unknown[] = [user.sub];
    let after = '';
    if (cursor) {
      params.push(cursor.startsAt, cursor.id);
      after = `AND (e.starts_at, t.id) > ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT t.*, (SELECT count(*)::int FROM reservation_messages m WHERE m.ticket_id=t.id AND m.sender_id<>t.user_id AND m.read_at IS NULL) AS unread, e.title, e.venue_name, e.subcity, e.starts_at, e.status AS event_status,
              e.price_etb, e.payment_mode, e.check_in_code AS event_check_in_code
       FROM tickets t
       JOIN events e ON e.id = t.event_id
       WHERE t.user_id = $1 AND t.status <> 'cancelled' ${after}
       ORDER BY e.starts_at ASC, t.id ASC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const last = rows.at(-1);
    return {
      items: rows.map((r) => ({
        id: r.id,
        eventId: r.event_id,
        userId: r.user_id,
        qty: r.qty,
        guestCodes: r.status === 'pending' ? [] : r.guest_codes,
        admitted: r.status === 'checked_in' ? [r.ticket_code, ...r.guest_codes] : r.admitted,
        review: r.review,
        unread: r.unread,
        status: r.status,
        ticketCode: r.status === 'pending' ? '' : r.ticket_code,
        createdAt: r.created_at,
        eventTitle: r.title,
        venueName: r.venue_name,
        subcity: r.subcity,
        startsAt: r.starts_at,
        eventStatus: r.event_status,
        priceEtb: r.price_etb,
        paymentMode: r.payment_mode,
      })),
      next: hasMore && last ? Buffer.from(JSON.stringify({ startsAt: last.starts_at, id: last.id })).toString('base64url') : null,
    };
  });

  app.post('/v1/events/events/:id/rsvp', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const body = z
      .object({ qty: z.number().int().min(1).max(20).default(1) })
      .parse(req.body ?? {});

    const row = await transaction(async (db) => {
      const event = await lockEvent(db, id);
      if (event.status !== 'approved' || event.suspended_at ||
          new Date(event.ends_at ?? event.starts_at).getTime() <= Date.now()) {
        throw new AppError('Event is not open for RSVP', 400, 'not_open');
      }
      if (event.organizer_id === user.sub) {
        throw new AppError('Organizers cannot RSVP to their own event', 400, 'own_event');
      }
      const existing = await db.query(
        `SELECT 1 FROM tickets WHERE event_id = $1 AND user_id = $2 AND status <> 'cancelled'`,
        [id, user.sub],
      );
      if (existing.rowCount) {
        throw new AppError('Already RSVPed', 409, 'already_rsvped');
      }
      if (await ticketsSold(id, db) + body.qty > event.capacity) {
        throw new AppError('Sold out', 409, 'sold_out');
      }

      const result = await db.query(
        `INSERT INTO tickets (id, event_id, user_id, qty, status, ticket_code, guest_codes)
         VALUES ($1,$2,$3,$4,$5,$6,ARRAY(SELECT upper(left(replace(gen_random_uuid()::text,'-',''),16)) FROM generate_series(2,$4::int)))
         RETURNING *`,
        [crypto.randomUUID(), id, user.sub, body.qty,
          event.payment_mode === 'prepaid' ? 'pending' : 'reserved', `MK-${randomCode(8)}`],
      );
      return result.rows[0];
    });
    return {
      id: row.id,
      eventId: row.event_id,
      userId: row.user_id,
      qty: row.qty,
      status: row.status,
      ticketCode: row.status === 'pending' ? '' : row.ticket_code,
      createdAt: row.created_at,
    };
  });

  app.post('/v1/events/events/:id/cancel-rsvp', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const res = await pool.query(
      `UPDATE tickets SET status = 'cancelled'
       WHERE event_id = $1 AND user_id = $2 AND status IN ('pending', 'reserved') AND cardinality(admitted)=0
       RETURNING *`,
      [id, user.sub],
    );
    if (!res.rowCount) {
      throw new AppError('No active RSVP', 404, 'not_found');
    }
    return { ok: true };
  });

  app.get('/v1/events/events/:id/attendees', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const event = await getEventRow(id);
    if (!event) throw new AppError('Event not found', 404, 'not_found');
    const isOps = opsStaff.some((r) => user.roles.includes(r));
    if (event.organizer_id !== user.sub && !isOps) {
      throw new AppError('Forbidden', 403, 'forbidden');
    }
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(50), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid attendee cursor', 400, 'validation_error'); }
      if (!cursor?.createdAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.createdAt).success) throw new AppError('Invalid attendee cursor', 400, 'validation_error');
    }
    const params: unknown[] = [id];
    let after = '';
    if (cursor) {
      params.push(cursor.createdAt, cursor.id);
      after = `AND (created_at, id) > ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT t.*, (SELECT count(*)::int FROM reservation_messages m WHERE m.ticket_id=t.id AND m.sender_id=t.user_id AND m.read_at IS NULL) AS unread FROM tickets t
       WHERE event_id = $1 AND status <> 'cancelled' ${after}
       ORDER BY created_at ASC, id ASC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const last = rows.at(-1);
    return {
      items: rows.map((r) => ({
        id: r.id,
        eventId: r.event_id,
        userId: r.user_id,
        qty: r.qty,
        guestCodes: r.status === 'pending' ? [] : r.guest_codes,
        admitted: r.status === 'checked_in' ? [r.ticket_code, ...r.guest_codes] : r.admitted,
        review: r.review,
        unread: r.unread,
        status: r.status,
        ticketCode: r.status === 'pending' ? '' : r.ticket_code,
        doorId: r.door_id ?? null,
        checkedInAt: r.checked_in_at ?? null,
        checkedInBy: r.checked_in_by ?? null,
        createdAt: r.created_at,
      })),
      checkInCode: event.check_in_code,
      ticketsSold: await ticketsSold(id),
      capacity: event.capacity,
      next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null,
    };
  });

  app.post('/v1/events/events/:id/attendees/:ticketId/confirm-payment', async (req) => {
    const user = requireAuth(req);
    const { id, ticketId } = z.object({
      id: z.string().uuid(), ticketId: z.string().uuid(),
    }).parse(req.params);

    await transaction(async (db) => {
      const event = await lockEvent(db, id);
      if (event.organizer_id !== user.sub) throw new AppError('Forbidden', 403, 'forbidden');
      if (event.payment_mode !== 'prepaid' || !['approved', 'ended'].includes(event.status)) {
        throw new AppError('This event cannot accept payment confirmation', 409, 'invalid_status');
      }
      const result = await db.query(
        `UPDATE tickets SET status = 'reserved'
         WHERE id = $1 AND event_id = $2 AND status = 'pending' RETURNING id`,
        [ticketId, id],
      );
      if (!result.rowCount) {
        const existing = await db.query(
          `SELECT 1 FROM tickets WHERE id = $1 AND event_id = $2
           AND status IN ('reserved', 'checked_in')`,
          [ticketId, id],
        );
        if (!existing.rowCount) throw new AppError('No pending reservation', 409, 'invalid_status');
      }
    });
    return { ok: true };
  });

  app.get('/v1/events/reservations/chats', async (req) => {
    const user = requireAuth(req);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { activityAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid chat cursor', 400, 'validation_error'); }
      if (!cursor?.activityAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.activityAt).success) throw new AppError('Invalid chat cursor', 400, 'validation_error');
    }
    const params: unknown[] = [user.sub];
    let after = '';
    const activity = `COALESCE((SELECT max(created_at) FROM reservation_messages m WHERE m.ticket_id=t.id), t.created_at)`;
    if (cursor) {
      params.push(cursor.activityAt, cursor.id);
      after = `AND (${activity}, t.id) < ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const result = await pool.query(
      `SELECT t.id AS ticket_id, t.event_id, e.title AS event_title, ${activity} AS activity_at,
         CASE WHEN e.organizer_id = $1
           THEN 'Attendee ' || LEFT(t.user_id::text, 8)
           ELSE COALESCE(NULLIF(o.display_name, ''), 'Event host')
         END AS participant_name,
         (e.organizer_id = $1) AS is_host,
         (SELECT count(*)::int FROM reservation_messages m
          WHERE m.ticket_id=t.id AND m.sender_id<>$1 AND m.read_at IS NULL) AS unread
       FROM tickets t JOIN events e ON e.id=t.event_id
       JOIN organizers o ON o.id=e.organizer_id
       WHERE t.status <> 'cancelled' AND (t.user_id=$1 OR e.organizer_id=$1) ${after}
       ORDER BY activity_at DESC, t.id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = result.rows.length > q.limit;
    const rows = hasMore ? result.rows.slice(0, q.limit) : result.rows;
    const last = rows.at(-1);
    return {
      items: rows.map((row) => ({
        ticketId: row.ticket_id,
        eventId: row.event_id,
        eventTitle: row.event_title,
        participantName: row.participant_name,
        isHost: row.is_host,
        unread: row.unread,
      })),
      next: hasMore && last ? Buffer.from(JSON.stringify({ activityAt: last.activity_at, id: last.ticket_id })).toString('base64url') : null,
    };
  });

  app.get('/v1/events/reservations/:ticketId/messages', async (req) => {
    const user = requireAuth(req);
    const { ticketId } = z.object({ ticketId: z.string().uuid() }).parse(req.params);
    await requireReservationParticipant(ticketId, user.sub);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(50), cursor: z.string().optional(), read: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid message cursor', 400, 'validation_error'); }
      if (!cursor?.createdAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.createdAt).success) throw new AppError('Invalid message cursor', 400, 'validation_error');
    }
    const params: unknown[] = [ticketId];
    let before = '';
    if (cursor) {
      params.push(cursor.createdAt, cursor.id);
      before = `AND (created_at, id) < ($2::timestamptz, $3)`;
    }
    params.push(q.limit + 1);
    const result = await pool.query(
      `SELECT * FROM reservation_messages WHERE ticket_id = $1 ${before} ORDER BY created_at DESC, id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = result.rows.length > q.limit;
    const rows = hasMore ? result.rows.slice(0, q.limit) : result.rows;
    const oldest = rows.at(-1);
    if (q.read === 'true' && rows.length) {
      await pool.query(`UPDATE reservation_messages SET read_at=NOW() WHERE ticket_id=$1 AND sender_id<>$2 AND read_at IS NULL AND id=ANY($3::uuid[])`,
        [ticketId,user.sub,rows.map(m => m.id)]);
    }
    return {
      items: [...rows].reverse().map(row => ({ ...mapReservationMessage(row), mine: row.sender_id === user.sub })),
      next: hasMore && oldest ? Buffer.from(JSON.stringify({ createdAt: oldest.created_at, id: oldest.id })).toString('base64url') : null,
    };
  });

  app.post('/v1/events/reservations/:ticketId/messages', async (req) => {
    const user = requireAuth(req);
    const { ticketId } = z.object({ ticketId: z.string().uuid() }).parse(req.params);
    const body = z.object({
      text: z.string().trim().max(2000).default(''),
      mediaId: mediaIdSchema.optional(),
    }).refine((msg) => msg.text.length > 0 || msg.mediaId !== undefined).parse(req.body ?? {});

    const recipient = await requireReservationParticipant(ticketId, user.sub);
    if (body.mediaId) await assertMedia(pool, user.sub, 'payment', [body.mediaId]);
    const result = await pool.query(
      `INSERT INTO reservation_messages (id, ticket_id, sender_id, body, media_id)
       VALUES ($1,$2,$3,$4,$5)
       ON CONFLICT (media_id) DO NOTHING RETURNING *`,
      [crypto.randomUUID(), ticketId, user.sub, body.text, body.mediaId ?? null],
    );
    if (result.rowCount) {
      void notify(recipient, 'New reservation message');
      return mapReservationMessage(result.rows[0]);
    }
    const prior = await pool.query(
      `SELECT * FROM reservation_messages WHERE media_id = $1 AND ticket_id = $2 AND sender_id = $3`,
      [body.mediaId, ticketId, user.sub],
    );
    if (!prior.rowCount) throw new AppError('Screenshot is already attached', 409, 'invalid_media');
    return mapReservationMessage(prior.rows[0]);
  });

  app.post('/v1/events/reservations/:ticketId/review', async (req) => {
    const user = requireAuth(req);
    const { ticketId } = z.object({ ticketId: z.string().uuid() }).parse(req.params);
    const { text } = z.object({ text: z.string().trim().min(1).max(1000) }).parse(req.body);
    const result = await pool.query(
      `UPDATE tickets SET review=$3 WHERE id=$1 AND user_id=$2
       AND (status='checked_in' OR cardinality(admitted)>0)`, [ticketId,user.sub,text]);
    if (!result.rowCount) throw new AppError('Check in before reviewing', 403, 'attendance_required');
    return { ok: true };
  });

  app.post('/v1/events/events/:id/report-host', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const { reason } = z.object({ reason: z.string().trim().min(1).max(1000) }).parse(req.body ?? {});
    const result = await pool.query(
      `SELECT organizer_id FROM events WHERE id = $1 AND status IN ('approved','ended','cancelled')`,
      [id],
    );
    if (!result.rowCount) throw new AppError('Event not found', 404, 'not_found');
    if (result.rows[0].organizer_id === user.sub) {
      throw new AppError('You cannot report your own event', 400, 'own_event');
    }
    const report = await pool.query(
      `INSERT INTO host_reports (id, event_id, reporter_id, reason) VALUES ($1,$2,$3,$4)
       ON CONFLICT (event_id, reporter_id) WHERE action IS NULL DO NOTHING`,
      [crypto.randomUUID(), id, user.sub, reason],
    );
    if (report.rowCount) void notify('ops', 'New host report');
    return { ok: true };
  });

  app.post('/v1/events/ops/reports/:id/resolve', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const { action, note } = z.object({
      action: z.enum(['warn', 'suspend', 'dismiss']),
      note: z.string().trim().min(1).max(500).optional(),
    }).parse(req.body ?? {});
    if (action === 'warn' && !note) {
      throw new AppError('Enter a warning for the host', 400, 'validation_error');
    }
    await transaction(async (db) => {
      const result = await db.query(
        `UPDATE host_reports r SET action = $2, resolution_note = $3,
           resolved_by = $4, resolved_at = NOW()
         FROM events e WHERE r.event_id = e.id AND r.id = $1 AND r.action IS NULL
         RETURNING e.organizer_id`,
        [id, action, note ?? null, user.sub],
      );
      if (!result.rowCount) throw new AppError('Open report not found', 404, 'not_found');
      if (action === 'suspend') {
        await db.query(
          `UPDATE organizers SET suspended_at = COALESCE(suspended_at, NOW()) WHERE id = $1`,
          [result.rows[0].organizer_id],
        );
      }
    });
    return { ok: true };
  });

  app.post('/v1/events/events/:id/check-in', async (req) => {
    const user = requireAuth(req);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const body = z
      .object({
        ticketCode: z.string().min(4).optional(),
        ticketId: z.string().uuid().optional(),
        // Per-checker / per-gate label so shared host logins can tell doors apart.
        doorId: z.string().trim().min(1).max(40),
      })
      .parse(req.body ?? {});

    const event = await getEventRow(id);
    if (!event) throw new AppError('Event not found', 404, 'not_found');
    const isOps = opsStaff.some((r) => user.roles.includes(r));
    if (event.organizer_id !== user.sub && !isOps) {
      throw new AppError('Forbidden', 403, 'forbidden');
    }
    if (!['approved', 'ended'].includes(String(event.status))) {
      throw new AppError('Event not check-in ready', 400, 'not_ready');
    }

    const doorId = body.doorId.trim();

    let ticket;
    if (body.ticketId) {
      const res = await pool.query(
        `SELECT * FROM tickets WHERE id = $1 AND event_id = $2`,
        [body.ticketId, id],
      );
      ticket = res.rows[0];
    } else if (body.ticketCode) {
      const res = await pool.query(
        `SELECT * FROM tickets WHERE (ticket_code = $1 OR $1 = ANY(guest_codes)) AND event_id = $2`,
        [body.ticketCode.trim().toUpperCase(), id],
      );
      ticket = res.rows[0];
    } else {
      throw new AppError('ticketCode or ticketId required', 400, 'validation');
    }
    if (!ticket) throw new AppError('Ticket not found', 404, 'not_found');
    if (ticket.status === 'pending') {
      throw new AppError('Payment is still pending', 409, 'payment_pending');
    }
    if (ticket.status === 'cancelled') {
      throw new AppError('Ticket cancelled', 400, 'cancelled');
    }
    if (ticket.status === 'checked_in') {
      return {
        id: ticket.id,
        status: ticket.status,
        doorId: ticket.door_id ?? null,
        checkedInAt: ticket.checked_in_at ?? null,
        alreadyCheckedIn: true,
      };
    }
    const admissionCode = body.ticketId ? ticket.ticket_code : body.ticketCode!.trim().toUpperCase();
    if (ticket.admitted.includes(admissionCode)) return { id: ticket.id, alreadyCheckedIn: true };
    const updated = await pool.query(
      `UPDATE tickets SET
         admitted = array_append(admitted,$4),
         status = CASE WHEN cardinality(admitted)+1 = qty THEN 'checked_in' ELSE 'reserved' END,
         door_id = $2,
         checked_in_at = NOW(),
         checked_in_by = $3
       WHERE id = $1 AND status = 'reserved' AND NOT ($4 = ANY(admitted))
       RETURNING *`,
      [ticket.id, doorId, user.sub, admissionCode],
    );
    if (!updated.rowCount) {
      const current = await pool.query('SELECT status, admitted FROM tickets WHERE id=$1', [ticket.id]);
      if (current.rows[0]?.admitted.includes(admissionCode)) {
        return { id: ticket.id, alreadyCheckedIn: true };
      }
      throw new AppError('Ticket status changed', 409, 'ticket_changed');
    }
    return {
      id: updated.rows[0].id,
      status: updated.rows[0].status,
      doorId: updated.rows[0].door_id,
      checkedInAt: updated.rows[0].checked_in_at,
      checkedInBy: updated.rows[0].checked_in_by,
      alreadyCheckedIn: false,
    };
  });

  app.get('/v1/events/ops/queue', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), pendingCursor: z.string().optional(), liveCursor: z.string().optional(), reportsCursor: z.string().optional() }).parse(req.query ?? {});
    const decode = (raw?: string): { createdAt: string; id: string } | undefined => {
      if (!raw) return undefined;
      try { const value = JSON.parse(Buffer.from(raw, 'base64url').toString('utf8')); if (!value.createdAt || !z.uuid().safeParse(value.id).success) throw new Error(); return value; }
      catch { throw new AppError('Invalid ops cursor', 400, 'validation_error'); }
    };
    const pendingCursor = decode(q.pendingCursor); const liveCursor = decode(q.liveCursor); const reportsCursor = decode(q.reportsCursor);
    const pendingParams: unknown[] = []; let pendingAfter = '';
    if (pendingCursor) { pendingParams.push(pendingCursor.createdAt, pendingCursor.id); pendingAfter = `AND (e.created_at, e.id) > ($1::timestamptz, $2)`; }
    pendingParams.push(q.limit + 1);
    const liveParams: unknown[] = []; let liveAfter = '';
    if (liveCursor) { liveParams.push(liveCursor.createdAt, liveCursor.id); liveAfter = `AND (e.starts_at, e.id) > ($1::timestamptz, $2)`; }
    liveParams.push(q.limit + 1);
    const reportParams: unknown[] = []; let reportAfter = '';
    if (reportsCursor) { reportParams.push(reportsCursor.createdAt, reportsCursor.id); reportAfter = `AND (r.created_at, r.id) > ($1::timestamptz, $2)`; }
    reportParams.push(q.limit + 1);
    const pending = await pool.query(
      `SELECT e.*, o.display_name AS organizer_name, o.phone_e164 AS organizer_phone,
              c.name AS category_name,
              COALESCE((
                SELECT SUM(t.qty) FROM tickets t
                WHERE t.event_id = e.id AND t.status <> 'cancelled'
              ), 0)::int AS tickets_sold
       FROM events e
       JOIN organizers o ON o.id = e.organizer_id
       JOIN categories c ON c.id = e.category_id
       WHERE e.status = 'pending' ${pendingAfter}
       ORDER BY e.created_at ASC, e.id ASC LIMIT $${pendingParams.length}`,
      pendingParams,
    );
    const live = await pool.query(
      `SELECT e.*, o.display_name AS organizer_name, o.phone_e164 AS organizer_phone,
              c.name AS category_name,
              COALESCE((
                SELECT SUM(t.qty) FROM tickets t
                WHERE t.event_id = e.id AND t.status <> 'cancelled'
              ), 0)::int AS tickets_sold
       FROM events e
       JOIN organizers o ON o.id = e.organizer_id
       JOIN categories c ON c.id = e.category_id
       WHERE e.status = 'approved' ${liveAfter}
       ORDER BY e.starts_at ASC, e.id ASC LIMIT $${liveParams.length}`,
      liveParams,
    );
    const reports = await pool.query(
      `SELECT r.id, r.event_id, r.reason, r.created_at, e.title, o.display_name
       FROM host_reports r JOIN events e ON e.id = r.event_id
       JOIN organizers o ON o.id = e.organizer_id
       WHERE r.action IS NULL ${reportAfter} ORDER BY r.created_at ASC, r.id ASC LIMIT $${reportParams.length}`,
      reportParams,
    );
    const pendingHasMore = pending.rows.length > q.limit; const pendingRows = pendingHasMore ? pending.rows.slice(0, q.limit) : pending.rows; const pendingLast = pendingRows.at(-1);
    const liveHasMore = live.rows.length > q.limit; const liveRows = liveHasMore ? live.rows.slice(0, q.limit) : live.rows; const liveLast = liveRows.at(-1);
    const reportsHasMore = reports.rows.length > q.limit; const reportRows = reportsHasMore ? reports.rows.slice(0, q.limit) : reports.rows; const reportLast = reportRows.at(-1);
    return {
      reports: reportRows.map((r) => ({
        id: r.id, eventId: r.event_id, eventTitle: r.title,
        organizerName: r.display_name, reason: r.reason,
      })),
      pending: pendingRows.map((r) => mapEvent(r, { includeLicence: true })),
      live: liveRows.map((r) => mapEvent(r, { includeLicence: true })),
      nextPending: pendingHasMore && pendingLast ? Buffer.from(JSON.stringify({ createdAt: pendingLast.created_at, id: pendingLast.id })).toString('base64url') : null,
      nextLive: liveHasMore && liveLast ? Buffer.from(JSON.stringify({ createdAt: liveLast.starts_at, id: liveLast.id })).toString('base64url') : null,
      nextReports: reportsHasMore && reportLast ? Buffer.from(JSON.stringify({ createdAt: reportLast.created_at, id: reportLast.id })).toString('base64url') : null,
    };
  });

  app.post('/v1/events/ops/organizers/:id/suspend', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const { id } = z.object({ id: z.string().uuid() }).parse(req.params);
    const body = z
      .object({ suspended: z.boolean().default(true) })
      .parse(req.body ?? {});
    const res = await pool.query(
      `UPDATE organizers SET
         suspended_at = CASE WHEN $2 THEN NOW() ELSE NULL END
       WHERE id = $1
       RETURNING *`,
      [id, body.suspended],
    );
    if (!res.rowCount) throw new AppError('Organizer not found', 404, 'not_found');
    if (body.suspended) {
      await pool.query(
        `UPDATE events SET status = 'cancelled', updated_at = NOW()
         WHERE organizer_id = $1 AND status IN ('pending','approved')`,
        [id],
      );
    }
    return {
      id: res.rows[0].id,
      suspended: !!res.rows[0].suspended_at,
    };
  });

  app.get('/v1/events/me/organizer', async (req) => {
    const user = requireAuth(req);
    const org = await ensureOrganizer(user.sub, user.phone);
    return {
      id: org.id,
      phone: org.phone_e164,
      displayName: org.display_name,
      suspended: !!org.suspended_at,
    };
  });

  app.patch('/v1/events/me/organizer', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({ displayName: z.string().min(1).max(80) })
      .parse(req.body ?? {});
    await ensureOrganizer(user.sub, user.phone);
    const res = await pool.query(
      `UPDATE organizers SET display_name = $2 WHERE id = $1 RETURNING *`,
      [user.sub, body.displayName.trim()],
    );
    return {
      id: res.rows[0].id,
      phone: res.rows[0].phone_e164,
      displayName: res.rows[0].display_name,
      suspended: !!res.rows[0].suspended_at,
    };
  });

  await listen(app, port);
}

async function requireReservationParticipant(ticketId: string, userId: string) {
  const result = await pool.query(
    `SELECT CASE WHEN t.user_id=$2 THEN e.organizer_id ELSE t.user_id END AS recipient FROM tickets t JOIN events e ON e.id = t.event_id
     WHERE t.id = $1 AND $2 IN (t.user_id, e.organizer_id)`,
    [ticketId, userId],
  );
  if (!result.rowCount) throw new AppError('Reservation not found', 404, 'not_found');
  return result.rows[0].recipient as string;
}

function mapReservationMessage(row: Record<string, unknown>) {
  return { id: row.id, senderId: row.sender_id, text: row.body, mediaId: row.media_id, read: row.read_at != null };
}

function validatePayment(price: number, mode: string) {
  if ((price > 0 && mode === 'free') || (price === 0 && mode === 'prepaid')) {
    throw new AppError('Prepaid reservations require a price and free events must have zero price', 400, 'invalid_payment');
  }
}

function normalizeImageUrls(
  imageUrls: string[] | undefined,
  coverUrl: string | null | undefined,
): string[] {
  const fromList = (imageUrls ?? []).map((u) => u.trim()).filter(Boolean);
  if (fromList.length > 0) return [...new Set(fromList)].slice(0, 8);
  if (coverUrl?.trim()) return [coverUrl.trim()];
  return [];
}

function extensionForMime(mime: string): string {
  switch (mime) {
    case 'image/png':
      return '.png';
    case 'image/webp':
      return '.webp';
    case 'image/gif':
      return '.gif';
    default:
      return '.jpg';
  }
}

function mapEvent(
  r: Record<string, unknown>,
  opts: { includeCheckInCode?: boolean; includeLicence?: boolean } = {},
) {
  const imageUrls = normalizeImageUrls(
    (r.image_urls as string[] | null | undefined) ?? undefined,
    (r.cover_url as string | null | undefined) ?? null,
  );
  return {
    id: r.id,
    organizerId: r.organizer_id,
    organizerName: r.organizer_name ?? '',
    organizerPhone: r.organizer_phone ?? '',
    categoryId: r.category_id,
    categoryName: r.category_name ?? '',
    title: r.title,
    description: r.description,
    venueName: r.venue_name,
    venueAddress: r.venue_address,
    subcity: r.subcity,
    startsAt: r.starts_at,
    endsAt: r.ends_at,
    capacity: r.capacity,
    ticketsSold: r.tickets_sold ?? 0,
    priceEtb: r.price_etb,
    paymentMode: r.payment_mode,
    status: r.status,
    coverUrl: imageUrls[0] ?? r.cover_url ?? null,
    imageUrls,
    checkInCode: opts.includeCheckInCode ? r.check_in_code : undefined,
    licenceIds: opts.includeLicence ? r.licence_ids : undefined,
    rejectionReason: r.status === 'returned' && !opts.includeLicence ? undefined : r.rejection_reason,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
  };
}

async function enrichEvent(row: Record<string, unknown>) {
  const sold = await ticketsSold(row.id as string);
  const cat = await pool.query(`SELECT name FROM categories WHERE id = $1`, [
    row.category_id,
  ]);
  const org = await pool.query(
    `SELECT display_name, phone_e164 FROM organizers WHERE id = $1`,
    [row.organizer_id],
  );
  return {
    ...row,
    tickets_sold: sold,
    category_name: cat.rows[0]?.name ?? '',
    organizer_name: org.rows[0]?.display_name ?? '',
    organizer_phone: org.rows[0]?.phone_e164 ?? '',
  };
}

async function getEventRow(id: string) {
  const res = await pool.query(
    `SELECT e.*, o.display_name AS organizer_name, o.phone_e164 AS organizer_phone,
            c.name AS category_name,
            COALESCE((
              SELECT SUM(t.qty) FROM tickets t
              WHERE t.event_id = e.id AND t.status <> 'cancelled'
            ), 0)::int AS tickets_sold
     FROM events e
     JOIN organizers o ON o.id = e.organizer_id
     JOIN categories c ON c.id = e.category_id
     WHERE e.id = $1`,
    [id],
  );
  return res.rows[0] as Record<string, unknown> | undefined;
}

async function ticketsSold(eventId: string, db: EventDb = pool): Promise<number> {
  const res = await db.query(
    `SELECT COALESCE(SUM(qty), 0)::int AS sold
     FROM tickets WHERE event_id = $1 AND status <> 'cancelled'`,
    [eventId],
  );
  return res.rows[0].sold as number;
}

async function ensureOrganizer(userId: string, phone: string) {
  const result = await pool.query(
    `INSERT INTO organizers (id, phone_e164, display_name)
     VALUES ($1, $2, $2)
     ON CONFLICT (id) DO UPDATE SET phone_e164 = EXCLUDED.phone_e164
     RETURNING *`,
    [userId, phone],
  );
  return result.rows[0];
}

async function assertCategory(id: string, db: EventDb = pool) {
  const res = await db.query(`SELECT id FROM categories WHERE id = $1`, [id]);
  if (!res.rowCount) {
    throw new AppError('Unknown category', 400, 'invalid_category');
  }
}

function randomCode(len: number): string {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  let out = '';
  const bytes = crypto.getRandomValues(new Uint8Array(len));
  for (let i = 0; i < len; i++) {
    out += alphabet[bytes[i]! % alphabet.length]!;
  }
  return out;
}

async function seed() {
  const cats: Array<[string, string, string]> = [
    ['music', 'Music', 'music'],
    ['sports', 'Sports', 'sports'],
    ['culture', 'Culture', 'museum'],
    ['business', 'Business', 'work'],
    ['food', 'Food & Drink', 'restaurant'],
    ['community', 'Community', 'groups'],
    ['nightlife', 'Nightlife', 'nightlife'],
    ['family', 'Family', 'family'],
    ['cinema-theatre', 'Cinema and Theatre', 'theaters'],
    ['bazaar-exhibition', 'Bazaar and Exhibition', 'storefront'],
  ];
  for (const [id, name, icon] of cats) {
    await pool.query(
      `INSERT INTO categories (id, name, icon_name) VALUES ($1,$2,$3)
       ON CONFLICT (id) DO NOTHING`,
      [id, name, icon],
    );
  }
}

boot().catch((err) => {
  console.error(err);
  process.exit(1);
});
