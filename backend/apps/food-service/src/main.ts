import multipart from '@fastify/multipart';
import {
  AppError,
  createPool,
  createService,
  databaseUrl,
  env,
  envInt,
  listen,
  migrate,
  requireAuth,
  requireRole,
  registerPush,
} from '@maekel/shared';
import { z } from 'zod';
import {
  deliveryDistanceKm,
  grantIdentityRole,
  listAvailableJobsForRider,
  phoneForUserId,
  phonesForUserIds,
  registerPartnerRoutes,
  resolveUserByPhone,
} from './partner_routes.js';

const port = envInt('FOOD_PORT', 3003);
const publicApiBase = env(
  'PUBLIC_API_BASE',
  env('RENDER_EXTERNAL_URL', 'http://127.0.0.1:8080'),
).replace(/\/$/, '');
const pool = createPool(databaseUrl('maekel_food'));
/** When true, orders auto-advance without merchant/rider (legacy demo). */
const autoAdvance = process.env.FOOD_AUTO_ADVANCE === 'true';

const merchantStaff = ['food_merchant', 'food_ops', 'platform_admin'] as const;
const riderStaff = ['food_rider', 'food_ops', 'platform_admin'] as const;
const opsStaff = ['food_ops', 'platform_admin'] as const;

async function boot() {
  await migrate(pool, [
    `CREATE TABLE IF NOT EXISTS merchants (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      subcity TEXT NOT NULL,
      is_open BOOLEAN NOT NULL,
      eta_minutes INT NOT NULL,
      delivery_fee_etb INT NOT NULL,
      min_order_etb INT NOT NULL,
      rating NUMERIC(2,1) NOT NULL,
      cover_url TEXT NOT NULL,
      hours_label TEXT NOT NULL
    )`,
    `CREATE TABLE IF NOT EXISTS menu_items (
      id TEXT PRIMARY KEY,
      merchant_id TEXT NOT NULL REFERENCES merchants(id),
      name TEXT NOT NULL,
      description TEXT NOT NULL,
      price_etb INT NOT NULL,
      photo_url TEXT NOT NULL,
      available BOOLEAN NOT NULL DEFAULT TRUE,
      modifiers JSONB NOT NULL DEFAULT '[]'
    )`,
    `CREATE TABLE IF NOT EXISTS carts (
      user_id UUID PRIMARY KEY,
      merchant_id TEXT,
      lines JSONB NOT NULL DEFAULT '[]',
      updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE TABLE IF NOT EXISTS orders (
      id UUID PRIMARY KEY,
      customer_id UUID NOT NULL,
      merchant_id TEXT NOT NULL REFERENCES merchants(id),
      lines JSONB NOT NULL,
      address JSONB NOT NULL,
      notes TEXT NOT NULL DEFAULT '',
      subtotal_etb INT NOT NULL,
      delivery_fee_etb INT NOT NULL,
      status TEXT NOT NULL,
      delivery_otp TEXT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      cancelled_at TIMESTAMPTZ
    )`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS owner_user_id UUID`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS coverage_subcities JSONB NOT NULL DEFAULT '[]'`,
    `ALTER TABLE orders ADD COLUMN IF NOT EXISTS rider_id UUID`,
    `ALTER TABLE orders ADD COLUMN IF NOT EXISTS reject_reason TEXT`,
    `CREATE TABLE IF NOT EXISTS saved_places (
      id UUID PRIMARY KEY,
      user_id UUID NOT NULL,
      label TEXT NOT NULL,
      subcity TEXT NOT NULL,
      details TEXT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE saved_places ADD COLUMN IF NOT EXISTS latitude DOUBLE PRECISION`,
    `ALTER TABLE saved_places ADD COLUMN IF NOT EXISTS longitude DOUBLE PRECISION`,
    // Survive Render ephemeral disk: store compressed dish photos in Neon.
    `CREATE TABLE IF NOT EXISTS media_objects (
      id TEXT PRIMARY KEY,
      content_type TEXT NOT NULL,
      bytes BYTEA NOT NULL,
      byte_len INT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS owner_phone TEXT`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS self_delivery BOOLEAN NOT NULL DEFAULT FALSE`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS delivery_org_ids JSONB NOT NULL DEFAULT '[]'::jsonb`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS pickup_lat DOUBLE PRECISION`,
    `ALTER TABLE merchants ADD COLUMN IF NOT EXISTS pickup_lng DOUBLE PRECISION`,
    `ALTER TABLE orders ADD COLUMN IF NOT EXISTS delivery_org_id TEXT`,
    `ALTER TABLE orders ADD COLUMN IF NOT EXISTS delivery_distance_km NUMERIC(8,3)`,
    `CREATE INDEX IF NOT EXISTS food_orders_merchant_created_idx
       ON orders (merchant_id, created_at DESC)`,
    `CREATE INDEX IF NOT EXISTS food_orders_delivery_created_idx
       ON orders (delivery_org_id, created_at DESC)`,
    `CREATE TABLE IF NOT EXISTS merchant_applications (
      id UUID PRIMARY KEY,
      kind TEXT NOT NULL,
      applicant_user_id UUID NOT NULL,
      applicant_phone TEXT NOT NULL,
      title TEXT NOT NULL,
      subcity TEXT NOT NULL DEFAULT 'Bole',
      license_media_id TEXT,
      status TEXT NOT NULL DEFAULT 'pending',
      review_note TEXT,
      reviewed_by UUID,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      reviewed_at TIMESTAMPTZ
    )`,
    `CREATE TABLE IF NOT EXISTS delivery_orgs (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      owner_user_id UUID NOT NULL,
      owner_phone TEXT,
      license_media_id TEXT,
      is_active BOOLEAN NOT NULL DEFAULT TRUE,
      delivery_fee_etb INT NOT NULL DEFAULT 70,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE delivery_orgs ADD COLUMN IF NOT EXISTS delivery_fee_etb INT NOT NULL DEFAULT 70`,
    `CREATE TABLE IF NOT EXISTS delivery_org_members (
      org_id TEXT NOT NULL REFERENCES delivery_orgs(id) ON DELETE CASCADE,
      rider_user_id UUID NOT NULL,
      phone TEXT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      PRIMARY KEY (org_id, rider_user_id)
    )`,
    `CREATE TABLE IF NOT EXISTS merchant_riders (
      merchant_id TEXT NOT NULL REFERENCES merchants(id) ON DELETE CASCADE,
      rider_user_id UUID NOT NULL,
      phone TEXT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      PRIMARY KEY (merchant_id, rider_user_id)
    )`,
    `CREATE TABLE IF NOT EXISTS customer_reports (
      id UUID PRIMARY KEY,
      order_id UUID NOT NULL REFERENCES orders(id),
      customer_id UUID NOT NULL,
      reporter_user_id UUID NOT NULL,
      reporter_kind TEXT NOT NULL,
      reason TEXT NOT NULL DEFAULT 'customer_no_show',
      note TEXT,
      status TEXT NOT NULL DEFAULT 'pending',
      review_note TEXT,
      reviewed_by UUID,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      reviewed_at TIMESTAMPTZ
    )`,
  ]);
  await seed();

  const app = await createService({
    name: 'food-service',
    port,
    bodyLimit: 12 * 1024 * 1024,
  });

  await app.register(multipart, {
    limits: {
      fileSize: 8 * 1024 * 1024,
      files: 1,
    },
  });

  const notify = await registerPush(app, pool, 'food');

  // ── Dish photo upload (merchant-owned) → Postgres BYTEA ──────────────
  app.post('/v1/food/merchant/media', async (req) => {
    const user = requireAuth(req);
    await requireOwnedMerchant(user.sub, user.roles);
    const file = await req.file();
    if (!file) {
      throw new AppError('No file uploaded', 400, 'validation_error');
    }
    const mime = file.mimetype || '';
    if (!mime.startsWith('image/')) {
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
      `INSERT INTO media_objects (id, content_type, bytes, byte_len)
       VALUES ($1,$2,$3,$4)`,
      [filename, mime, bytes, bytes.length],
    );
    return {
      id: filename,
      url: `${publicApiBase}/v1/food/media/files/${filename}`,
      contentType: mime,
    };
  });

  app.get('/v1/food/media/files/:filename', async (req, reply) => {
    const { filename } = req.params as { filename: string };
    if (!/^[a-f0-9-]+\.(jpe?g|png|webp|gif)$/i.test(filename)) {
      throw new AppError('Invalid media path', 400, 'validation_error');
    }
    const res = await pool.query(
      `SELECT content_type, bytes FROM media_objects WHERE id = $1`,
      [filename],
    );
    if (!res.rowCount) {
      throw new AppError('Media not found', 404, 'not_found');
    }
    const row = res.rows[0] as { content_type: string; bytes: Buffer };
    reply.header('Cache-Control', 'public, max-age=86400');
    return reply.type(row.content_type).send(row.bytes);
  });

  // ── Catalog ──────────────────────────────────────────────────────────
  app.get('/v1/food/merchants', async (req) => {
    const q = z
      .object({
        kind: z.enum(['restaurant', 'grocery']).optional(),
        query: z.string().optional(),
        subcity: z.string().optional(),
        limit: z.coerce.number().int().min(1).max(100).default(24),
        cursor: z.string().optional(),
      })
      .parse(req.query ?? {});
    const params: unknown[] = [];
    const clauses: string[] = [];
    if (q.kind) {
      params.push(q.kind);
      clauses.push(`kind = $${params.length}`);
    }
    if (q.query) {
      params.push(`%${q.query.toLowerCase()}%`);
      clauses.push(
        `(LOWER(name) LIKE $${params.length} OR LOWER(subcity) LIKE $${params.length} OR EXISTS (SELECT 1 FROM menu_items mi WHERE mi.merchant_id = merchants.id AND (LOWER(mi.name) LIKE $${params.length} OR LOWER(mi.description) LIKE $${params.length})))`,
      );
    }
    if (q.subcity) {
      params.push(q.subcity);
      // Covered if pin subcity is in coverage list, or list empty and merchant.subcity matches.
      clauses.push(
        `(
          coverage_subcities @> to_jsonb(ARRAY[$${params.length}]::text[])
          OR (
            (coverage_subcities = '[]'::jsonb OR coverage_subcities IS NULL)
            AND subcity = $${params.length}
          )
        )`,
      );
    }
    let cursor: { name?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid merchant cursor', 400, 'validation_error'); }
      if (!cursor?.name || !cursor.id) throw new AppError('Invalid merchant cursor', 400, 'validation_error');
      params.push(cursor.name, cursor.id);
      clauses.push(`(name, id) > ($${params.length - 1}, $${params.length})`);
    }
    params.push(q.limit + 1);
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    const res = await pool.query(
      `SELECT * FROM merchants ${where} ORDER BY name, id LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit;
    const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows;
    const last = rows.at(-1);
    return { items: rows.map(mapMerchant), next: hasMore && last ? Buffer.from(JSON.stringify({ name: last.name, id: last.id })).toString('base64url') : null };
  });

  app.get('/v1/food/merchants/:id', async (req) => {
    const { id } = req.params as { id: string };
    const res = await pool.query(`SELECT * FROM merchants WHERE id = $1`, [id]);
    if (!res.rowCount) throw new AppError('Not found', 404, 'not_found');
    return mapMerchant(res.rows[0]);
  });

  app.get('/v1/food/merchants/:id/menu', async (req) => {
    const { id } = req.params as { id: string };
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(40), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { name?: string; id?: string } | undefined;
    if (q.cursor) {
      try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); }
      catch { throw new AppError('Invalid menu cursor', 400, 'validation_error'); }
      if (!cursor?.name || !cursor.id) throw new AppError('Invalid menu cursor', 400, 'validation_error');
    }
    const params: unknown[] = [id];
    let after = '';
    if (cursor) { params.push(cursor.name, cursor.id); after = `AND (name, id) > ($2, $3)`; }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM menu_items WHERE merchant_id = $1 ${after} ORDER BY name, id LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(mapMenuItem), next: hasMore && last ? Buffer.from(JSON.stringify({ name: last.name, id: last.id })).toString('base64url') : null };
  });

  // ── Saved places ─────────────────────────────────────────────────────
  app.get('/v1/food/places', async (req) => {
    const user = requireAuth(req);
    const res = await pool.query(
      `SELECT * FROM saved_places WHERE user_id = $1 ORDER BY created_at DESC`,
      [user.sub],
    );
    return { items: res.rows.map(mapPlace) };
  });

  app.post('/v1/food/places', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({
        label: z.string().min(1),
        subcity: z.string().min(1),
        details: z.string().min(1),
        latitude: z.number().min(-90).max(90).optional(),
        longitude: z.number().min(-180).max(180).optional(),
      })
      .parse(req.body ?? {});
    const id = crypto.randomUUID();
    await pool.query(
      `INSERT INTO saved_places (id, user_id, label, subcity, details, latitude, longitude)
       VALUES ($1,$2,$3,$4,$5,$6,$7)`,
      [id, user.sub, body.label, body.subcity, body.details, body.latitude ?? null, body.longitude ?? null],
    );
    const res = await pool.query(`SELECT * FROM saved_places WHERE id = $1`, [
      id,
    ]);
    return mapPlace(res.rows[0]);
  });

  app.delete('/v1/food/places/:id', async (req) => {
    const user = requireAuth(req);
    const { id } = req.params as { id: string };
    const res = await pool.query(
      `DELETE FROM saved_places WHERE id = $1 AND user_id = $2`,
      [id, user.sub],
    );
    if (!res.rowCount) throw new AppError('Not found', 404, 'not_found');
    return { ok: true };
  });

  // ── Cart ─────────────────────────────────────────────────────────────
  app.get('/v1/food/cart', async (req) => {
    const user = requireAuth(req);
    return getCart(user.sub);
  });

  app.post('/v1/food/cart/items', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({
        itemId: z.string(),
        quantity: z.number().int().positive().default(1),
        modifierIds: z.array(z.string()).default([]),
      })
      .parse(req.body ?? {});
    const itemRes = await pool.query(
      `SELECT * FROM menu_items WHERE id = $1`,
      [body.itemId],
    );
    if (!itemRes.rowCount) throw new AppError('Item not found', 404, 'not_found');
    const item = mapMenuItem(itemRes.rows[0]);
    if (!item.available) {
      throw new AppError(
        'This item is unavailable right now.',
        409,
        'item_unavailable',
      );
    }
    const cart = await getCart(user.sub);
    if (cart.merchantId && cart.merchantId !== item.merchantId) {
      throw new AppError(
        'Cart holds another restaurant. Clear cart first.',
        409,
        'cart_conflict',
      );
    }
    const lines = [...cart.lines];
    const idx = lines.findIndex(
      (l) =>
        l.item.id === item.id &&
        sameMods(l.selectedModifierIds, body.modifierIds),
    );
    if (idx >= 0) {
      lines[idx] = {
        ...lines[idx],
        quantity: lines[idx].quantity + body.quantity,
      };
    } else {
      lines.push({
        item,
        quantity: body.quantity,
        selectedModifierIds: body.modifierIds,
      });
    }
    await saveCart(user.sub, item.merchantId, lines);
    return getCart(user.sub);
  });

  app.patch('/v1/food/cart/items/:itemId', async (req) => {
    const user = requireAuth(req);
    const { itemId } = req.params as { itemId: string };
    const body = z.object({ quantity: z.number().int() }).parse(req.body ?? {});
    const cart = await getCart(user.sub);
    let lines = cart.lines;
    if (body.quantity <= 0) {
      lines = lines.filter((l) => l.item.id !== itemId);
    } else {
      lines = lines.map((l) =>
        l.item.id === itemId ? { ...l, quantity: body.quantity } : l,
      );
    }
    await saveCart(user.sub, lines.length ? cart.merchantId : null, lines);
    return getCart(user.sub);
  });

  app.delete('/v1/food/cart', async (req) => {
    const user = requireAuth(req);
    await saveCart(user.sub, null, []);
    return getCart(user.sub);
  });

  // ── Customer orders ──────────────────────────────────────────────────
  app.post('/v1/food/orders', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({
        address: z.object({
          label: z.string(),
          subcity: z.string(),
          details: z.string(),
          latitude: z.number().min(8.83).max(9.15).optional(),
          longitude: z.number().min(38.62).max(39.0).optional(),
        }),
        notes: z.string().default(''),
        deliveryOrgId: z.string().min(1).optional(),
      })
      .parse(req.body ?? {});
    const cart = await getCart(user.sub);
    if (!cart.merchantId || cart.lines.length === 0) {
      throw new AppError('Cart is empty', 400, 'empty_cart');
    }
    const merchantRes = await pool.query(
      `SELECT * FROM merchants WHERE id = $1`,
      [cart.merchantId],
    );
    const merchant = mapMerchant(merchantRes.rows[0]);
    if (!merchant.isOpen) throw new AppError('Merchant closed', 400, 'closed');
    if (!coversSubcity(merchant, body.address.subcity)) {
      throw new AppError(
        'Merchant does not deliver to this area',
        400,
        'out_of_coverage',
      );
    }
    if (cart.subtotalEtb < merchant.minOrderEtb) {
      throw new AppError(
        `Minimum order is ${merchant.minOrderEtb} ETB`,
        400,
        'min_order',
      );
    }
    let deliveryOrgId: string | null = null;
    let deliveryFeeEtb = merchant.deliveryFeeEtb;
    let deliveryDistanceKmSnapshot: number | null = null;
    if (!merchant.selfDelivery) {
      const allowedIds = merchant.deliveryOrgIds;
      const orgs = await pool.query(
        `SELECT id, delivery_fee_etb FROM delivery_orgs
         WHERE is_active = TRUE AND (cardinality($1::text[]) = 0 OR id = ANY($1::text[]))`,
        [allowedIds],
      );
      const selected = orgs.rows.find((row) => row.id === body.deliveryOrgId);
      if (!selected) {
        throw new AppError(
          orgs.rowCount ? 'Choose an available delivery company' : 'No delivery companies are available for this restaurant',
          400,
          'invalid_delivery_org',
        );
      }
      deliveryOrgId = selected.id as string;
      if (body.address.latitude == null || body.address.longitude == null) {
        throw new AppError('Choose a delivery pin to calculate the delivery distance', 400, 'delivery_location_required');
      }
      if (merchant.pickupLat == null || merchant.pickupLng == null) {
        throw new AppError('This restaurant has not set its pickup location yet', 409, 'merchant_location_missing');
      }
      deliveryDistanceKmSnapshot = await deliveryDistanceKm(
        merchant.pickupLat,
        merchant.pickupLng,
        body.address.latitude,
        body.address.longitude,
      );
      deliveryFeeEtb = Math.ceil((selected.delivery_fee_etb as number) * deliveryDistanceKmSnapshot);
    }
    const id = crypto.randomUUID();
    const otp = String(100000 + Math.floor(Math.random() * 900000));
    await pool.query(
      `INSERT INTO orders (
        id, customer_id, merchant_id, lines, address, notes,
        subtotal_etb, delivery_fee_etb, delivery_org_id, delivery_distance_km, status, delivery_otp
      ) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'placed',$11)`,
      [
        id,
        user.sub,
        merchant.id,
        JSON.stringify(cart.lines),
        JSON.stringify(body.address),
        body.notes,
        cart.subtotalEtb,
        deliveryFeeEtb,
        deliveryOrgId,
        deliveryDistanceKmSnapshot,
        otp,
      ],
    );
    await saveCart(user.sub, null, []);
    if (merchant.ownerUserId) {
      void notify(
        merchant.ownerUserId,
        'A new food order is waiting for your response.',
      );
    }
    if (autoAdvance) {
      simulatePipeline(id).catch(() => undefined);
    }
    return getOrder(id);
  });

  app.get('/v1/food/orders', async (req) => {
    const user = requireAuth(req);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid order cursor', 400, 'validation_error'); } if (!cursor?.createdAt || !cursor.id) throw new AppError('Invalid order cursor', 400, 'validation_error'); }
    const params: unknown[] = [user.sub]; let after = '';
    if (cursor) { params.push(cursor.createdAt, cursor.id); after = `AND (created_at, id) < ($2::timestamptz, $3)`; }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM orders WHERE customer_id = $1 ${after} ORDER BY created_at DESC, id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(mapOrder), next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null };
  });

  app.get('/v1/food/orders/:id', async (req) => {
    requireAuth(req);
    const { id } = req.params as { id: string };
    return getOrder(id);
  });

  app.post('/v1/food/orders/:id/cancel', async (req) => {
    const user = requireAuth(req);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    if (order.customerId !== user.sub && !isOps(user.roles)) {
      throw new AppError('Forbidden', 403, 'forbidden');
    }
    if (!['placed', 'confirmed'].includes(order.status)) {
      throw new AppError('Cannot cancel after preparing starts', 400, 'locked');
    }
    await pool.query(
      `UPDATE orders SET status = 'cancelled', cancelled_at = NOW() WHERE id = $1`,
      [id],
    );
    return getOrder(id);
  });

  app.post('/v1/food/orders/:id/complete', async (req) => {
    requireAuth(req);
    const { id } = req.params as { id: string };
    const body = z.object({ otp: z.string().min(4) }).parse(req.body ?? {});
    return completeWithOtp(id, body.otp);
  });

  app.post('/v1/food/orders/:id/advance', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    // Ops override: may mark delivered without the customer OTP (D04).
    const next: Record<string, string> = {
      placed: 'confirmed',
      confirmed: 'preparing',
      preparing: 'ready',
      ready: 'pickedUp',
      pickedUp: 'onTheWay',
      onTheWay: 'delivered',
    };
    const status = next[order.status] ?? order.status;
    await pool.query(`UPDATE orders SET status = $2 WHERE id = $1`, [id, status]);
    return getOrder(id);
  });

  // ── Merchant console ─────────────────────────────────────────────────
  app.get('/v1/food/merchant/me', async (req) => {
    const user = requireAuth(req);
    const res = await pool.query(
      `SELECT * FROM merchants WHERE owner_user_id = $1 LIMIT 1`,
      [user.sub],
    );
    if (!res.rowCount) return { merchant: null };
    return { merchant: mapMerchant(res.rows[0]) };
  });

  // Ops-only: list unowned stores. Regular restaurant staff never browse others.
  app.get('/v1/food/merchant/claimable', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const res = await pool.query(
      `SELECT * FROM merchants WHERE owner_user_id IS NULL ORDER BY name`,
    );
    return { items: res.rows.map(mapMerchant) };
  });

  // Ops-only self-claim for demo. Restaurant staff get ownership via assign-owner.
  app.post('/v1/food/merchant/claim', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const body = z.object({ merchantId: z.string() }).parse(req.body ?? {});
    const existing = await pool.query(
      `SELECT id FROM merchants WHERE owner_user_id = $1`,
      [user.sub],
    );
    if (existing.rowCount) {
      throw new AppError('You already own a merchant', 409, 'already_owner');
    }
    const res = await pool.query(
      `UPDATE merchants SET owner_user_id = $1
       WHERE id = $2 AND owner_user_id IS NULL
       RETURNING *`,
      [user.sub, body.merchantId],
    );
    if (!res.rowCount) {
      throw new AppError('Merchant unavailable', 409, 'unavailable');
    }
    return mapMerchant(res.rows[0]);
  });

  app.patch('/v1/food/merchant/me', async (req) => {
    const user = requireAuth(req);
    const body = z
      .object({ isOpen: z.boolean().optional() })
      .parse(req.body ?? {});
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    if (body.isOpen !== undefined) {
      await pool.query(`UPDATE merchants SET is_open = $2 WHERE id = $1`, [
        merchant.id,
        body.isOpen,
      ]);
    }
    const res = await pool.query(`SELECT * FROM merchants WHERE id = $1`, [
      merchant.id,
    ]);
    return mapMerchant(res.rows[0]);
  });

  app.get('/v1/food/merchant/orders', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid order cursor', 400, 'validation_error'); } if (!cursor?.createdAt || !cursor.id) throw new AppError('Invalid order cursor', 400, 'validation_error'); }
    const params: unknown[] = [merchant.id]; let after = '';
    if (cursor) { params.push(cursor.createdAt, cursor.id); after = `AND (created_at, id) > ($2::timestamptz, $3)`; }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM orders WHERE merchant_id = $1
       AND status NOT IN ('delivered','cancelled')
       ${after} ORDER BY created_at ASC, id ASC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(mapOrder), merchant, next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null };
  });

  app.get('/v1/food/merchant/reports', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const range = z.object({
      from: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
      to: z.string().regex(/^\d{4}-\d{2}-\d{2}$/),
    }).parse(req.query ?? {});
    if (range.from > range.to) {
      throw new AppError('Start date must be on or before end date', 400, 'invalid_date_range');
    }
    const rows = await pool.query(
      `SELECT id, created_at, status, subtotal_etb, delivery_fee_etb,
              delivery_distance_km
       FROM orders
       WHERE merchant_id = $1
         AND created_at >= (($2::date)::timestamp AT TIME ZONE 'Africa/Addis_Ababa')
         AND created_at < ((($3::date + 1)::timestamp) AT TIME ZONE 'Africa/Addis_Ababa')
       ORDER BY created_at DESC, id DESC`,
      [merchant.id, range.from, range.to],
    );
    return {
      merchantName: merchant.name,
      from: range.from,
      to: range.to,
      items: rows.rows.map((row) => ({
        orderId: row.id,
        createdAt: row.created_at,
        status: row.status,
        subtotalEtb: row.subtotal_etb,
        deliveryFeeEtb: row.delivery_fee_etb,
        deliveryDistanceKm: row.delivery_distance_km == null ? null : Number(row.delivery_distance_km),
      })),
    };
  });

  app.get('/v1/food/merchant/menu', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(40), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { name?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid menu cursor', 400, 'validation_error'); } if (!cursor?.name || !cursor.id) throw new AppError('Invalid menu cursor', 400, 'validation_error'); }
    const params: unknown[] = [merchant.id]; let after = '';
    if (cursor) { params.push(cursor.name, cursor.id); after = `AND (name, id) > ($2, $3)`; }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM menu_items WHERE merchant_id = $1 ${after} ORDER BY name, id LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(mapMenuItem), merchant, next: hasMore && last ? Buffer.from(JSON.stringify({ name: last.name, id: last.id })).toString('base64url') : null };
  });

  app.post('/v1/food/merchant/menu', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const body = z
      .object({
        name: z.string().min(1),
        description: z.string().default(''),
        priceEtb: z.number().int().positive(),
        photoUrl: z.string().min(1).optional(),
        available: z.boolean().default(true),
        modifiers: z
          .array(
            z.object({
              id: z.string().optional(),
              name: z.string().min(1),
              priceEtb: z.number().int().nonnegative().default(0),
            }),
          )
          .default([]),
      })
      .parse(req.body ?? {});
    const id = `i-${crypto.randomUUID().slice(0, 8)}`;
    const modifiers = body.modifiers.map((m, i) => ({
      id: m.id ?? `mod-${id}-${i}`,
      name: m.name,
      priceEtb: m.priceEtb,
    }));
    const photoUrl =
      body.photoUrl?.trim() ||
      'https://images.unsplash.com/photo-1546069901-ba9599a7e63c?w=700';
    await pool.query(
      `INSERT INTO menu_items (
        id, merchant_id, name, description, price_etb, photo_url, available, modifiers
      ) VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`,
      [
        id,
        merchant.id,
        body.name,
        body.description,
        body.priceEtb,
        photoUrl,
        body.available,
        JSON.stringify(modifiers),
      ],
    );
    const res = await pool.query(`SELECT * FROM menu_items WHERE id = $1`, [
      id,
    ]);
    return mapMenuItem(res.rows[0]);
  });

  app.patch('/v1/food/merchant/menu/:id', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const { id } = req.params as { id: string };
    const body = z
      .object({
        name: z.string().min(1).optional(),
        description: z.string().optional(),
        priceEtb: z.number().int().positive().optional(),
        photoUrl: z.string().min(1).optional(),
        available: z.boolean().optional(),
        modifiers: z
          .array(
            z.object({
              id: z.string().optional(),
              name: z.string().min(1),
              priceEtb: z.number().int().nonnegative().default(0),
            }),
          )
          .optional(),
      })
      .parse(req.body ?? {});
    const existing = await pool.query(
      `SELECT * FROM menu_items WHERE id = $1 AND merchant_id = $2`,
      [id, merchant.id],
    );
    if (!existing.rowCount) {
      throw new AppError('Menu item not found', 404, 'not_found');
    }
    const cur = mapMenuItem(existing.rows[0]);
    const modifiers =
      body.modifiers?.map((m, i) => ({
        id: m.id ?? `mod-${id}-${i}`,
        name: m.name,
        priceEtb: m.priceEtb,
      })) ?? cur.modifiers;
    await pool.query(
      `UPDATE menu_items SET
        name = $3,
        description = $4,
        price_etb = $5,
        photo_url = $6,
        available = $7,
        modifiers = $8
       WHERE id = $1 AND merchant_id = $2`,
      [
        id,
        merchant.id,
        body.name ?? cur.name,
        body.description ?? cur.description,
        body.priceEtb ?? cur.priceEtb,
        body.photoUrl ?? cur.photoUrl,
        body.available ?? cur.available,
        JSON.stringify(modifiers),
      ],
    );
    const res = await pool.query(`SELECT * FROM menu_items WHERE id = $1`, [
      id,
    ]);
    return mapMenuItem(res.rows[0]);
  });

  app.delete('/v1/food/merchant/menu/:id', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const { id } = req.params as { id: string };
    const res = await pool.query(
      `DELETE FROM menu_items WHERE id = $1 AND merchant_id = $2`,
      [id, merchant.id],
    );
    if (!res.rowCount) {
      throw new AppError('Menu item not found', 404, 'not_found');
    }
    return { ok: true };
  });

  app.post('/v1/food/merchant/orders/:id/accept', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    assertMerchantOrder(order, merchant.id);
    if (order.status !== 'placed') {
      throw new AppError('Order is not awaiting accept', 400, 'bad_status');
    }
    await pool.query(`UPDATE orders SET status = 'confirmed' WHERE id = $1`, [
      id,
    ]);
    return getOrder(id);
  });

  app.post('/v1/food/merchant/orders/:id/reject', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const { id } = req.params as { id: string };
    const body = z
      .object({ reason: z.string().default('Rejected by merchant') })
      .parse(req.body ?? {});
    const order = await getOrder(id);
    assertMerchantOrder(order, merchant.id);
    if (!['placed', 'confirmed'].includes(order.status)) {
      throw new AppError('Cannot reject after preparing', 400, 'locked');
    }
    await pool.query(
      `UPDATE orders SET status = 'cancelled', cancelled_at = NOW(), reject_reason = $2
       WHERE id = $1`,
      [id, body.reason],
    );
    return getOrder(id);
  });

  app.post('/v1/food/merchant/orders/:id/preparing', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    assertMerchantOrder(order, merchant.id);
    if (order.status !== 'confirmed') {
      throw new AppError('Accept order first', 400, 'bad_status');
    }
    await pool.query(`UPDATE orders SET status = 'preparing' WHERE id = $1`, [
      id,
    ]);
    return getOrder(id);
  });

  app.post('/v1/food/merchant/orders/:id/ready', async (req) => {
    const user = requireAuth(req);
    const merchant = await requireOwnedMerchant(user.sub, user.roles);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    assertMerchantOrder(order, merchant.id);
    if (order.status !== 'preparing') {
      throw new AppError('Mark preparing first', 400, 'bad_status');
    }
    await pool.query(`UPDATE orders SET status = 'ready' WHERE id = $1`, [id]);
    return getOrder(id);
  });

  // ── Food rider ───────────────────────────────────────────────────────
  app.get('/v1/food/rider/jobs', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...riderStaff]);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid job cursor', 400, 'validation_error'); } if (!cursor?.createdAt || !cursor.id) throw new AppError('Invalid job cursor', 400, 'validation_error'); }
    const availablePage = await listAvailableJobsForRider(pool, user.sub, q.limit, cursor as {createdAt: string; id: string} | undefined);
    const mine = await pool.query(
      `SELECT * FROM orders
       WHERE rider_id = $1
         AND status IN ('ready','pickedUp','onTheWay')
       ORDER BY created_at ASC`,
      [user.sub],
    );
    const merchantIds = [...new Set([...availablePage.items, ...mine.rows].map(row => row.merchant_id))];
    const merchants = await pool.query('SELECT * FROM merchants WHERE id = ANY($1::text[])', [merchantIds]);
    const pickups = new Map(merchants.rows.map(row => [row.id, mapMerchant(row)]));
    const phones = await phonesForUserIds(mine.rows.map(row => row.customer_id as string));
    const riderOrder = (row: Record<string, unknown>, assigned: boolean) => ({
      ...mapOrder(row),
      pickupMerchant: pickups.get(row.merchant_id) ?? null,
      customerPhone: assigned ? phones.get(row.customer_id as string) ?? null : null,
    });
    return {
      available: availablePage.items.map(row => riderOrder(row, false)),
      active: mine.rows.map(row => riderOrder(row, true)),
      next: availablePage.next,
    };
  });

  app.post('/v1/food/rider/jobs/:id/claim', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...riderStaff]);
    const { id } = req.params as { id: string };
    const res = await pool.query(
      `UPDATE orders o SET rider_id = $1
       FROM merchants m
       WHERE o.id = $2 AND o.merchant_id = m.id
         AND o.status = 'ready' AND o.rider_id IS NULL
         AND (
           (m.self_delivery = TRUE AND EXISTS (
             SELECT 1 FROM merchant_riders mr
             WHERE mr.merchant_id = m.id AND mr.rider_user_id = $1
           ))
           OR
           (m.self_delivery = FALSE AND EXISTS (
             SELECT 1 FROM delivery_org_members dm
             JOIN delivery_orgs d ON d.id = dm.org_id AND d.is_active = TRUE
             WHERE dm.rider_user_id = $1
               AND (o.delivery_org_id = dm.org_id OR (o.delivery_org_id IS NULL AND
                    (jsonb_array_length(m.delivery_org_ids) = 0 OR m.delivery_org_ids ? dm.org_id)))
           ))
         )
       RETURNING o.*`,
      [user.sub, id],
    );
    if (!res.rowCount) {
      throw new AppError('Job unavailable', 409, 'unavailable');
    }
    return mapOrder(res.rows[0]);
  });

  app.post('/v1/food/rider/jobs/:id/pickup', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...riderStaff]);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    assertRiderOrder(order, user.sub);
    if (order.status !== 'ready') {
      throw new AppError('Order not ready for pickup', 400, 'bad_status');
    }
    await pool.query(`UPDATE orders SET status = 'pickedUp' WHERE id = $1`, [
      id,
    ]);
    return getOrder(id);
  });

  app.post('/v1/food/rider/jobs/:id/on-the-way', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...riderStaff]);
    const { id } = req.params as { id: string };
    const order = await getOrder(id);
    assertRiderOrder(order, user.sub);
    if (order.status !== 'pickedUp') {
      throw new AppError('Pick up first', 400, 'bad_status');
    }
    await pool.query(`UPDATE orders SET status = 'onTheWay' WHERE id = $1`, [
      id,
    ]);
    return getOrder(id);
  });

  app.post('/v1/food/rider/jobs/:id/complete', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...riderStaff]);
    const { id } = req.params as { id: string };
    const body = z.object({ otp: z.string().min(4) }).parse(req.body ?? {});
    const order = await getOrder(id);
    assertRiderOrder(order, user.sub);
    return completeWithOtp(id, body.otp);
  });

  // ── Thin ops ─────────────────────────────────────────────────────────
  app.get('/v1/food/ops/board', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), ordersCursor: z.string().optional(), merchantsCursor: z.string().optional() }).parse(req.query ?? {});
    let orderCursor: { createdAt?: string; id?: string } | undefined;
    let merchantCursor: { name?: string; id?: string } | undefined;
    try {
      if (q.ordersCursor) orderCursor = JSON.parse(Buffer.from(q.ordersCursor, 'base64url').toString('utf8'));
      if (q.merchantsCursor) merchantCursor = JSON.parse(Buffer.from(q.merchantsCursor, 'base64url').toString('utf8'));
    } catch { throw new AppError('Invalid ops cursor', 400, 'validation_error'); }
    if (orderCursor && (!orderCursor.createdAt || !orderCursor.id)) throw new AppError('Invalid ops cursor', 400, 'validation_error');
    if (merchantCursor && (!merchantCursor.name || !merchantCursor.id)) throw new AppError('Invalid ops cursor', 400, 'validation_error');
    const orderParams: unknown[] = []; let orderAfter = '';
    if (orderCursor) { orderParams.push(orderCursor.createdAt, orderCursor.id); orderAfter = `AND (created_at, id) < ($1::timestamptz, $2)`; }
    orderParams.push(q.limit + 1);
    const merchantParams: unknown[] = []; let merchantAfter = '';
    if (merchantCursor) { merchantParams.push(merchantCursor.name, merchantCursor.id); merchantAfter = `AND (name, id) > ($1, $2)`; }
    merchantParams.push(q.limit + 1);
    const orders = await pool.query(
      `SELECT * FROM orders
       WHERE (status NOT IN ('delivered','cancelled')
          OR created_at > NOW() - INTERVAL '24 hours')
       ${orderAfter} ORDER BY created_at DESC, id DESC LIMIT $${orderParams.length}`,
      orderParams,
    );
    const merchants = await pool.query(
      `SELECT * FROM merchants ${merchantAfter} ORDER BY name, id LIMIT $${merchantParams.length}`,
      merchantParams,
    );
    const orderHasMore = orders.rows.length > q.limit; const orderRows = orderHasMore ? orders.rows.slice(0, q.limit) : orders.rows; const lastOrder = orderRows.at(-1);
    const merchantHasMore = merchants.rows.length > q.limit; const merchantRows = merchantHasMore ? merchants.rows.slice(0, q.limit) : merchants.rows; const lastMerchant = merchantRows.at(-1);
    return {
      orders: orderRows.map(mapOrder),
      merchants: merchantRows.map(mapMerchant),
      nextOrders: orderHasMore && lastOrder ? Buffer.from(JSON.stringify({ createdAt: lastOrder.created_at, id: lastOrder.id })).toString('base64url') : null,
      nextMerchants: merchantHasMore && lastMerchant ? Buffer.from(JSON.stringify({ name: lastMerchant.name, id: lastMerchant.id })).toString('base64url') : null,
    };
  });

  app.post('/v1/food/ops/merchants', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const body = z
      .object({
        id: z.string().min(2).optional(),
        name: z.string().min(2),
        kind: z.enum(['restaurant', 'grocery']),
        subcity: z.string().min(1),
        coverageSubcities: z.array(z.string()).default([]),
        deliveryFeeEtb: z.number().int().nonnegative().default(70),
        minOrderEtb: z.number().int().nonnegative().default(150),
        etaMinutes: z.number().int().positive().default(35),
        hoursLabel: z.string().default('10:00 – 22:00'),
        coverUrl: z
          .string()
          .default(
            'https://images.unsplash.com/photo-1517248135467-4c7edcad34c4?w=900',
          ),
        ownerUserId: z.string().uuid().optional(),
        /** Restaurant staff phone — they alone can edit this menu. */
        ownerPhone: z.string().optional(),
      })
      .parse(req.body ?? {});
    const id =
      body.id ??
      `m-${body.name.toLowerCase().replace(/[^a-z0-9]+/g, '-').slice(0, 24)}`;
    const coverage =
      body.coverageSubcities.length > 0
        ? body.coverageSubcities
        : [body.subcity];
    let ownerId = body.ownerUserId ?? null;
    let ownerPhone: string | null = null;
    if (body.ownerPhone?.trim()) {
      const resolved = await resolveUserByPhone(body.ownerPhone.trim());
      ownerId = resolved.id;
      ownerPhone = resolved.phone;
    } else if (ownerId) {
      ownerPhone = await phoneForUserId(ownerId);
    }
    if (ownerId) {
      const taken = await pool.query(
        `SELECT id FROM merchants WHERE owner_user_id = $1`,
        [ownerId],
      );
      if (taken.rowCount) {
        throw new AppError(
          'That user already owns another restaurant',
          409,
          'already_owner',
        );
      }
    }
    await pool.query(
      `INSERT INTO merchants (
        id, name, kind, subcity, is_open, eta_minutes, delivery_fee_etb,
        min_order_etb, rating, cover_url, hours_label, owner_user_id,
        owner_phone, coverage_subcities
      ) VALUES ($1,$2,$3,$4,TRUE,$5,$6,$7,4.0,$8,$9,$10,$11,$12)`,
      [
        id,
        body.name,
        body.kind,
        body.subcity,
        body.etaMinutes,
        body.deliveryFeeEtb,
        body.minOrderEtb,
        body.coverUrl,
        body.hoursLabel,
        ownerId,
        ownerPhone,
        JSON.stringify(coverage),
      ],
    );
    if (ownerId) {
      await grantIdentityRole(ownerId, 'food_merchant');
    }
    const res = await pool.query(`SELECT * FROM merchants WHERE id = $1`, [id]);
    return mapMerchant(res.rows[0]);
  });

  app.post('/v1/food/ops/merchants/:id/assign-owner', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const { id } = req.params as { id: string };
    const body = z
      .object({
        ownerUserId: z.string().uuid().nullable().optional(),
        /** Local 9-digit or E.164; resolved against identity users. */
        ownerPhone: z.string().optional(),
      })
      .parse(req.body ?? {});

    let ownerId: string | null =
      body.ownerUserId === undefined ? null : body.ownerUserId;
    let ownerPhone: string | null = null;
    if (body.ownerPhone?.trim()) {
      const resolved = await resolveUserByPhone(body.ownerPhone.trim());
      ownerId = resolved.id;
      ownerPhone = resolved.phone;
    } else if (ownerId) {
      ownerPhone = await phoneForUserId(ownerId);
    }
    if (ownerId) {
      const taken = await pool.query(
        `SELECT id, name FROM merchants WHERE owner_user_id = $1 AND id <> $2`,
        [ownerId, id],
      );
      if (taken.rowCount) {
        throw new AppError(
          `That user already owns ${taken.rows[0].name}`,
          409,
          'already_owner',
        );
      }
    }
    const res = await pool.query(
      `UPDATE merchants
       SET owner_user_id = $2, owner_phone = $3
       WHERE id = $1 RETURNING *`,
      [id, ownerId, ownerPhone],
    );
    if (!res.rowCount) throw new AppError('Not found', 404, 'not_found');
    if (ownerId) {
      await grantIdentityRole(ownerId, 'food_merchant');
    }
    return mapMerchant(res.rows[0]);
  });

  app.post('/v1/food/ops/orders/:id/reassign', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const { id } = req.params as { id: string };
    const body = z
      .object({ riderId: z.string().uuid().nullable() })
      .parse(req.body ?? {});
    const order = await getOrder(id);
    if (!['ready', 'pickedUp', 'onTheWay'].includes(order.status)) {
      throw new AppError('Order not in delivery phase', 400, 'bad_status');
    }
    await pool.query(`UPDATE orders SET rider_id = $2 WHERE id = $1`, [
      id,
      body.riderId,
    ]);
    return getOrder(id);
  });

  app.post('/v1/food/ops/orders/:id/cancel', async (req) => {
    const user = requireAuth(req);
    requireRole(user, [...opsStaff]);
    const { id } = req.params as { id: string };
    const body = z
      .object({ reason: z.string().default('Cancelled by support') })
      .parse(req.body ?? {});
    const order = await getOrder(id);
    if (order.status === 'delivered') {
      throw new AppError('Already delivered', 400, 'locked');
    }
    if (order.status === 'cancelled') return order;
    await pool.query(
      `UPDATE orders SET status = 'cancelled', cancelled_at = NOW(), reject_reason = $2
       WHERE id = $1`,
      [id, body.reason],
    );
    return getOrder(id);
  });

  registerPartnerRoutes(app, pool, {
    mapMerchant,
    mapOrder,
    publicApiBase,
    extensionForMime,
  });

  await listen(app, port);
}

