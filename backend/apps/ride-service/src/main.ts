import {
  AppError,
  createPool,
  createService,
  databaseUrl,
  envInt,
  listen,
  migrate,
  requireAuth,
  requireRole,
  type AccessClaims,
} from '@maekel/shared';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import type { PoolClient } from 'pg';
import { z } from 'zod';
import { roadRoute, validateRouting } from './routing.js';
import { deliverPendingSafetyAlerts, safetyDeliveryMigration, validateSafetyDelivery } from './safety-delivery.js';

const port = envInt('RIDE_PORT', 3004);
const pool = createPool(databaseUrl('maekel_ride'));
const identityPool = createPool(databaseUrl('maekel_identity'));
const VEHICLE = 'Economy';
const OFFER_TTL_SEC = 45;
const QUOTE_TTL_SEC = 120;
const GPS_TTL_SEC = 40;
const OPEN = `status NOT IN ('completed', 'cancelled')`;
const tripIdParams = z.object({ id: z.uuid() });
const opsStaff = ['ride_ops', 'platform_admin'] as const;

const SERVICE_BBOX = {
  minLat: 8.83,
  maxLat: 9.15,
  minLng: 38.62,
  maxLng: 39.0,
};

const DEFAULT_CONFIG = {
  baseEtb: 100,
  perKmEtb: 16,
  minFareEtb: 120,
  offerRadiusKm: 8,
  etaBaseMin: 5,
  etaMinPerKm: 2.5,
};

