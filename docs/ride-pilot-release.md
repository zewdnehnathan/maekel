# Ride pilot release

The pilot supports on-demand Economy rides in Addis Ababa with cash settlement. The existing `render.yaml` remains the demo configuration. Keep demo credentials, phone numbers, and databases separate from the pilot.

## Configure the pilot

- Use an always-on API host and separate managed PostgreSQL databases with verified TLS, backups, and a tested restore process. Configure `MAEKEL_ENV=production`, `POSTGRES_SSL=true`, and a unique `JWT_SECRET`. Size database pools against the host and database connection limits. Monitor `/v1/ride/ready`, quote failures, offer expiry, database saturation, and stale location rates. The readiness response reports `safetyDeliveryDelayed` separately so an outage in the receiving service does not restart the delivery worker.
- Set `AUTH_OTP_MODE=twilio` and provide `TWILIO_VERIFY_SERVICE_SID`, `TWILIO_ACCOUNT_SID`, and `TWILIO_AUTH_TOKEN` as server secrets. Verify SMS delivery with the Ethiopian carriers in pilot scope. Staff bootstrap requires an explicit `ADMIN_PHONES` list in production. Require new sign-ins on cutover because existing tokens lack the new Ride session binding. [Twilio Verify](https://www.twilio.com/docs/verify/api/verification)
- Configure `RIDE_ROUTING_URL` to an OSRM-compatible driving instance with up-to-date Addis road data. Road distance determines the quote and the returned route is drawn on the map. Forecasts are route estimates. Configure `RIDE_TILE_URL`, `RIDE_TILE_ATTRIBUTION`, and `RIDE_TILE_ATTRIBUTION_URL` in the Flutter build for the production map provider. [OSRM API](https://project-osrm.org/docs/v5.24.0/api/) · [OpenStreetMap tile policy](https://operations.osmfoundation.org/policies/tiles/)
- Staff Ride support while the pilot operates. Configure `RIDE_SAFETY_WEBHOOK_URL` and `RIDE_SAFETY_WEBHOOK_TOKEN` for the on-call system. It receives `ride.safety.urgent` with a report ID and uses that ID as the idempotency key. A successful delivery means the receiver accepted the message. The receiving team must acknowledge, triage, and follow its emergency procedure. Ops can review the report and trip timeline. Location samples expire after 30 days unless a report is pending. Review this retention policy with the pilot operator before collecting real trip data.
- Drivers enter their actual name and vehicle details in Drive. A separate ops reviewer checks identity, licence, vehicle, insurance, background, and training against the operator's restricted records, then records the evidence case reference and its earliest expiry. Editing a profile clears its approval. Existing demo approvals must go through this review. Keep the verification evidence in the operator's approved system.
- Sign native release builds with production certificates. Android production builds read `MAEKEL_ANDROID_KEYSTORE`, `MAEKEL_ANDROID_STORE_PASSWORD`, `MAEKEL_ANDROID_KEY_ALIAS`, and `MAEKEL_ANDROID_KEY_PASSWORD`. Verify Android foreground notification and iOS background-location settings on actual devices. Browser tabs may suspend location delivery when hidden. Dispatch excludes drivers after 40 seconds without a valid location fix.

## Database rollout

Take backups and rehearse the migrations on a copy. Before adding the one-open-trip and one-pending-report constraints, check existing rows and resolve any conflicts with Ops. The migration aborts if there are unresolved duplicates. Quotes created before the rollout must be requested again. Old completed trips remain in history and do not acquire inferred cash receipts. Previously open trips remain subject to their existing assignment and deadline.

```sql
SELECT passenger_id, count(*) FROM trips
WHERE status NOT IN ('completed', 'cancelled') GROUP BY passenger_id HAVING count(*) > 1;

SELECT driver_id, count(*) FROM trips
WHERE driver_id IS NOT NULL AND status NOT IN ('completed', 'cancelled')
GROUP BY driver_id HAVING count(*) > 1;

SELECT trip_id, reporter_user_id, count(*) FROM misconduct_reports
WHERE status = 'pending' GROUP BY trip_id, reporter_user_id HAVING count(*) > 1;
```

## Release checks

Run the isolated `apps/ride-service/test/ride-flow.test.mjs` test after compiling the shared, Identity, and Ride workspaces. Set `RUN_RIDE_INTEGRATION=1` and use localhost PostgreSQL with the two local databases. The test creates and removes isolated schemas.

On a staging environment with production-style dependencies, run a staffed two-phone ride through a route that actually exists. Check the following before opening booking to real passengers.

- Sign in, rotate the session during a trip, restart the driver app, and verify sign-out and suspension stop subsequent Ride access.
- Test with the screen locked, tab hidden, GPS permission denied, and the phone disconnected. Verify offers stop when the fix expires and the passenger sees that live tracking is unavailable.
- Test late driver accepts, double taps, competing bookings, reconnect and reoffer, app/service restart, and original-trip price consistency after an ops fare change.
- Verify the urgent alert reaches a staffed channel, the operator can see the route timeline, and the incident response process works during a real training drill.
- Test anticipated booking and location-update load, restore a backup, verify receipt reconciliation with Ops, and confirm mobile signing and store distribution for the pilot devices.

Scheduled rides, additional vehicle classes, wallet/card payments, and rewards are outside the cash pilot.
