import type { Db } from '@maekel/shared';

const hook = process.env.RIDE_SAFETY_WEBHOOK_URL;
const secret = process.env.RIDE_SAFETY_WEBHOOK_TOKEN;

export function validateSafetyDelivery() {
  if (process.env.MAEKEL_ENV === 'production' && (!hook || !secret)) {
    throw new Error('Production Ride requires an authenticated safety escalation webhook');
  }
  if (hook && (new URL(hook).protocol !== 'https:' || !secret)) {
    throw new Error('Ride safety delivery requires an HTTPS webhook and token');
  }
}

export const safetyDeliveryMigration = `CREATE TABLE IF NOT EXISTS ride_safety_delivery (
  report_id UUID PRIMARY KEY REFERENCES misconduct_reports(id), attempts INT NOT NULL DEFAULT 0,
  next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), delivered_at TIMESTAMPTZ
)`;

export async function deliverPendingSafetyAlerts(pool: Db) {
  if (!hook) return;
  // The deadline acts as a lease. A crashed worker leaves a retryable event.
  const result = await pool.query(`WITH due AS (
      SELECT report_id FROM ride_safety_delivery WHERE delivered_at IS NULL AND next_attempt_at <= NOW()
      ORDER BY next_attempt_at FOR UPDATE SKIP LOCKED LIMIT 4
    ) UPDATE ride_safety_delivery d SET attempts = d.attempts + 1,
      next_attempt_at = NOW() + make_interval(secs => LEAST(900, 30 * power(2, LEAST(d.attempts, 5))))
      FROM due WHERE due.report_id = d.report_id RETURNING d.report_id`);
  await Promise.all(result.rows.map(async ({ report_id }) => {
    const response = await fetch(hook, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(7000),
      headers: { 'content-type': 'application/json', authorization: `Bearer ${secret}`, 'Idempotency-Key': report_id },
      body: JSON.stringify({ type: 'ride.safety.urgent', reportId: report_id }),
    });
    if (!response.ok) return;
    await pool.query(`WITH delivered AS (UPDATE ride_safety_delivery SET delivered_at = NOW()
        WHERE report_id = $1 RETURNING report_id)
      UPDATE misconduct_reports SET escalation_status = 'delivered' WHERE id IN (SELECT report_id FROM delivered)`,
    [report_id]);
  }));
}