async function boot() {
  if (process.env.MAEKEL_ENV === 'production' && !/^true$|^1$/i.test(process.env.POSTGRES_SSL ?? '')) {
    throw new Error('Production Ride requires verified PostgreSQL TLS');
  }
  validateRouting();
  validateSafetyDelivery();
  await migrate(pool, [
    `CREATE TABLE IF NOT EXISTS places (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      subcity TEXT NOT NULL,
      lat DOUBLE PRECISION,
      lng DOUBLE PRECISION,
      category TEXT
    )`,
    `ALTER TABLE places ADD COLUMN IF NOT EXISTS lat DOUBLE PRECISION`,
    `ALTER TABLE places ADD COLUMN IF NOT EXISTS lng DOUBLE PRECISION`,
    `ALTER TABLE places ADD COLUMN IF NOT EXISTS category TEXT`,
    `CREATE TABLE IF NOT EXISTS drivers (
      id TEXT PRIMARY KEY,
      user_id UUID,
      name TEXT NOT NULL,
      rating NUMERIC(2,1) NOT NULL,
      plate TEXT NOT NULL,
      car_model TEXT NOT NULL,
      photo_hint TEXT NOT NULL,
      phone_e164 TEXT NOT NULL,
      is_online BOOLEAN NOT NULL DEFAULT FALSE,
      is_approved BOOLEAN NOT NULL DEFAULT FALSE,
      last_lat DOUBLE PRECISION,
      last_lng DOUBLE PRECISION,
      last_location_at TIMESTAMPTZ
    )`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS last_lat DOUBLE PRECISION`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS last_lng DOUBLE PRECISION`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS last_location_at TIMESTAMPTZ`,
    `CREATE TABLE IF NOT EXISTS fare_quotes (
      id UUID PRIMARY KEY,
      pickup_id TEXT NOT NULL REFERENCES places(id),
      dropoff_id TEXT NOT NULL REFERENCES places(id),
      vehicle_class TEXT NOT NULL,
      total_etb INT NOT NULL,
      eta_minutes INT NOT NULL,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS pickup_lat DOUBLE PRECISION`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS pickup_lng DOUBLE PRECISION`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS dropoff_lat DOUBLE PRECISION`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS dropoff_lng DOUBLE PRECISION`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS distance_km NUMERIC(8,3)`,
    `CREATE TABLE IF NOT EXISTS trips (
      id UUID PRIMARY KEY,
      passenger_id UUID NOT NULL,
      pickup_id TEXT NOT NULL REFERENCES places(id),
      dropoff_id TEXT NOT NULL REFERENCES places(id),
      fare_etb INT NOT NULL,
      vehicle_class TEXT NOT NULL,
      status TEXT NOT NULL,
      driver_id TEXT REFERENCES drivers(id),
      passenger_rating INT,
      idempotency_key TEXT UNIQUE,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      completed_at TIMESTAMPTZ
    )`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS eta_minutes INT`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS offer_expires_at TIMESTAMPTZ`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS cancel_reason TEXT`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS pickup_lat DOUBLE PRECISION`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS pickup_lng DOUBLE PRECISION`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS dropoff_lat DOUBLE PRECISION`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS dropoff_lng DOUBLE PRECISION`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS distance_km NUMERIC(8,3)`,
    `CREATE TABLE IF NOT EXISTS misconduct_reports (
      id UUID PRIMARY KEY,
      trip_id UUID NOT NULL REFERENCES trips(id),
      reporter_user_id UUID NOT NULL,
      reporter_role TEXT NOT NULL,
      accused_user_id UUID NOT NULL,
      reason TEXT NOT NULL,
      note TEXT,
      status TEXT NOT NULL DEFAULT 'pending',
      review_note TEXT,
      reviewed_by UUID,
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      reviewed_at TIMESTAMPTZ
    )`,
    `CREATE TABLE IF NOT EXISTS ride_config (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS verification_ref TEXT`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS verified_by UUID`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS verified_at TIMESTAMPTZ`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS verification_expires_at TIMESTAMPTZ`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS vehicle_color TEXT`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS last_fix_at TIMESTAMPTZ`,
    `ALTER TABLE drivers ADD COLUMN IF NOT EXISTS profile_revision INT NOT NULL DEFAULT 0`,
    `CREATE UNIQUE INDEX IF NOT EXISTS drivers_verified_plate ON drivers (lower(plate))
     WHERE is_approved AND verification_ref IS NOT NULL`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS passenger_id UUID`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS quote_id UUID`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS assignment_version INT NOT NULL DEFAULT 0`,
    `ALTER TABLE fare_quotes ADD COLUMN IF NOT EXISTS route_points JSONB`,
    `ALTER TABLE trips ADD COLUMN IF NOT EXISTS route_points JSONB`,
    `ALTER TABLE trips DROP CONSTRAINT IF EXISTS trips_idempotency_key_key`,
    `CREATE UNIQUE INDEX IF NOT EXISTS trips_passenger_booking_key ON trips (passenger_id, idempotency_key)`,
    `CREATE UNIQUE INDEX IF NOT EXISTS trips_quote_once ON trips (quote_id)`,
    `CREATE UNIQUE INDEX IF NOT EXISTS trips_one_open_passenger ON trips (passenger_id) WHERE ${OPEN}`,
    `CREATE UNIQUE INDEX IF NOT EXISTS trips_one_open_driver ON trips (driver_id) WHERE ${OPEN} AND driver_id IS NOT NULL`,
    `CREATE INDEX IF NOT EXISTS trips_passenger_recent ON trips (passenger_id, created_at DESC)`,
    `CREATE INDEX IF NOT EXISTS trips_offer_expiry ON trips (offer_expires_at) WHERE status = 'matching'`,
    `CREATE INDEX IF NOT EXISTS drivers_dispatch_location ON drivers (last_location_at) WHERE is_online AND is_approved`,
    `CREATE UNIQUE INDEX IF NOT EXISTS misconduct_one_pending ON misconduct_reports (trip_id, reporter_user_id) WHERE status = 'pending'`,
    `CREATE TABLE IF NOT EXISTS ride_cash_receipts (
      trip_id UUID PRIMARY KEY REFERENCES trips(id), driver_id TEXT NOT NULL REFERENCES drivers(id),
      amount_etb INT NOT NULL CHECK (amount_etb >= 0), received_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE TABLE IF NOT EXISTS ride_audit (
      id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY, trip_id UUID REFERENCES trips(id),
      actor_id UUID, action TEXT NOT NULL, details JSONB NOT NULL DEFAULT '{}',
      created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
    )`,
    `CREATE TABLE IF NOT EXISTS ride_location_points (
      trip_id UUID NOT NULL REFERENCES trips(id), observed_at TIMESTAMPTZ NOT NULL,
      lat DOUBLE PRECISION NOT NULL, lng DOUBLE PRECISION NOT NULL, accuracy DOUBLE PRECISION NOT NULL,
      PRIMARY KEY (trip_id, observed_at)
    )`,
    `CREATE TABLE IF NOT EXISTS ride_messages (
      id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY, trip_id UUID NOT NULL REFERENCES trips(id),
      sender_id UUID NOT NULL, body TEXT NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
      assignment_version INT NOT NULL
    )`,
    `CREATE INDEX IF NOT EXISTS ride_messages_trip ON ride_messages (trip_id, id DESC)`,
    `ALTER TABLE misconduct_reports ADD COLUMN IF NOT EXISTS priority TEXT NOT NULL DEFAULT 'normal'`,
    `ALTER TABLE misconduct_reports ADD COLUMN IF NOT EXISTS escalation_status TEXT`,
    safetyDeliveryMigration,
  ]);
  await seed();
  await ensureDefaultConfig();

  const app = await createService({ name: 'ride-service', port });
  await expireStaleOffers();
  const dispatch = setInterval(() => {
    void expireStaleOffers().catch((error) => app.log.error(error, 'Ride dispatch sweep failed'));
  }, 5000);
  dispatch.unref();
  const safety = setInterval(() => {
    void deliverPendingSafetyAlerts(pool).catch((error) => app.log.error(error, 'Ride safety delivery sweep failed'));
  }, 5000);
  safety.unref();
  const retention = setInterval(() => {
    void pool.query(`DELETE FROM ride_location_points p WHERE p.observed_at < NOW() - INTERVAL '30 days'
      AND NOT EXISTS (SELECT 1 FROM misconduct_reports r WHERE r.trip_id = p.trip_id AND r.status = 'pending')`)
      .catch((error) => app.log.error(error, 'Ride location retention sweep failed'));
  }, 3600000);
  retention.unref();
  app.addHook('onClose', async () => {
    clearInterval(dispatch);
    clearInterval(safety);
    clearInterval(retention);
    await Promise.all([pool.end(), identityPool.end()]);
  });

  app.get('/v1/ride/ready', async () => {
    await Promise.all([pool.query('SELECT 1 FROM trips LIMIT 1'), identityPool.query('SELECT 1 FROM auth_sessions LIMIT 1')]);
    const overdue = await pool.query(`SELECT 1 FROM ride_safety_delivery d JOIN misconduct_reports r ON r.id = d.report_id
      WHERE d.delivered_at IS NULL AND r.priority = 'urgent' AND r.created_at < NOW() - INTERVAL '2 minutes' LIMIT 1`);
    return { ok: true, safetyDeliveryDelayed: !!(process.env.RIDE_SAFETY_WEBHOOK_URL && overdue.rowCount) };
  });

  app.get('/v1/ride/places', async () => {
    const res = await pool.query(
      `SELECT * FROM places WHERE id NOT LIKE 'pin-%' ORDER BY name`,
    );
    return { items: res.rows.map(mapPlace) };
  });

  app.get('/v1/ride/config', async () => getFareConfig());

  app.post('/v1/ride/driver/location', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const point = z.object({ lat: z.number().min(-90).max(90), lng: z.number().min(-180).max(180),
      accuracy: z.number().min(0).max(125), observedAt: z.iso.datetime({ offset: true }) }).parse(req.body);
    const observedAt = new Date(point.observedAt);
    if (!isInServiceArea(point.lat, point.lng) || Date.now() - observedAt.getTime() > GPS_TTL_SEC * 1000 ||
        observedAt.getTime() > Date.now() + 5000) {
      throw new AppError('A fresh, accurate location in the service area is required', 400, 'stale_gps');
    }
    const driver = await ensureDriver(user.sub, user.phone);
    const updated = await pool.query(
      `WITH fix AS (
         UPDATE drivers AS d SET last_lat = $2, last_lng = $3, last_location_at = NOW(), last_fix_at = $4
         WHERE id = $1 AND is_approved AND verification_expires_at > NOW()
           AND (last_fix_at IS NULL OR last_fix_at < $4) RETURNING id
       ), saved AS (
         INSERT INTO ride_location_points (trip_id, observed_at, lat, lng, accuracy)
         SELECT t.id, $4, $2, $3, $5 FROM trips t JOIN fix ON t.driver_id = fix.id
         WHERE t.status IN ('assigned','arriving','arrived','inProgress') ON CONFLICT DO NOTHING
       ) SELECT id FROM fix`, [driver.id, point.lat, point.lng, observedAt, point.accuracy],
    );
    if (!updated.rowCount) throw new AppError('Driver approval or a newer GPS fix is required', 409, 'gps_rejected');
    return { id: driver.id };
  });

  app.post('/v1/ride/quotes', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const body = z
      .object({
        pickupId: z.string().max(80).optional(),
        dropoffId: z.string().max(80).optional(),
        pickupLat: z.number().min(-90).max(90),
        pickupLng: z.number().min(-180).max(180),
        dropoffLat: z.number().min(-90).max(90),
        dropoffLng: z.number().min(-180).max(180),
      })
      .parse(req.body ?? {});

    if (!isInServiceArea(body.pickupLat, body.pickupLng)) {
      throw new AppError(
        'Pickup is outside the Addis Ababa service area',
        400,
        'out_of_area',
      );
    }
    if (!isInServiceArea(body.dropoffLat, body.dropoffLng)) {
      throw new AppError(
        'Drop-off is outside the Addis Ababa service area',
        400,
        'out_of_area',
      );
    }

    const directDistanceKm = haversineKm(
      body.pickupLat,
      body.pickupLng,
      body.dropoffLat,
      body.dropoffLng,
    );
    if (directDistanceKm < 0.2) {
      throw new AppError(
        'Pickup and drop-off are too close',
        400,
        'same_place',
      );
    }

    const route = await roadRoute(body.pickupLat, body.pickupLng, body.dropoffLat, body.dropoffLng);
    const distanceKm = route?.distanceKm ?? directDistanceKm;

    const pickupId = await resolvePlace(body.pickupId, body.pickupLat, body.pickupLng, 'Pickup pin');
    const dropoffId = await resolvePlace(body.dropoffId, body.dropoffLat, body.dropoffLng, 'Drop-off pin');
    if (pickupId === dropoffId) {
      throw new AppError('Pickup and dropoff must differ', 400, 'same_place');
    }

    const cfg = await getFareConfig();
    const total = Math.max(
      cfg.minFareEtb,
      Math.round(cfg.baseEtb + cfg.perKmEtb * distanceKm),
    );
    const eta = route?.etaMinutes ?? Math.max(
      3,
      Math.round(cfg.etaBaseMin + cfg.etaMinPerKm * distanceKm),
    );

    const id = crypto.randomUUID();
    const quote = await pool.query(
      `INSERT INTO fare_quotes (
        id, pickup_id, dropoff_id, vehicle_class, total_etb, eta_minutes,
        pickup_lat, pickup_lng, dropoff_lat, dropoff_lng, distance_km, passenger_id, route_points
      ) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$14::jsonb)
      RETURNING created_at + make_interval(secs => $13) AS expires_at`,
      [
        id,
        pickupId,
        dropoffId,
        VEHICLE,
        total,
        eta,
        body.pickupLat,
        body.pickupLng,
        body.dropoffLat,
        body.dropoffLng,
        distanceKm,
        user.sub,
        QUOTE_TTL_SEC,
        route ? JSON.stringify(route.points) : null,
      ],
    );
    return {
      id,
      expiresAt: quote.rows[0].expires_at,
      routePoints: route?.points ?? null,
      pickupId,
      dropoffId,
      vehicleClass: VEHICLE,
      totalEtb: total,
      etaMinutes: eta,
      distanceKm: Number(distanceKm.toFixed(2)),
      breakdown: {
        baseEtb: cfg.baseEtb,
        perKmEtb: cfg.perKmEtb,
        minFareEtb: cfg.minFareEtb,
        distanceKm: Number(distanceKm.toFixed(2)),
      },
    };
  });

  app.post('/v1/ride/trips', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { quoteId } = z.object({ quoteId: z.uuid() }).parse(req.body);
    const key = z.string().min(1).max(128).parse(req.headers['idempotency-key'] ?? quoteId);
    return transaction(async (client) => {
      // Serialize retries and different booking requests for the same passenger.
      await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [user.sub]);
      const prior = await client.query('SELECT * FROM trips WHERE passenger_id = $1 AND (idempotency_key = $2 OR quote_id = $3)', [user.sub, key, quoteId]);
      if (prior.rowCount) {
        if (prior.rows[0].quote_id !== quoteId) throw new AppError('Booking key already used', 409, 'booking_key_conflict');
        return mapTrip(prior.rows[0]);
      }
      const active = await client.query(`SELECT 1 FROM trips WHERE passenger_id = $1 AND ${OPEN} LIMIT 1`, [user.sub]);
      if (active.rowCount) throw new AppError('You already have an active trip', 409, 'active_trip');
      const id = crypto.randomUUID();
      const created = await client.query(
        `INSERT INTO trips (id, passenger_id, pickup_id, dropoff_id, fare_etb, vehicle_class, status,
           idempotency_key, eta_minutes, pickup_lat, pickup_lng, dropoff_lat, dropoff_lng, distance_km, quote_id, offer_expires_at, route_points)
         SELECT $1, passenger_id, pickup_id, dropoff_id, total_etb, vehicle_class, 'matching',
           $2, eta_minutes, pickup_lat, pickup_lng, dropoff_lat, dropoff_lng, distance_km, id, NOW() + make_interval(secs => $5), route_points
         FROM fare_quotes WHERE id = $3 AND passenger_id = $4 AND created_at > NOW() - make_interval(secs => $6)
         RETURNING *`, [id, key, quoteId, user.sub, OFFER_TTL_SEC, QUOTE_TTL_SEC],
      );
      if (!created.rowCount) throw new AppError('Request a new fare quote', 409, 'quote_expired');
      await audit(client, 'booking_created', user.sub, id);
      return mapTrip(created.rows[0]);
    });
  });

  app.get('/v1/ride/trips/active', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const res = await pool.query(
      `SELECT * FROM trips
       WHERE passenger_id = $1
         AND status NOT IN ('completed','cancelled')
       ORDER BY created_at DESC LIMIT 1`,
      [user.sub],
    );
    return res.rowCount ? mapTrip(res.rows[0]) : null;
  });

  app.get('/v1/ride/trips', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { before, beforeId, limit } = z.object({ before: z.iso.datetime({ offset: true }).optional(),
      beforeId: z.uuid().optional(), limit: z.coerce.number().int().min(1).max(100).default(30) }).parse(req.query);
    const res = await pool.query(
      `SELECT t.*, r.received_at AS cash_received_at FROM trips t LEFT JOIN ride_cash_receipts r ON r.trip_id = t.id
       WHERE passenger_id = $1 AND ($2::timestamptz IS NULL OR
         (t.created_at, t.id) < ($2::timestamptz, COALESCE($3::uuid, '00000000-0000-0000-0000-000000000000')))
       ORDER BY t.created_at DESC, t.id DESC LIMIT $4`,
      [user.sub, before, beforeId, limit],
    );
    const last = res.rows.at(-1);
    return { items: res.rows.map(mapTrip), next: res.rows.length === limit ? { before: last.created_at, beforeId: last.id } : null };
  });

  app.get('/v1/ride/trips/:id', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    return mapTrip(await tripForParticipant(id, user.sub));
  });

  app.post('/v1/ride/trips/:id/cancel', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    return cancelTrip(id, user.sub, 'passenger_cancel', 'passenger');
  });

  app.post('/v1/ride/trips/:id/rate', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    const { stars } = z.object({ stars: z.number().int().min(1).max(5) }).parse(req.body);
    return transaction(async (client) => {
      const updated = await client.query(`UPDATE trips SET passenger_rating = $3
        WHERE id = $1 AND passenger_id = $2 AND status = 'completed' AND passenger_rating IS NULL RETURNING *`,
        [id, user.sub, stars]);
      if (!updated.rowCount) {
        const existing = await client.query('SELECT * FROM trips WHERE id = $1 AND passenger_id = $2', [id, user.sub]);
        if (existing.rows[0]?.passenger_rating === stars) return mapTrip(existing.rows[0]);
        throw new AppError('Trip rating is unavailable or already recorded', 409, 'rating_unavailable');
      }
      return mapTrip(updated.rows[0]);
    });
  });

  app.get('/v1/ride/driver/me', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    return ensureDriver(user.sub, user.phone, user.roles);
  });

  app.put('/v1/ride/driver/profile', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const body = z.object({ name: z.string().trim().min(2).max(90), plate: z.string().trim().min(3).max(24),
      carModel: z.string().trim().min(2).max(70), vehicleColor: z.string().trim().min(2).max(30) }).parse(req.body);
    const driver = await ensureDriver(user.sub, user.phone);
    return transaction(async (client) => {
      await client.query('SELECT 1 FROM drivers WHERE id = $1 FOR UPDATE', [driver.id]);
      const active = await client.query(`SELECT 1 FROM trips WHERE driver_id = $1 AND ${OPEN}`, [driver.id]);
      if (active.rowCount) throw new AppError('Finish the active ride before changing vehicles', 409, 'active_trip');
      const updated = await client.query(
        `UPDATE drivers SET name = $2, plate = upper($3), car_model = $4, vehicle_color = $5,
           photo_hint = left($2, 2), is_approved = FALSE, is_online = FALSE, profile_revision = profile_revision + 1,
           verification_ref = NULL, verified_by = NULL, verified_at = NULL, verification_expires_at = NULL
         WHERE id = $1 RETURNING *`, [driver.id, body.name, body.plate, body.carModel, body.vehicleColor],
      );
      await audit(client, 'driver_profile_updated', user.sub, null, { driverId: driver.id });
      return mapDriver(updated.rows[0]);
    });
  });

  app.post('/v1/ride/driver/online', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { online } = z.object({ online: z.boolean() }).parse(req.body);
    const driver = await ensureDriver(user.sub, user.phone);
    const updated = await pool.query(
      `UPDATE drivers SET is_online = $2 WHERE id = $1 AND (NOT $2 OR
       (is_approved AND verification_expires_at > NOW() AND last_fix_at > NOW() - make_interval(secs => $3)))
       RETURNING *`, [driver.id, online, GPS_TTL_SEC],
    );
    if (!updated.rowCount) throw new AppError('Verified driver approval and a fresh GPS fix are required', 403, 'not_ready');
    return mapDriver(updated.rows[0]);
  });

  app.get('/v1/ride/driver/offers', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const driver = await ensureDriver(user.sub, user.phone);
    if (!driver.isApproved || !driver.isOnline || driver.lat == null || driver.lng == null) return { items: [] };
    const cfg = await getFareConfig();
    const res = await pool.query(
      `SELECT * FROM trips
       WHERE status = 'matching' AND passenger_id <> $1 AND offer_expires_at > NOW()
       AND NOT EXISTS (SELECT 1 FROM trips WHERE driver_id = $2 AND ${OPEN})
       AND 6371 * acos(LEAST(1, GREATEST(-1,
         sin(radians($3::float8)) * sin(radians(pickup_lat)) +
         cos(radians($3::float8)) * cos(radians(pickup_lat)) * cos(radians(pickup_lng - $4::float8))))) <= $5
       AND pickup_lat IS NOT NULL AND pickup_lng IS NOT NULL
       ORDER BY created_at LIMIT 40`, [user.sub, driver.id, driver.lat, driver.lng, cfg.offerRadiusKm],
    );
    // Show the exact pickup only after assignment.
    return { items: res.rows.map(row => ({ ...mapTrip(row), passengerId: '',
      pickupLat: null, pickupLng: null, dropoffLat: null, dropoffLng: null, routePoints: null,
      pickupId: row.pickup_id.startsWith('pin-') ? '' : row.pickup_id,
      dropoffId: row.dropoff_id.startsWith('pin-') ? '' : row.dropoff_id })) };
  });

  app.get('/v1/ride/driver/active', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const driver = await ensureDriver(user.sub, user.phone, user.roles);
    const res = await pool.query(
      `SELECT * FROM trips
       WHERE driver_id = $1
         AND status NOT IN ('completed','cancelled','requested','matching')
       ORDER BY created_at DESC LIMIT 1`,
      [driver.id],
    );
    return res.rowCount ? mapTrip(res.rows[0]) : null;
  });

  app.get('/v1/ride/driver/earnings/today', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const driver = await ensureDriver(user.sub, user.phone);
    const result = await pool.query(
      `SELECT t.*, r.amount_etb AS cash_etb, r.received_at AS cash_received_at
       FROM ride_cash_receipts r JOIN trips t ON t.id = r.trip_id
       WHERE r.driver_id = $1 AND r.received_at >=
         (date_trunc('day', NOW() AT TIME ZONE 'Africa/Addis_Ababa') AT TIME ZONE 'Africa/Addis_Ababa')
       ORDER BY r.received_at DESC`, [driver.id],
    );
    return { totalEtb: result.rows.reduce((sum, row) => sum + row.cash_etb, 0), items: result.rows.map(mapTrip) };
  });

  app.get('/v1/ride/driver/history', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(30), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid history cursor', 400, 'validation_error'); } if (!cursor?.createdAt || !cursor.id || !z.uuid().safeParse(cursor.id).success || !z.iso.datetime({ offset: true }).safeParse(cursor.createdAt).success) throw new AppError('Invalid history cursor', 400, 'validation_error'); }
    const params: unknown[] = [user.sub]; let after = '';
    if (cursor) { params.push(cursor.createdAt, cursor.id); after = `AND (t.created_at, t.id) < ($2::timestamptz, $3)`; }
    params.push(q.limit + 1);
    const result = await pool.query(`SELECT t.*, r.received_at AS cash_received_at FROM trips t
      JOIN drivers d ON d.id = t.driver_id LEFT JOIN ride_cash_receipts r ON r.trip_id = t.id
      WHERE d.user_id = $1 AND t.status IN ('completed','cancelled') ${after} ORDER BY t.created_at DESC, t.id DESC LIMIT $${params.length}`, params);
    const hasMore = result.rows.length > q.limit; const rows = hasMore ? result.rows.slice(0, q.limit) : result.rows; const last = rows.at(-1);
    return { items: rows.map(mapTrip), next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null };
  });

  app.post('/v1/ride/driver/trips/:id/accept', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const driver = await ensureDriver(user.sub, user.phone);
    const { id } = tripIdParams.parse(req.params);
    const cfg = await getFareConfig();
    return transaction(async (client) => {
      const { rows } = await client.query('SELECT * FROM drivers WHERE id = $1 FOR UPDATE', [driver.id]);
      const current = mapDriver(rows[0]);
      if (!current.isApproved || !current.isOnline || current.lat == null || current.lng == null) {
        throw new AppError('Go online with an approved vehicle and live GPS', 403, 'offline');
      }
      const active = await client.query(`SELECT * FROM trips WHERE driver_id = $1 AND ${OPEN}`, [current.id]);
      if (active.rows[0]?.id === id) return mapTrip(active.rows[0]);
      if (active.rowCount) throw new AppError('Finish your current trip first', 409, 'active_trip');
      const offer = await client.query(`SELECT * FROM trips WHERE id = $1 AND status = 'matching' AND offer_expires_at > NOW()
        AND passenger_id <> $2 FOR UPDATE`, [id, user.sub]);
      if (!offer.rowCount) throw new AppError('Offer is no longer available', 409, 'offer_gone');
      const trip = mapTrip(offer.rows[0]);
      if (trip.pickupLat == null || trip.pickupLng == null ||
          haversineKm(current.lat, current.lng, trip.pickupLat, trip.pickupLng) > cfg.offerRadiusKm) {
        throw new AppError('Pickup is outside your offer radius', 403, 'too_far');
      }
      const assigned = await client.query(`UPDATE trips SET driver_id = $2, status = 'assigned', offer_expires_at = NULL,
        assignment_version = assignment_version + 1
        WHERE id = $1 AND status = 'matching' AND offer_expires_at > NOW() RETURNING *`, [id, current.id]);
      if (!assigned.rowCount) throw new AppError('Offer has expired', 409, 'offer_gone');
      await audit(client, 'driver_assigned', user.sub, id);
      return mapTrip(assigned.rows[0]);
    });
  });

  app.post('/v1/ride/driver/trips/:id/advance', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    const { expectedStatus } = z.object({ expectedStatus: z.enum(['assigned','arriving','arrived']) }).parse(req.body);
    const next = { assigned: 'arriving', arriving: 'arrived', arrived: 'inProgress' }[expectedStatus];
    return transaction(async (client) => {
      const trip = await tripForParticipant(id, user.sub, client, 'driver', true);
      if (trip.status === next) return mapTrip(trip);
      if (trip.status !== expectedStatus) throw new AppError('Trip status changed', 409, 'trip_state_changed');
      const updated = await client.query('UPDATE trips SET status = $2 WHERE id = $1 RETURNING *', [id, next]);
      await audit(client, next, user.sub, id);
      return mapTrip(updated.rows[0]);
    });
  });

  app.post('/v1/ride/driver/trips/:id/confirm-cash', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    return transaction(async (client) => {
      const trip = await tripForParticipant(id, user.sub, client, 'driver', true);
      if (trip.status === 'completed' && trip.cash_received_at) return mapTrip(trip);
      if (trip.status !== 'inProgress') throw new AppError('Only an in-progress ride can be settled', 409, 'trip_state_changed');
      const cash = await client.query(`INSERT INTO ride_cash_receipts (trip_id, driver_id, amount_etb)
        VALUES ($1, $2, $3) RETURNING received_at`, [id, trip.driver_id, trip.fare_etb]);
      const updated = await client.query(`UPDATE trips SET status = 'completed', completed_at = $2 WHERE id = $1 RETURNING *`,
        [id, cash.rows[0].received_at]);
      await audit(client, 'cash_received', user.sub, id, { amountEtb: trip.fare_etb });
      return mapTrip({ ...updated.rows[0], cash_received_at: cash.rows[0].received_at });
    });
  });

  app.post('/v1/ride/driver/trips/:id/report', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    const body = z.object({ reason: z.enum(['no_show','wrong_pin','other']), note: z.string().trim().max(200).optional() }).parse(req.body);
    return cancelTrip(id, user.sub, 'driver_report:' + body.reason, 'driver', body.note);
  });

  app.get('/v1/ride/drivers/:id', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = z.object({ id: z.string().max(80) }).parse(req.params);
    const result = await pool.query(`SELECT d.*, EXISTS (
        SELECT 1 FROM trips t WHERE t.driver_id = d.id AND t.passenger_id = $2
          AND t.status NOT IN ('completed','cancelled')) AS can_track,
        (SELECT avg(passenger_rating) FROM trips WHERE driver_id = d.id) AS rider_rating
      FROM drivers d WHERE d.id = $1 AND (d.user_id = $2 OR EXISTS (
        SELECT 1 FROM trips t WHERE t.driver_id = d.id AND t.passenger_id = $2))`, [id, user.sub]);
    if (!result.rowCount) throw new AppError('Driver not found', 404, 'not_found');
    return mapDriver(result.rows[0], result.rows[0].can_track || result.rows[0].user_id === user.sub);
  });

  app.get('/v1/ride/trips/:id/messages', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    const trip = await tripForParticipant(id, user.sub);
    const result = await pool.query(`SELECT sender_id = $2 AS mine, body, created_at AS "createdAt"
      FROM ride_messages WHERE trip_id = $1 AND assignment_version = $3 AND EXISTS (
        SELECT 1 FROM trips WHERE id = $1 AND driver_id = $4 AND assignment_version = $3)
      ORDER BY id DESC LIMIT 60`, [id, user.sub, trip.assignment_version, trip.driver_id]);
    return { items: result.rows.reverse() };
  });

  app.post('/v1/ride/trips/:id/messages', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    const { message } = z.object({ message: z.string().trim().min(1).max(500) }).parse(req.body);
    return transaction(async (client) => {
      const trip = await tripForParticipant(id, user.sub, client, undefined, true);
      if (!trip.driver_id || ['completed','cancelled'].includes(trip.status)) {
        throw new AppError('Trip chat is closed', 409, 'chat_closed');
      }
      const sent = await client.query(`INSERT INTO ride_messages (trip_id, sender_id, body, assignment_version)
        SELECT $1, $2, $3, $4 WHERE (SELECT COUNT(*) FROM ride_messages WHERE trip_id = $1
          AND sender_id = $2 AND created_at > NOW() - INTERVAL '1 minute') < 12 RETURNING id`,
        [id, user.sub, message, trip.assignment_version]);
      if (!sent.rowCount) throw new AppError('Please wait before sending more messages', 429, 'chat_rate_limit');
      return { ok: true };
    });
  });

  app.get('/v1/ride/ops/config', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    return getFareConfig();
  });

  app.patch('/v1/ride/ops/config', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const body = z
      .object({
        baseEtb: z.number().int().min(0).max(5000).optional(),
        perKmEtb: z.number().min(0).max(500).optional(),
        minFareEtb: z.number().int().min(0).max(10000).optional(),
        offerRadiusKm: z.number().min(1).max(50).optional(),
        etaBaseMin: z.number().min(0).max(60).optional(),
        etaMinPerKm: z.number().min(0).max(30).optional(),
      })
      .parse(req.body ?? {});
    const updates = Object.entries({ base_etb: body.baseEtb, per_km_etb: body.perKmEtb,
      min_fare_etb: body.minFareEtb, offer_radius_km: body.offerRadiusKm,
      eta_base_min: body.etaBaseMin, eta_min_per_km: body.etaMinPerKm })
      .filter(([, value]) => value !== undefined);
    await transaction(async (client) => {
      if (updates.length === 0) return;
      await client.query(`INSERT INTO ride_config (key, value) SELECT * FROM unnest($1::text[], $2::text[])
        ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value`,
      [updates.map(([key]) => key), updates.map(([, value]) => String(value))]);
      await audit(client, 'fare_config_changed', user.sub, null, Object.fromEntries(updates));
    });
    return getFareConfig();
  });

  app.get('/v1/ride/ops/drivers', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { approved?: boolean; name?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid driver cursor', 400, 'validation_error'); } if (cursor?.approved === undefined || !cursor.name || !cursor.id) throw new AppError('Invalid driver cursor', 400, 'validation_error'); }
    const params: unknown[] = []; let after = '';
    if (cursor) { params.push(cursor.approved, cursor.name, cursor.id); after = `WHERE (is_approved < $1 OR (is_approved = $1 AND (name, id) > ($2, $3)))`; }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM drivers ${after} ORDER BY is_approved DESC, name ASC, id ASC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(row => mapDriver(row)), next: hasMore && last ? Buffer.from(JSON.stringify({ approved: last.is_approved, name: last.name, id: last.id })).toString('base64url') : null };
  });

  app.post('/v1/ride/ops/drivers/:id/approve', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const { id } = z.object({ id: z.string().max(80) }).parse(req.params);
    const approval = z.discriminatedUnion('approved', [
      z.object({ approved: z.literal(true), caseReference: z.string().trim().min(3).max(100),
        profileRevision: z.number().int().nonnegative(),
        expiresAt: z.iso.datetime({ offset: true }), identityAndLicence: z.literal(true),
        vehicleAndInsurance: z.literal(true), backgroundAndTraining: z.literal(true) }),
      z.object({ approved: z.literal(false), note: z.string().trim().min(3).max(200) }),
    ]).parse(req.body);
    if (approval.approved && Date.parse(approval.expiresAt) <= Date.now()) {
      throw new AppError('Verification expiry must be in the future', 400, 'invalid_expiry');
    }
    return transaction(async (client) => {
      const updated = await client.query(`UPDATE drivers SET is_approved = $2, is_online = FALSE,
        verification_ref = $3, verified_by = CASE WHEN $2 THEN $4::uuid ELSE NULL END,
        verified_at = CASE WHEN $2 THEN NOW() ELSE NULL END, verification_expires_at = $5
        WHERE id = $1 AND user_id <> $4 AND (NOT $2 OR (profile_revision = $6 AND
          name <> '' AND plate <> '' AND plate <> 'AA-DEMO-01' AND car_model <> '' AND vehicle_color IS NOT NULL))
        RETURNING *`, [id, approval.approved, approval.approved ? approval.caseReference : null,
          user.sub, approval.approved ? approval.expiresAt : null, approval.approved ? approval.profileRevision : null]);
      if (!updated.rowCount) throw new AppError('Independent review and a complete driver profile are required', 409, 'verification_unavailable');
      await audit(client, approval.approved ? 'driver_verified' : 'driver_suspended', user.sub, null, { driverId: id, ...approval });
      return mapDriver(updated.rows[0]);
    });
  });

  app.get('/v1/ride/ops/trips/active', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const q = z.object({ limit: z.coerce.number().int().min(1).max(100).default(24), cursor: z.string().optional() }).parse(req.query ?? {});
    let cursor: { createdAt?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid trip cursor', 400, 'validation_error'); } if (!cursor?.createdAt || !cursor.id) throw new AppError('Invalid trip cursor', 400, 'validation_error'); }
    const params: unknown[] = []; let after = '';
    if (cursor) { params.push(cursor.createdAt, cursor.id); after = `AND (created_at, id) < ($1::timestamptz, $2)`; }
    params.push(q.limit + 1);
    const res = await pool.query(
      `SELECT * FROM trips
       WHERE status NOT IN ('completed','cancelled')
       ${after} ORDER BY created_at DESC, id DESC LIMIT $${params.length}`,
      params,
    );
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(mapTrip), next: hasMore && last ? Buffer.from(JSON.stringify({ createdAt: last.created_at, id: last.id })).toString('base64url') : null };
  });

  app.post('/v1/ride/ops/trips/:id/cancel', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const { id } = tripIdParams.parse(req.params);
    const { note } = z.object({ note: z.string().trim().min(3).max(200) }).parse(req.body);
    return cancelTrip(id, user.sub, 'ops_cancel', 'ops', note);
  });

  app.post('/v1/ride/ops/trips/:id/reoffer', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const { id } = tripIdParams.parse(req.params);
    const { note } = z.object({ note: z.string().trim().min(3).max(200) }).parse(req.body);
    return transaction(async (client) => {
      const trip = (await client.query('SELECT * FROM trips WHERE id = $1 FOR UPDATE', [id])).rows[0];
      if (!trip || !['assigned','arriving','arrived'].includes(trip.status)) {
        throw new AppError('Only pre-pickup trips can be reoffered', 409, 'trip_state_changed');
      }
      const updated = await client.query(`UPDATE trips SET driver_id = NULL, status = 'matching',
        offer_expires_at = NOW() + make_interval(secs => $2) WHERE id = $1 RETURNING *`, [id, OFFER_TTL_SEC]);
      await audit(client, 'trip_reoffered', user.sub, id, { note, previousDriverId: trip.driver_id });
      return mapTrip(updated.rows[0]);
    });
  });

  app.get('/v1/ride/ops/trips/:id/timeline', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const { id } = tripIdParams.parse(req.params);
    await audit(pool, 'timeline_accessed', user.sub, id);
    const [events, fixes] = await Promise.all([
      pool.query('SELECT actor_id, action, details, created_at FROM ride_audit WHERE trip_id = $1 ORDER BY id DESC LIMIT 100', [id]),
      pool.query('SELECT observed_at, lat, lng, accuracy FROM ride_location_points WHERE trip_id = $1 ORDER BY observed_at DESC LIMIT 500', [id]),
    ]);
    return { events: events.rows, locationPoints: fixes.rows };
  });

  app.post('/v1/ride/trips/:id/report-misconduct', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    const { id } = tripIdParams.parse(req.params);
    const report = z.object({ reason: z.enum(['unsafe_driving','harassment','rude_behavior','vehicle_issue','other']),
      note: z.string().trim().max(500).optional(), urgent: z.boolean().default(false) }).parse(req.body);
    return transaction(async (client) => {
      const trip = await tripForParticipant(id, user.sub, client, undefined, true);
      if (!trip.driver_user_id) throw new AppError('No driver on this trip', 409, 'no_driver');
      const accused = trip.is_passenger ? trip.driver_user_id : trip.passenger_id;
      const result = await client.query(`INSERT INTO misconduct_reports
        (id, trip_id, reporter_user_id, reporter_role, accused_user_id, reason, note, priority)
        VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
        ON CONFLICT (trip_id, reporter_user_id) WHERE status = 'pending' DO UPDATE
        SET priority = CASE WHEN excluded.priority = 'urgent' THEN 'urgent' ELSE misconduct_reports.priority END,
            note = CASE WHEN excluded.priority = 'urgent' THEN COALESCE(excluded.note, misconduct_reports.note)
              ELSE misconduct_reports.note END
        RETURNING *`, [crypto.randomUUID(), id, user.sub, trip.is_passenger ? 'passenger' : 'driver',
        accused, report.reason, report.note ?? null, report.urgent ? 'urgent' : 'normal']);
      await audit(client, report.urgent ? 'safety_report_urgent' : 'safety_report', user.sub, id, { reportId: result.rows[0].id });
      if (report.urgent) {
        await client.query(`WITH queued AS (INSERT INTO ride_safety_delivery (report_id) VALUES ($1)
            ON CONFLICT DO NOTHING RETURNING report_id)
          UPDATE misconduct_reports SET escalation_status = 'queued' WHERE id IN (SELECT report_id FROM queued)`, [result.rows[0].id]);
      }
      return mapMisconductReport(result.rows[0]);
    });
  });

  app.get('/v1/ride/ops/misconduct-reports', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const q = z
      .object({
        status: z
          .enum(['pending', 'warned', 'suspended', 'ignored', 'all'])
          .default('pending'),
        limit: z.coerce.number().int().min(1).max(100).default(24),
        cursor: z.string().optional(),
      })
      .parse(req.query ?? {});
    let cursor: { urgent?: boolean; createdAt?: string; id?: string } | undefined;
    if (q.cursor) { try { cursor = JSON.parse(Buffer.from(q.cursor, 'base64url').toString('utf8')); } catch { throw new AppError('Invalid report cursor', 400, 'validation_error'); } if (cursor?.urgent === undefined || !cursor.createdAt || !cursor.id) throw new AppError('Invalid report cursor', 400, 'validation_error'); }
    const params: unknown[] = []; const clauses: string[] = [];
    if (q.status !== 'all') { params.push(q.status); clauses.push(`status = $${params.length}`); }
    if (cursor) { params.push(cursor.urgent, cursor.createdAt, cursor.id); const u = params.length - 2; const c = params.length - 1; const i = params.length; clauses.push(`((priority = 'urgent') < $${u} OR ((priority = 'urgent') = $${u} AND (created_at, id) > ($${c}::timestamptz, $${i})))`); }
    params.push(q.limit + 1);
    const res = await pool.query(`SELECT * FROM misconduct_reports ${clauses.length ? `WHERE ${clauses.join(' AND ')}` : ''} ORDER BY (priority = 'urgent') DESC, created_at ASC, id ASC LIMIT $${params.length}`, params);
    const hasMore = res.rows.length > q.limit; const rows = hasMore ? res.rows.slice(0, q.limit) : res.rows; const last = rows.at(-1);
    return { items: rows.map(mapMisconductReport), next: hasMore && last ? Buffer.from(JSON.stringify({ urgent: last.priority === 'urgent', createdAt: last.created_at, id: last.id })).toString('base64url') : null };
  });

  app.post('/v1/ride/ops/misconduct-reports/:id/review', async (req) => {
    const user = await authorizeRide(requireAuth(req));
    requireRole(user, [...opsStaff]);
    const { id } = tripIdParams.parse(req.params);
    const body = z.object({ action: z.enum(['warn','suspend','ignore']),
      message: z.string().trim().max(280).optional(), note: z.string().trim().min(3).max(500) }).parse(req.body);
    return transaction(async (client) => {
      const report = (await client.query('SELECT * FROM misconduct_reports WHERE id = $1 FOR UPDATE', [id])).rows[0];
      if (!report) throw new AppError('Report not found', 404, 'not_found');
      if (report.status !== 'pending') throw new AppError('Already reviewed', 409, 'bad_status');
      if ([report.reporter_user_id, report.accused_user_id].includes(user.sub)) {
        throw new AppError('A separate operator must review this report', 403, 'forbidden');
      }
      const status = { warn: 'warned', suspend: 'suspended', ignore: 'ignored' }[body.action];
      if (body.action !== 'ignore') {
        await moderateIdentityUser({ userId: report.accused_user_id, action: body.action,
          message: body.message ?? 'A Ride safety report has been reviewed. Contact support for details.', note: body.note });
      }
      if (body.action === 'suspend') {
        await client.query('UPDATE drivers SET is_online = FALSE, is_approved = FALSE WHERE user_id = $1', [report.accused_user_id]);
      }
      const updated = await client.query(`UPDATE misconduct_reports SET status = $2, review_note = $3,
        reviewed_by = $4, reviewed_at = NOW() WHERE id = $1 RETURNING *`, [id, status, body.note, user.sub]);
      await audit(client, 'safety_report_reviewed', user.sub, report.trip_id, { reportId: id, action: body.action });
      return mapMisconductReport(updated.rows[0]);
    });
  });

  await listen(app, port);
}

function mapMisconductReport(row: Record<string, unknown>) {
  return {
    id: row.id,
    tripId: row.trip_id,
    reporterUserId: row.reporter_user_id,
    reporterRole: row.reporter_role,
    accusedUserId: row.accused_user_id,
    reason: row.reason,
    note: row.note,
    status: row.status,
    priority: row.priority,
    escalationStatus: row.escalation_status,
    reviewNote: row.review_note,
    reviewedBy: row.reviewed_by,
    createdAt: row.created_at,
    reviewedAt: row.reviewed_at,
  };
}

async function authorizeRide(user: AccessClaims): Promise<AccessClaims> {
  if (!user.sessionId || !z.uuid().safeParse(user.sessionId).success) {
    throw new AppError('Sign in again to use Ride', 401, 'session_expired');
  }
  const { rows } = await identityPool.query(
    `SELECT u.phone_e164, u.account_status,
       ARRAY(SELECT role FROM role_grants WHERE user_id = u.id) AS roles
     FROM users u WHERE u.id = $1 AND EXISTS (SELECT 1 FROM auth_sessions t
       WHERE t.user_id = u.id AND t.id = $2 AND t.revoked_at IS NULL AND t.expires_at > NOW())`,
    [user.sub, user.sessionId],
  );
  const account = rows[0];
  if (!account) throw new AppError('Sign in again to use Ride', 401, 'session_expired');
  if (account.account_status === 'suspended') throw new AppError('Account suspended', 403, 'account_suspended');
  return { ...user, phone: account.phone_e164, roles: account.roles };
}

async function moderateIdentityUser(input: {
  userId: string; action: 'warn' | 'suspend'; message?: string; note?: string;
}) {
  if (input.action === 'suspend') {
    await identityPool.query(`WITH suspended AS (UPDATE users SET account_status = 'suspended',
        warn_message = NULL, moderation_note = $2, moderated_at = NOW() WHERE id = $1 RETURNING id),
      sessions AS (UPDATE auth_sessions SET revoked_at = NOW()
        WHERE user_id IN (SELECT id FROM suspended) AND revoked_at IS NULL)
      UPDATE refresh_tokens SET revoked_at = NOW() WHERE revoked_at IS NULL
        AND user_id IN (SELECT id FROM suspended)`, [input.userId, input.note]);
  } else {
    await identityPool.query(`UPDATE users SET account_status = 'warned', warn_message = $2,
      moderation_note = $3, moderated_at = NOW() WHERE id = $1 AND account_status <> 'suspended'`,
      [input.userId, input.message, input.note]);
  }
}

async function transaction<T>(run: (client: PoolClient) => Promise<T>): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await run(client);
    await client.query('COMMIT');
    return result;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    client.release();
  }
}

async function audit(client: Pick<PoolClient, 'query'>, action: string, actor: string | null, tripId: string | null,
  details: Record<string, unknown> = {}) {
  await client.query('INSERT INTO ride_audit (action, actor_id, trip_id, details) VALUES ($1,$2,$3,$4)',
    [action, actor, tripId, details]);
}

async function tripForParticipant(id: string, userId: string, client: Pick<PoolClient, 'query'> = pool,
  role?: 'passenger' | 'driver', lock = false) {
  const condition = role === 'driver' ? 'd.user_id = $2' : role === 'passenger' ? 't.passenger_id = $2' :
    '(t.passenger_id = $2 OR d.user_id = $2)';
  const { rows } = await client.query(`SELECT t.*, r.received_at AS cash_received_at,
    t.passenger_id = $2 AS is_passenger, d.user_id AS driver_user_id
    FROM trips t LEFT JOIN drivers d ON t.driver_id = d.id
    LEFT JOIN ride_cash_receipts r ON t.id = r.trip_id
    WHERE t.id = $1 AND ${condition} ${lock ? 'FOR UPDATE OF t' : ''}`, [id, userId]);
  if (!rows[0]) throw new AppError('Trip not found', 404, 'not_found');
  return rows[0];
}

async function cancelTrip(id: string, userId: string, reason: string, actor: 'passenger' | 'driver' | 'ops', note?: string) {
  return transaction(async client => {
    const trip = actor === 'ops'
      ? (await client.query('SELECT * FROM trips WHERE id = $1 FOR UPDATE', [id])).rows[0]
      : await tripForParticipant(id, userId, client, actor, true);
    if (!trip) throw new AppError('Trip not found', 404, 'not_found');
    if (trip.status === 'cancelled' && trip.cancel_reason === reason) return mapTrip(trip);
    const allowed = actor === 'ops' ? !['completed','cancelled'].includes(trip.status) :
      ['requested','matching','assigned','arriving', ...(actor === 'driver' ? ['arrived'] : [])].includes(trip.status);
    if (!allowed) throw new AppError('Cannot cancel this trip', 409, 'trip_state_changed');
    const updated = await client.query(`UPDATE trips SET status = 'cancelled', cancel_reason = $2,
      offer_expires_at = NULL WHERE id = $1 RETURNING *`, [id, reason]);
    await audit(client, reason, userId, id, note ? { note } : {});
    return mapTrip(updated.rows[0]);
  });
}

function haversineKm(
  lat1: number,
  lng1: number,
  lat2: number,
  lng2: number,
): number {
  const R = 6371;
  const toRad = (d: number) => (d * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLng = toRad(lng2 - lng1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLng / 2) ** 2;
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

function isInServiceArea(lat: number, lng: number): boolean {
  return (
    lat >= SERVICE_BBOX.minLat &&
    lat <= SERVICE_BBOX.maxLat &&
    lng >= SERVICE_BBOX.minLng &&
    lng <= SERVICE_BBOX.maxLng
  );
}

async function ensureDefaultConfig() {
  for (const [key, value] of Object.entries({
    base_etb: String(DEFAULT_CONFIG.baseEtb),
    per_km_etb: String(DEFAULT_CONFIG.perKmEtb),
    min_fare_etb: String(DEFAULT_CONFIG.minFareEtb),
    offer_radius_km: String(DEFAULT_CONFIG.offerRadiusKm),
    eta_base_min: String(DEFAULT_CONFIG.etaBaseMin),
    eta_min_per_km: String(DEFAULT_CONFIG.etaMinPerKm),
  })) {
    await pool.query(
      `INSERT INTO ride_config (key, value) VALUES ($1,$2)
       ON CONFLICT (key) DO NOTHING`,
      [key, value],
    );
  }
}

async function getFareConfig() {
  const res = await pool.query(`SELECT key, value FROM ride_config`);
  const map = Object.fromEntries(
    res.rows.map((r) => [r.key as string, r.value as string]),
  );
  return {
    baseEtb: Number(map.base_etb ?? DEFAULT_CONFIG.baseEtb),
    perKmEtb: Number(map.per_km_etb ?? DEFAULT_CONFIG.perKmEtb),
    minFareEtb: Number(map.min_fare_etb ?? DEFAULT_CONFIG.minFareEtb),
    offerRadiusKm: Number(map.offer_radius_km ?? DEFAULT_CONFIG.offerRadiusKm),
    etaBaseMin: Number(map.eta_base_min ?? DEFAULT_CONFIG.etaBaseMin),
    etaMinPerKm: Number(map.eta_min_per_km ?? DEFAULT_CONFIG.etaMinPerKm),
    vehicleClass: VEHICLE,
  };
}

async function ensurePinPlace(lat: number, lng: number, label: string) {
  const id = `pin-${lat.toFixed(4)}-${lng.toFixed(4)}`;
  await pool.query(
    `INSERT INTO places (id, name, subcity, lat, lng)
     VALUES ($1,$2,'Addis',$3,$4)
     ON CONFLICT (id) DO UPDATE
     SET lat = EXCLUDED.lat, lng = EXCLUDED.lng`,
    [id, `${label} (${lat.toFixed(4)}, ${lng.toFixed(4)})`, lat, lng],
  );
  return id;
}

async function resolvePlace(hint: string | undefined, lat: number, lng: number, label: string) {
  if (hint) {
    const { rows } = await pool.query('SELECT lat, lng FROM places WHERE id = $1', [hint]);
    const place = rows[0];
    if (place?.lat != null && place.lng != null && haversineKm(lat, lng, place.lat, place.lng) <= 0.025) return hint;
  }
  return ensurePinPlace(lat, lng, label);
}

async function ensureDriver(userId: string, phone: string, _roles?: string[]) {
  const id = 'drv-user-' + userId;
  await pool.query(`INSERT INTO drivers (id, user_id, name, rating, plate, car_model, photo_hint, phone_e164)
    VALUES ($1,$2,'',0,'','','',$3) ON CONFLICT (id) DO NOTHING`, [id, userId, phone]);
  const result = await pool.query('SELECT * FROM drivers WHERE id = $1', [id]);
  return mapDriver(result.rows[0]);
}

async function expireStaleOffers() {
  await pool.query(`WITH expired AS (
    UPDATE trips SET status = 'cancelled', cancel_reason = 'no_driver', offer_expires_at = NULL
    WHERE status IN ('requested','matching') AND COALESCE(offer_expires_at, created_at + INTERVAL '45 seconds') <= NOW()
    RETURNING id
  ) INSERT INTO ride_audit (trip_id, action) SELECT id, 'no_driver' FROM expired`);
}

function mapPlace(row: Record<string, unknown>) {
  return {
    id: row.id,
    name: row.name,
    subcity: row.subcity,
    lat: row.lat == null ? null : Number(row.lat),
    lng: row.lng == null ? null : Number(row.lng),
    category: row.category ?? null,
  };
}

function mapTrip(row: Record<string, unknown>) {
  return {
    id: row.id,
    passengerId: row.passenger_id,
    pickupId: row.pickup_id,
    dropoffId: row.dropoff_id,
    fareEtb: row.fare_etb,
    vehicleClass: row.vehicle_class,
    status: row.status,
    driverId: row.driver_id,
    passengerRating: row.passenger_rating,
    createdAt: row.created_at,
    completedAt: row.completed_at,
    cashReceivedAt: row.cash_received_at ?? null,
    etaMinutes: row.eta_minutes == null ? null : Number(row.eta_minutes),
    offerExpiresAt: row.offer_expires_at ?? null,
    cancelReason: row.cancel_reason ?? null,
    pickupLat: row.pickup_lat == null ? null : Number(row.pickup_lat),
    pickupLng: row.pickup_lng == null ? null : Number(row.pickup_lng),
    dropoffLat: row.dropoff_lat == null ? null : Number(row.dropoff_lat),
    dropoffLng: row.dropoff_lng == null ? null : Number(row.dropoff_lng),
    distanceKm: row.distance_km == null ? null : Number(row.distance_km),
    routePoints: row.route_points ?? null,
  };
}

function mapDriver(row: Record<string, unknown>, showLocation = true) {
  const approved = row.is_approved === true && !!row.verification_expires_at &&
    new Date(String(row.verification_expires_at)).getTime() > Date.now();
  const fixAt = row.last_fix_at ? new Date(String(row.last_fix_at)).getTime() : 0;
  const hasFix = Date.now() - fixAt <= GPS_TTL_SEC * 1000 && row.last_lat != null && row.last_lng != null;
  return {
    id: row.id as string, userId: row.user_id, name: row.name as string,
    rating: Number(row.rider_rating ?? 0), plate: row.plate as string,
    carModel: row.car_model as string, vehicleColor: row.vehicle_color as string | null,
    photoHint: row.photo_hint as string, phoneE164: '',
    isOnline: approved && row.is_online === true && hasFix, isApproved: approved,
    onlineRequested: row.is_online === true,
    verificationExpiresAt: row.verification_expires_at ?? null,
    profileRevision: Number(row.profile_revision ?? 0),
    locationObservedAt: showLocation && hasFix ? row.last_fix_at : null,
    lat: showLocation && hasFix ? Number(row.last_lat) : null,
    lng: showLocation && hasFix ? Number(row.last_lng) : null,
  };
}

async function seed() {
  const places: Array<[string, string, string, number, number]> = [
    ['p-bole', 'Bole Atlas', 'Bole', 8.9978, 38.7869],
    ['p-airport', 'Bole International Airport', 'Bole', 8.9791887, 38.7965793],
    ['p-edna-mall', 'Edna Mall', 'Bole', 8.9974843, 38.7869305],
    ['p-cmc', 'CMC Michael', 'Yeka', 9.0231348, 38.8409685],
    ['p-piassa', 'Piassa', 'Arada', 9.033, 38.752],
    ['p-mexico', 'Mexico Square', 'Lideta', 9.0103817, 38.7444829],
    ['p-sarbet', 'Sarbet', 'Nifas Silk', 8.9806, 38.7578],
    ['p-meskel-square', 'Meskel Square', 'Kirkos', 9.0102293, 38.7606309],
    ['p-addis-stadium', 'Addis Ababa Stadium', 'Kirkos', 9.0133411, 38.7564184],
    ['p-national-museum', 'National Museum of Ethiopia', 'Arada', 9.0379782, 38.7618606],
    ['p-holy-trinity', 'Holy Trinity Cathedral', 'Arada', 9.0308012, 38.7664911],
    ['p-unity-park', 'Unity Park', 'Arada', 9.0245451, 38.7630151],
    ['p-entoto-park', 'Entoto Park', 'Gulele', 9.0854496, 38.7371907],
    ['p-merkato', 'Merkato', 'Addis Ketema', 9.0312817, 38.7375631],
    ['p-au-headquarters', 'African Union Headquarters', 'Kirkos', 9.0009975, 38.7421283],
    ['p-uneca', 'UNECA Headquarters', 'Kirkos', 9.0146819, 38.764534],
    ['p-national-palace', 'National Palace', 'Kirkos', 9.0162752, 38.7604062],
    ['p-hilton', 'Hilton Addis Ababa', 'Kirkos', 9.0187247, 38.7650277],
    ['p-skylight', 'Skylight Hotel', 'Kirkos', 9.0214482, 38.7648187],
    ['p-megenagna', 'Megenagna', 'Yeka', 9.0196149, 38.8016732],
    ['p-shola-market', 'Shola Market', 'Yeka', 9.0235011, 38.7942006],
    ['p-summit-medhanealem', 'Summit Medhanealem Church', 'Yeka', 9.0017043, 38.8401633],
    ['p-lafto', 'Lafto', 'Nifas Silk', 8.9470577, 38.7443279],
    ['p-ayat', 'Ayat', 'Yeka', 9.0345734, 38.8460555],
  ];
  for (const [id, name, subcity, lat, lng] of places) {
    await pool.query(
      `INSERT INTO places (id, name, subcity, lat, lng)
       VALUES ($1,$2,$3,$4,$5)
       ON CONFLICT (id) DO UPDATE
       SET name = EXCLUDED.name,
           subcity = EXCLUDED.subcity,
           lat = EXCLUDED.lat,
           lng = EXCLUDED.lng`,
      [id, name, subcity, lat, lng],
    );
  }

  const imported = JSON.parse(readFileSync(resolve(process.cwd(), 'apps/ride-service/data/destinations.json'), 'utf8')) as Array<{
    id: string; name: string; subcity: string; lat: number; lng: number; category: string;
  }>;
  for (const place of imported) {
    await pool.query(
      `INSERT INTO places (id, name, subcity, lat, lng, category)
       VALUES ($1,$2,$3,$4,$5,$6)
       ON CONFLICT (id) DO UPDATE SET name=EXCLUDED.name, subcity=EXCLUDED.subcity,
         lat=EXCLUDED.lat, lng=EXCLUDED.lng, category=EXCLUDED.category`,
      [place.id, place.name, place.subcity, place.lat, place.lng, place.category],
    );
  }

  await pool.query(`
    INSERT INTO drivers (id, name, rating, plate, car_model, photo_hint, phone_e164, is_online, is_approved, last_lat, last_lng, last_location_at)
    VALUES
    ('drv-1','Abebe G.',4.9,'AA-3-12345','Toyota Corolla','AG','+251911200001',FALSE,TRUE,9.01,38.78,NOW()),
    ('drv-2','Mulu S.',4.7,'AA-4-77821','Hyundai Accent','MS','+251911200002',FALSE,TRUE,9.02,38.76,NOW())
    ON CONFLICT (id) DO UPDATE
    SET last_lat = COALESCE(drivers.last_lat, EXCLUDED.last_lat),
        last_lng = COALESCE(drivers.last_lng, EXCLUDED.last_lng)
  `);
}

boot().catch((err) => {
  console.error(err);
  process.exit(1);
});
