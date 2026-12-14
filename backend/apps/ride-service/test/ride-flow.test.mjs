import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import test from 'node:test';
import pg from 'pg';
import { databaseUrl } from '../../../packages/shared/dist/index.js';

async function listen(server) {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return server.address().port;
}

async function unusedPort() {
  const server = createServer();
  const port = await listen(server);
  await new Promise(resolve => server.close(resolve));
  return port;
}

test('isolated Ride booking, recovery, safety and payment flow', {
  skip: process.env.RUN_RIDE_INTEGRATION !== '1', timeout: 75000,
}, async (t) => {
  const schema = 'ride_flow_' + crypto.randomUUID().replaceAll('-', '');
  const pools = [];
  const services = new Set();
  const router = createServer((_request, response) => {
    response.setHeader('content-type', 'application/json');
    response.end(JSON.stringify({ code: 'Ok', routes: [{ distance: 3100, duration: 660,
      geometry: { coordinates: [[38.781, 9.005], [38.799, 9.017]] } }] }));
  });
  t.after(async () => {
    for (const service of services) {
      if (service.exitCode === null && service.signalCode === null) {
        const closed = once(service, 'exit');
        service.kill();
        await closed;
      }
    }
    for (const pool of pools) {
      await pool.query(`DROP SCHEMA IF EXISTS ${schema} CASCADE`);
      await pool.end();
    }
    if (router.listening) await new Promise(resolve => router.close(resolve));
  });
  for (const database of ['maekel_identity', 'maekel_ride']) {
    const connectionString = databaseUrl(database);
    assert.ok(['127.0.0.1', 'localhost'].includes(new URL(connectionString).hostname));
    const pool = new pg.Pool({ connectionString });
    pools.push(pool);
    await pool.query(`CREATE SCHEMA ${schema}`);
    const isolated = new pg.Pool({ connectionString, options: `-c search_path=${schema}` });
    assert.equal((await isolated.query('SELECT current_schema() AS name')).rows[0].name, schema);
    await isolated.end();
  }
  const [identityPort, ridePort, routerPort] = await Promise.all([unusedPort(), unusedPort(), listen(router)]);
  const opsPhone = '+251900000009';
  const fixtureCode = '804197';
  const environment = {
    ...process.env,
    MAEKEL_ENV: 'test',
    AUTH_OTP_MODE: 'mock',
    MOCK_OTP_CODE: fixtureCode,
    ADMIN_PHONES: opsPhone,
    JWT_SECRET: randomBytes(32).toString('hex'),
    RIDE_SAFETY_WEBHOOK_URL: '',
    RIDE_ROUTING_URL: `http://127.0.0.1:${routerPort}`,
    IDENTITY_PORT: String(identityPort),
    RIDE_PORT: String(ridePort),
    PGOPTIONS: `-c search_path=${schema}`,
  };
  async function request(port, method, path, { token, body, status = 200, headers } = {}) {
    const response = await fetch(`http://127.0.0.1:${port}${path}`, {
      method, body: body === undefined ? undefined : JSON.stringify(body),
      headers: { ...(token && { Authorization: `Bearer ${token}` }),
        ...(body !== undefined && { 'content-type': 'application/json' }), ...headers },
      signal: AbortSignal.timeout(5000),
    });
    const raw = await response.text();
    assert.equal(response.status, status, `${method} ${path}: ${response.status === status ? '' : raw.slice(0,150)}`);
    return raw ? JSON.parse(raw) : null;
  }
  async function start(name, port) {
    const file = fileURLToPath(new URL(`../../${name}-service/dist/main.js`, import.meta.url));
    const service = spawn(process.execPath, [file], { env: environment, windowsHide: true, stdio: ['ignore', 'ignore', 'pipe'] });
    let errorOutput = '';
    service.stderr.on('data', chunk => { errorOutput = (errorOutput + chunk).slice(-2000); });
    services.add(service);
    for (let attempt = 0; attempt < 35; attempt++) {
      if (service.exitCode !== null) break;
      try { await request(port, 'GET', '/healthz'); return service; } catch { await delay(150); }
    }
    assert.fail(`${name} did not start against the isolated schema. ${errorOutput}`);
  }
  await start('identity', identityPort);
  const ride = await start('ride', ridePort);
  async function signIn(phone) {
    await request(identityPort, 'POST', '/v1/auth/otp/request', { body: { phone } });
    return request(identityPort, 'POST', '/v1/auth/otp/verify', { body: { phone, code: fixtureCode } });
  }
  const [passenger, driver, ops, other] = await Promise.all([
    signIn('+251900000001'), signIn('+251900000002'), signIn(opsPhone), signIn('+251900000003'),
  ]);
  const base = '/v1/ride';
  const call = (method, path, user, body, status = 200) => request(ridePort, method, base + path,
    { token: user.accessToken, body, status });
  const profile = await call('PUT', '/driver/profile', driver, { name: 'QA Driver', plate: 'QA-12345', carModel: 'QA Sedan', vehicleColor: 'Blue' });
  await call('POST', '/driver/online', driver, { online: true }, 403);
  await call('POST', `/ops/drivers/${profile.id}/approve`, ops, { approved: true, caseReference: 'QA case',
    expiresAt: new Date(Date.now() + 86400000).toISOString(), profileRevision: profile.profileRevision, identityAndLicence: true,
    vehicleAndInsurance: true, backgroundAndTraining: true });
  await call('POST', '/driver/location', driver, { lat: 9.005, lng: 38.781, accuracy: 15, observedAt: new Date().toISOString() });
  assert.equal((await call('POST', '/driver/online', driver, { online:true })).isOnline, true);
  const quote = await call('POST', '/quotes', passenger, { pickupLat: 9.005, pickupLng: 38.781, dropoffLat: 9.017, dropoffLng: 38.799 });
  assert.equal(quote.distanceKm, 3.1);
  assert.equal(quote.etaMinutes, 11);
  assert.equal(quote.routePoints.length, 2);
  const body = { quoteId: quote.id };
  await call('POST', '/trips', other, body, 409);
  const [booked, retry] = await Promise.all([call('POST','/trips',passenger,body), call('POST','/trips',passenger,body)]);
  assert.equal(booked.id, retry.id);
  assert.equal((await call('GET','/driver/offers',driver)).items[0].pickupLat, null);
  const trip = `/trips/${booked.id}`;
  const driverTrip = `/driver${trip}`;
  await call('GET', trip, other, undefined, 404);
  await call('POST', `${driverTrip}/accept`, driver, {});
  await call('POST', `${trip}/messages`, passenger, { message:'Ready' });
  assert.deepEqual((await call('GET', `${trip}/messages`, driver)).items.map(value => value.body), ['Ready']);
  await call('POST', `/ops${trip}/reoffer`, ops, { note: 'Driver changed before pickup' });
  await call('GET', `${trip}/messages`, driver, undefined, 404);
  await call('POST', `${driverTrip}/accept`, driver, {});
  assert.deepEqual((await call('GET', `${trip}/messages`, driver)).items, []);
  for (const expectedStatus of ['assigned','arriving','arrived']) {
    await call('POST', `${driverTrip}/advance`, driver, { expectedStatus });
  }
  const report = await call('POST', `${trip}/report-misconduct`, passenger, { reason:'other', urgent:true });
  assert.equal(report.priority, 'urgent');
  const closing = await Promise.all([call('POST', `${driverTrip}/confirm-cash`, driver, {}), call('POST', `${driverTrip}/confirm-cash`, driver, {})]);
  assert.equal(closing[0].cashReceivedAt, closing[1].cashReceivedAt);
  assert.equal((await call('GET', '/driver/earnings/today', driver)).totalEtb, quote.totalEtb);
  await call('POST', `${trip}/rate`, passenger, { stars:4 });
  const history = await call('GET', '/trips', passenger);
  assert.equal(history.items[0].passengerRating, 4);
  assert.equal(history.items[0].fareEtb, quote.totalEtb);
  const nextQuote = await call('POST', '/quotes', passenger, { pickupLat: 9.005, pickupLng: 38.781, dropoffLat: 9.017, dropoffLng: 38.799 });
  const pending = await call('POST', '/trips', passenger, { quoteId: nextQuote.id });
  const stopped = once(ride, 'exit');
  ride.kill();
  await stopped;
  await start('ride', ridePort);
  assert.equal((await call('GET', trip, passenger)).cashReceivedAt, closing[0].cashReceivedAt);
  assert.equal((await call('GET', `/trips/${pending.id}`, passenger)).status, 'matching');
  await call('POST', `/trips/${pending.id}/cancel`, passenger, {});
  const refreshed = await request(identityPort, 'POST', '/v1/auth/session/refresh', { body: { refreshToken: passenger.refreshToken } });
  await call('GET', trip, refreshed);
  await request(identityPort, 'POST', '/v1/auth/session/revoke', { body: { refreshToken: refreshed.refreshToken }, status:204 });
  await call('GET', trip, refreshed, undefined, 401);
});
