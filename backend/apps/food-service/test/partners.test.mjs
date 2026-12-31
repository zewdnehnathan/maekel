import assert from 'node:assert/strict';
import test from 'node:test';
import Fastify from 'fastify';
import pg from 'pg';
import { signAccessToken } from '@maekel/shared';
import { deliveryDistanceKm, registerPartnerRoutes } from '../dist/partner_routes.js';

const ownerId = '00000000-0000-4000-8000-000000000001';
const appId = '00000000-0000-4000-8000-000000000002';
const application = { id: appId, kind: 'restaurant', status: 'pending',
  applicant_user_id: ownerId, applicant_phone: '+251911111111', title: 'Test partner', subcity: 'Bole' };

async function fixture(t, { kind = 'restaurant', failGrant = false } = {}) {
  const statements = [];
  t.mock.method(pg.Pool.prototype, 'query', async (sql) => {
    if (sql.includes('role_grants') && failGrant) throw new Error('Identity unavailable');
    return { rowCount: 1, rows: [{ id: ownerId, phone_e164: '+251911111111' }] };
  });
  const query = async (sql, params = []) => {
    statements.push(sql);
    if (sql.includes('FROM delivery_orgs WHERE is_active = TRUE AND id = ANY')) {
      const ids = Array.isArray(params[0]) ? params[0] : [];
      return { rowCount: ids.length, rows: ids.map(id => ({ id })) };
    }
    if (sql.includes('SELECT id FROM merchants WHERE owner_user_id') && sql.includes('LIMIT 1'))
      return { rowCount: 1, rows: [{ id: 'merchant-id' }] };
    if (sql.includes('SELECT * FROM merchant_applications'))
      return { rowCount: 1, rows: [{ ...application, kind }] };
    if (sql.includes('SELECT id FROM')) return { rowCount: 0, rows: [] };
    if (sql.includes('UPDATE merchant_applications'))
      return { rowCount: 1, rows: [{ ...application, kind,
        status: sql.includes("'rejected'") ? 'rejected' : 'approved' }] };
    return { rowCount: 1, rows: [{ id: 'org-id', name: 'Test partner', owner_user_id: ownerId }] };
  };
  const pool = { query, connect: async () => ({ query, release: () => statements.push('RELEASE') }) };
  const server = Fastify();
  server.setErrorHandler((error, _req, reply) => reply.code(error.statusCode ?? 500).send({ message: error.message }));
  registerPartnerRoutes(server, pool, { mapMerchant: row => row, mapOrder: row => row,
    publicApiBase: '', extensionForMime: () => '.jpg' });
  t.after(() => server.close());
  const request = (url, roles = ['food_ops'], payload = {}, method = 'POST') => server.inject({
    method, url, payload,
    headers: { authorization: `Bearer ${signAccessToken({ sub: ownerId, phone: '+251911111111', roles })}` },
  });
  return { request, statements };
}

test('restaurant can select multiple active delivery companies or clear to all', async t => {
  const { request, statements } = await fixture(t);
  const response = await request('/v1/food/merchant/delivery-partners',
    ['food_merchant'], { deliveryOrgIds: ['fleet-a', 'fleet-b', 'fleet-a'] }, 'PATCH');
  assert.equal(response.statusCode, 200, response.body);
  assert.ok(statements.some(sql => sql.includes('delivery_org_ids = $2::jsonb')));
  const clear = await request('/v1/food/merchant/delivery-partners',
    ['food_merchant'], { deliveryOrgIds: [] }, 'PATCH');
  assert.equal(clear.statusCode, 200, clear.body);
});

