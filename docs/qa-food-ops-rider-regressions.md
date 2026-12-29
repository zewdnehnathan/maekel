# Food operations and rider regression checks

Automated checks:

- From `backend`: `npm test -w @maekel/food-service` (route tests with mocked databases).
- From the project root: `flutter test test/food_ops_screen_test.dart test/food_rider_jobs_test.dart`.

After deploying the food service and updating the app, verify with test accounts:

1. Submit restaurant and delivery-company applications. Sign in as food ops and approve one and reject another. Reviewed applications should disappear from pending; approved owners should receive the appropriate role after signing in again.
2. In Food ops, select **Delivery company** in the onboarding form. Enter a company name and a registered owner's mobile number. Create it without submitting an application. Verify that the owner can open the delivery console after signing in again. Owners must have completed OTP registration first.
3. Make an order ready. Open two rider accounts that are eligible for that job. Claim with one rider: it should move to that rider's active jobs and disappear from both available lists after refresh. Repeat with a job on a later page.
4. On the assigned rider's job, verify the pickup restaurant and area, pickup phone, complete saved drop-off address, customer phone, notes, items, and COD amount. Customer phone is supplied only on that rider's assigned jobs.
5. If an order-board or customer-report request fails, pending applications and review actions should remain available with a section-specific error message.

The existing merchant schema stores pickup area and owner phone, not a separate street address or map coordinates. The drop-off details are the customer's saved address. These changes do not add missing address data.

Approval now uses a food-database transaction and locks the application during review. Identity role grants are in a separate database and are idempotent; this is not a distributed transaction. Previously created partial approvals are not automatically repaired or removed.