type CartLine = {
  item: MenuItemDto;
  quantity: number;
  selectedModifierIds: string[];
};

function isOps(roles: string[]) {
  return roles.some((r) => opsStaff.includes(r as (typeof opsStaff)[number]));
}

function coversSubcity(
  merchant: ReturnType<typeof mapMerchant>,
  subcity: string,
): boolean {
  const coverage = merchant.coverageSubcities;
  if (!coverage.length) return merchant.subcity === subcity;
  return coverage.includes(subcity);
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

/** Menu/orders mutations always require ownership of THAT restaurant only. */
async function requireOwnedMerchant(userId: string, _roles: string[]) {
  const res = await pool.query(
    `SELECT * FROM merchants WHERE owner_user_id = $1 LIMIT 1`,
    [userId],
  );
  if (!res.rowCount) {
    throw new AppError(
      'No restaurant linked to this account. Ask Food ops to assign you as owner.',
      403,
      'no_merchant',
    );
  }
  return mapMerchant(res.rows[0]);
}

async function resolveUserIdByPhone(rawPhone: string): Promise<string> {
  const user = await resolveUserByPhone(rawPhone);
  return user.id;
}

function assertMerchantOrder(
  order: ReturnType<typeof mapOrder>,
  merchantId: string,
) {
  if (order.merchantId !== merchantId) {
    throw new AppError('Forbidden', 403, 'forbidden');
  }
}

function assertRiderOrder(
  order: ReturnType<typeof mapOrder>,
  riderId: string,
) {
  if (order.riderId !== riderId) {
    throw new AppError('Not your job', 403, 'forbidden');
  }
}

async function completeWithOtp(id: string, otp: string) {
  const order = await getOrder(id);
  if (!['onTheWay', 'pickedUp'].includes(order.status)) {
    throw new AppError('Order is not out for delivery yet', 400, 'not_ready');
  }
  if (otp !== order.deliveryOtp) {
    throw new AppError('Wrong delivery OTP', 400, 'bad_otp');
  }
  await pool.query(`UPDATE orders SET status = 'delivered' WHERE id = $1`, [id]);
  return getOrder(id);
}

async function getCart(userId: string) {
  const res = await pool.query(`SELECT * FROM carts WHERE user_id = $1`, [
    userId,
  ]);
  if (!res.rowCount) {
    return {
      merchantId: null as string | null,
      lines: [] as CartLine[],
      subtotalEtb: 0,
    };
  }
  const lines = (res.rows[0].lines as CartLine[]) ?? [];
  const subtotalEtb = lines.reduce((sum, l) => {
    const mods = (l.item.modifiers ?? [])
      .filter((m: { id: string; priceEtb: number }) =>
        l.selectedModifierIds.includes(m.id),
      )
      .reduce((s: number, m: { priceEtb: number }) => s + m.priceEtb, 0);
    return sum + (l.item.priceEtb + mods) * l.quantity;
  }, 0);
  return {
    merchantId: res.rows[0].merchant_id as string | null,
    lines,
    subtotalEtb,
  };
}

async function saveCart(
  userId: string,
  merchantId: string | null,
  lines: CartLine[],
) {
  await pool.query(
    `INSERT INTO carts (user_id, merchant_id, lines, updated_at)
     VALUES ($1,$2,$3,NOW())
     ON CONFLICT (user_id) DO UPDATE
     SET merchant_id = EXCLUDED.merchant_id,
         lines = EXCLUDED.lines,
         updated_at = NOW()`,
    [userId, merchantId, JSON.stringify(lines)],
  );
}

async function getOrder(id: string) {
  const res = await pool.query(`SELECT * FROM orders WHERE id = $1`, [id]);
  if (!res.rowCount) throw new AppError('Order not found', 404, 'not_found');
  return mapOrder(res.rows[0]);
}

async function simulatePipeline(orderId: string) {
  const steps: Array<[string, number]> = [
    ['confirmed', 2000],
    ['preparing', 3000],
    ['ready', 2000],
    ['pickedUp', 2000],
    ['onTheWay', 2000],
  ];
  for (const [status, wait] of steps) {
    await new Promise((r) => setTimeout(r, wait));
    const cur = await pool.query(`SELECT status FROM orders WHERE id = $1`, [
      orderId,
    ]);
    if (!cur.rowCount) return;
    if (['cancelled', 'delivered'].includes(cur.rows[0].status)) return;
    await pool.query(`UPDATE orders SET status = $2 WHERE id = $1`, [
      orderId,
      status,
    ]);
  }
}

function sameMods(a: string[], b: string[]) {
  if (a.length !== b.length) return false;
  const sa = [...a].sort();
  const sb = [...b].sort();
  return sa.every((v, i) => v === sb[i]);
}

type ModifierDto = { id: string; name: string; priceEtb: number };

type MenuItemDto = {
  id: string;
  merchantId: string;
  name: string;
  description: string;
  priceEtb: number;
  photoUrl: string;
  available: boolean;
  modifiers: ModifierDto[];
};

type MerchantDto = {
  id: string;
  name: string;
  kind: string;
  subcity: string;
  isOpen: boolean;
  etaMinutes: number;
  deliveryFeeEtb: number;
  minOrderEtb: number;
  rating: number;
  coverUrl: string;
  hoursLabel: string;
  ownerUserId: string | null;
  ownerPhone: string | null;
  selfDelivery: boolean;
  coverageSubcities: string[];
  deliveryOrgIds: string[];
  pickupLat: number | null;
  pickupLng: number | null;
};

type OrderDto = {
  id: string;
  customerId: string;
  merchantId: string;
  deliveryOrgId: string | null;
  deliveryDistanceKm: number | null;
  riderId: string | null;
  lines: unknown;
  address: unknown;
  notes: string;
  subtotalEtb: number;
  deliveryFeeEtb: number;
  grandTotalEtb: number;
  status: string;
  deliveryOtp: string;
  createdAt: unknown;
  cancelledAt: unknown;
  rejectReason: string | null;
  paymentMethod: 'cashOnDelivery';
};

function mapMerchant(row: Record<string, unknown>): MerchantDto {
  const coverageRaw = row.coverage_subcities;
  let coverageSubcities: string[] = [];
  if (Array.isArray(coverageRaw)) {
    coverageSubcities = coverageRaw.map(String);
  }
  const deliveryOrgRaw = row.delivery_org_ids;
  const deliveryOrgIds = Array.isArray(deliveryOrgRaw)
    ? deliveryOrgRaw.map(String)
    : [];
  return {
    id: row.id as string,
    name: row.name as string,
    kind: row.kind as string,
    subcity: row.subcity as string,
    isOpen: row.is_open as boolean,
    etaMinutes: row.eta_minutes as number,
    deliveryFeeEtb: row.delivery_fee_etb as number,
    minOrderEtb: row.min_order_etb as number,
    rating: Number(row.rating),
    coverUrl: row.cover_url as string,
    hoursLabel: row.hours_label as string,
    ownerUserId: (row.owner_user_id as string | null) ?? null,
    ownerPhone: (row.owner_phone as string | null) ?? null,
    selfDelivery: Boolean(row.self_delivery),
    coverageSubcities,
    deliveryOrgIds,
    pickupLat: row.pickup_lat == null ? null : Number(row.pickup_lat),
    pickupLng: row.pickup_lng == null ? null : Number(row.pickup_lng),
  };
}

function mapMenuItem(row: Record<string, unknown>): MenuItemDto {
  const modifiers = Array.isArray(row.modifiers)
    ? (row.modifiers as ModifierDto[])
    : [];
  return {
    id: row.id as string,
    merchantId: row.merchant_id as string,
    name: row.name as string,
    description: row.description as string,
    priceEtb: row.price_etb as number,
    photoUrl: row.photo_url as string,
    available: Boolean(row.available),
    modifiers,
  };
}

function mapOrder(row: Record<string, unknown>): OrderDto {
  const subtotal = row.subtotal_etb as number;
  const fee = row.delivery_fee_etb as number;
  return {
    id: row.id as string,
    customerId: row.customer_id as string,
    merchantId: row.merchant_id as string,
    deliveryOrgId: (row.delivery_org_id as string | null) ?? null,
    deliveryDistanceKm: row.delivery_distance_km == null ? null : Number(row.delivery_distance_km),
    riderId: (row.rider_id as string | null) ?? null,
    lines: row.lines,
    address: row.address,
    notes: (row.notes as string) ?? '',
    subtotalEtb: subtotal,
    deliveryFeeEtb: fee,
    grandTotalEtb: subtotal + fee,
    status: row.status as string,
    deliveryOtp: row.delivery_otp as string,
    createdAt: row.created_at,
    cancelledAt: row.cancelled_at,
    rejectReason: (row.reject_reason as string | null) ?? null,
    paymentMethod: 'cashOnDelivery',
  };
}

function mapPlace(row: Record<string, unknown>) {
  return {
    id: row.id,
    userId: row.user_id,
    label: row.label,
    subcity: row.subcity,
    details: row.details,
    latitude: row.latitude == null ? null : Number(row.latitude),
    longitude: row.longitude == null ? null : Number(row.longitude),
    createdAt: row.created_at,
  };
}

async function seed() {
  // No demo merchants/menus. Create them via Food ops + merchant console.
  // Remove legacy demo rows if they still exist from older builds.
  const demoMerchants = ['m-habesha', 'm-burger', 'm-mart', 'm-closed'];
  await pool.query(`DELETE FROM orders WHERE merchant_id = ANY($1::text[])`, [
    demoMerchants,
  ]);
  await pool.query(`DELETE FROM carts WHERE merchant_id = ANY($1::text[])`, [
    demoMerchants,
  ]);
  await pool.query(
    `DELETE FROM menu_items WHERE merchant_id = ANY($1::text[])
      OR id = ANY($2::text[])`,
    [
      demoMerchants,
      [
        'i-kitfo',
        'i-tibs',
        'i-burger',
        'i-shake',
        'i-milk',
        'i-bread',
        'i-eggs',
      ],
    ],
  );
  await pool.query(`DELETE FROM merchants WHERE id = ANY($1::text[])`, [
    demoMerchants,
  ]);
}

boot().catch((err) => {
  console.error(err);
  process.exit(1);
});