test('delivery quote multiplies company rate by the calculated distance', async t => {
  const previousFood = process.env.FOOD_ROUTING_URL;
  const previousRide = process.env.RIDE_ROUTING_URL;
  process.env.FOOD_ROUTING_URL = '';
  process.env.RIDE_ROUTING_URL = '';
  t.after(() => {
    if (previousFood === undefined) delete process.env.FOOD_ROUTING_URL;
    else process.env.FOOD_ROUTING_URL = previousFood;
    if (previousRide === undefined) delete process.env.RIDE_ROUTING_URL;
    else process.env.RIDE_ROUTING_URL = previousRide;
  });
  const pool = { query: async sql => {
    if (sql.includes('FROM merchants WHERE id')) return { rowCount: 1, rows: [{
      id: 'merchant-id', self_delivery: false, delivery_org_ids: ['fleet-a'],
      pickup_lat: 9, pickup_lng: 38.7,
    }] };
    if (sql.includes('FROM delivery_orgs')) return { rowCount: 1, rows: [{ id: 'fleet-a', delivery_fee_etb: 50 }] };
    return { rowCount: 0, rows: [] };
  } };
  const server = Fastify();
  server.setErrorHandler((error, _req, reply) => reply.code(error.statusCode ?? 500).send({ message: error.message }));
  registerPartnerRoutes(server, pool, { mapMerchant: row => row, mapOrder: row => row,
    publicApiBase: '', extensionForMime: () => '.jpg' });
  t.after(() => server.close());
  const directDistance = await deliveryDistanceKm(9, 38.7, 9.01, 38.7);
  const response = await server.inject({
    method: 'POST',
    url: '/v1/food/delivery/quote',
    payload: { merchantId: 'merchant-id', deliveryOrgId: 'fleet-a', deliveryLat: 9.01, deliveryLng: 38.7 },
    headers: { authorization: `Bearer ${signAccessToken({ sub: ownerId, phone: '+251911111111', roles: ['food_customer'] })}` },
  });
  assert.equal(response.statusCode, 200, response.body);
  assert.equal(response.json().feeEtb, Math.ceil(50 * directDistance));
  assert.equal(response.json().rateEtbPerKm, 50);
  assert.equal(response.json().distanceMethod, 'straight_line');
});

for (const kind of ['restaurant', 'delivery_org']) {
  test(`food ops can approve ${kind} applications`, async t => {
    const { request, statements } = await fixture(t, { kind });
    const response = await request(`/v1/food/ops/applications/${appId}/approve`);
    assert.equal(response.statusCode, 200, response.body);
    assert.equal(response.json().application.status, 'approved');
    assert.ok(statements.some(sql => sql.includes('FOR UPDATE')));
    assert.ok(statements.includes('COMMIT'));
    assert.equal(statements.at(-1), 'RELEASE');
  });
}

test('food ops can reject an application', async t => {
  const { request } = await fixture(t);
  const response = await request(`/v1/food/ops/applications/${appId}/reject`);
  assert.equal(response.statusCode, 200, response.body);
  assert.equal(response.json().status, 'rejected');
});

test('failed role grant rolls back approval so it can be retried', async t => {
  const { request, statements } = await fixture(t, { failGrant: true });
  const response = await request(`/v1/food/ops/applications/${appId}/approve`);
  assert.equal(response.statusCode, 500);
  assert.ok(statements.includes('ROLLBACK'));
  assert.ok(!statements.includes('COMMIT'));
  assert.equal(statements.at(-1), 'RELEASE');
});

test('food ops can directly create a delivery company', async t => {
  const { request, statements } = await fixture(t);
  const response = await request('/v1/food/ops/delivery-orgs', ['food_ops'], {
    name: 'Test partner', ownerPhone: '911111111',
  });
  assert.equal(response.statusCode, 200, response.body);
  assert.equal(response.json().ownerUserId, ownerId);
  assert.ok(statements.includes('COMMIT'));
});

test('customers cannot review applications or create delivery companies', async t => {
  const { request, statements } = await fixture(t);
  for (const url of [`/v1/food/ops/applications/${appId}/approve`,
    `/v1/food/ops/applications/${appId}/reject`, '/v1/food/ops/delivery-orgs']) {
    const response = await request(url, ['customer']);
    assert.equal(response.statusCode, 403, response.body);
  }
  assert.deepEqual(statements, []);
});
