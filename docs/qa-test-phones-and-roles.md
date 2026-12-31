# QA test phones & roles

**Guided step-by-step runbook (start here):** [qa-step-by-step-guide.md](./qa-step-by-step-guide.md)  
**User stories checklist:** [mvp-qa-guide.md](./mvp-qa-guide.md) · [`mvp-qa-guide.pdf`](./mvp-qa-guide.pdf)

Use these numbers on **https://maekel.pages.dev/** (backup: https://zewdnehnathan.github.io/maekel/) against **https://maekel-api.onrender.com**.

| Always the same | Value |
|-----------------|--------|
| OTP code | `555555` |
| Country code | `+251` |
| App entry | 9-digit local number (e.g. `911111111`) |

After granting a role in **Staff**, the target user must **sign out → OTP again** so the JWT picks up the new role.

Staff grants now **persist across Render restarts**. If `role_grants` only shows the four defaults (`ride_passenger`, `food_customer`, `market_buyer`, `market_seller`), the staff role was never granted (or was wiped by an older API build) — grant again from Staff.

---

## 1. Bootstrap admin (already wired)

| Local | E.164 | Roles (auto on login) | What to test |
|-------|-------|------------------------|--------------|
| `999999999` | `+251999999999` | `platform_admin`, `market_moderator`, `food_ops`, `food_merchant`, `food_rider`, `ride_ops`, `events_ops` (+ default customer roles) | Staff grants, Market/Food/Ride/Events ops, full admin paths |

This phone is set via `ADMIN_PHONES` on Render. Log in first with it, then create/grant the accounts below.

---

## 2. Suggested test roster (create these)

Every new user also gets defaults: `ride_passenger`, `food_customer`, `market_buyer`, `market_seller`, `events_attendee`, `events_organizer`.

| # | Local (type in app) | E.164 | Grant these roles (Staff) | Persona | What to test |
|---|---------------------|-------|---------------------------|---------|--------------|
| 1 | `911111111` | `+251911111111` | *(none — defaults only)* | Everyday customer | Ride passenger, Food order, Market buy/sell, Events RSVP/host |
| 2 | `922222222` | `+251922222222` | `market_moderator` | Market reviewer | Market ops: approve/reject ads, reports, categories |
| 3 | `933333333` | `+251933333333` | `market_ops` | Market ops (non-moderator label) | Same Market ops access as moderator |
| 4 | `944444444` | `+251944444444` | `food_ops` | Food ops | Food ops board, onboard merchant, assign owner, support cancel |
| 5 | `955555555` | `+251955555555` | `food_merchant` | Restaurant staff | Merchant console: **only their** menu + accept/prepare/ready |
| 6 | `966666666` | `+251966666666` | `food_rider` | Food rider | Claim job → pickup → on the way → OTP + COD |
| 7 | `977777777` | `+251977777777` | *(defaults only)* | Second customer | Place orders against restaurant #5; Market buyer |
| 8 | `988888888` | `+251988888888` | `food_merchant` | Second restaurant | Prove they **cannot** edit restaurant #5’s menu |
| 10 | `900000010` | `+251900000010` | `events_ops` | Events moderator | Approve/reject/cancel events; suspend organizer |

**Optional**

| # | Local | E.164 | Grant | Persona |
|---|-------|-------|-------|---------|
| 9 | `900000001` | `+251900000001` | `platform_admin` | Backup admin (only if needed) |

Ride **driver mode** is available to any signed-in user, but they start **unapproved**. Grant `ride_ops` (or use bootstrap admin) → Ride ops → **Approve**, then the driver can go Online. Use customer #1 or #7 as the test driver.

## 2.1 Extra regular QA accounts (provisioned)

These ten accounts were created on the live QA identity service by signing in with mock OTP `555555`. Each is active and has the normal user roles only: `ride_passenger`, `food_customer`, `market_buyer`, `market_seller`, `events_attendee`, and `events_organizer`. None has a staff or operations role. Use separate browser sessions when testing multiple accounts at once.

| # | Local number | E.164 | Roles | Suggested use |
|---|--------------|-------|-------|---------------|
| 11 | `900000011` | `+251900000011` | Regular user defaults | Extra Food / Market customer |
| 12 | `900000012` | `+251900000012` | Regular user defaults | Extra Food / Market customer |
| 13 | `900000013` | `+251900000013` | Regular user defaults | Extra Food / Market customer |
| 14 | `900000014` | `+251900000014` | Regular user defaults | Extra Food / Market customer |
| 15 | `900000015` | `+251900000015` | Regular user defaults | Extra Food / Market customer |
| 16 | `900000016` | `+251900000016` | Regular user defaults | Extra Food / Market customer |
| 17 | `900000017` | `+251900000017` | Regular user defaults | Extra Food / Market customer |
| 18 | `900000018` | `+251900000018` | Regular user defaults | Extra Food / Market customer |
| 19 | `900000019` | `+251900000019` | Regular user defaults | Extra Food / Market customer |
| 20 | `900000020` | `+251900000020` | Regular user defaults | Extra Food / Market customer |

Sign in with the local number and OTP `555555`. These are QA identities in the shared QA database; staff roles can be granted later from **Staff** if a test needs one.

---

## 3. How to create each account

1. Open the web app → enter **local** digits → OTP `555555`.
2. Log in as bootstrap admin `999999999`.
3. Home → **Staff**.
4. Enter the **local** 9 digits → choose role → **Grant**.
5. That person signs out and OTP again.

Repeat grants if someone needs more than one staff role.

---

## 4. Food restaurant ownership (important)

There is **no seeded restaurant/menu data**. Food browse stays empty until Food ops creates a merchant and a merchant adds dishes.

Menu edits are **owner-only**. Do not rely on “Claim a store” for restaurant staff.

1. Staff: grant `food_merchant` to `955555555`.
2. That user OTP once (so they exist in the DB).
3. Food ops (`944444444` or admin): **Food ops** → **create merchant** → set **Owner phone** = `955555555` (or Assign owner).
4. Restaurant staff (`955555555`) opens **Merchant** → add dishes/prices → kitchen queue.

Second restaurant test: create another merchant, assign `988888888`; confirm they cannot change the first restaurant’s dishes.

Market has **no seeded ads** — default categories are seeded, and Market ops can **Add category** or Edit existing ones. Users post ads; moderators approve them.

---

## 5. Happy-path scripts by role

### A. Customer (`911111111`)
- Market: post an ad → wait for moderator.
- Food: pick delivery pin → order COD → note OTP on order detail.
- Ride: request trip (separate driver session helps).

### B. Market moderator (`922222222`)
- Home → Market ops → Approve pending ads / handle reports.

### C. Food ops (`944444444`)
- Use **Food ops** (not Merchant console).
- Onboard restaurant → set **Owner phone** `955555555` (or Assign owner on the list).
- Order board: support cancel / clear rider if needed.
- Merchant console is for restaurant staff only; ops should not “claim” other stores.

### D. Restaurant (`955555555`)
- Merchant → Add dishes/prices → Accept → Preparing → Ready.
- Confirm they do **not** see other restaurants’ menus.

### E. Food rider (`966666666`)
- Food → Rider → Claim ready job → Pickup → On the way → Complete with customer OTP + COD.

### F. Platform admin (`999999999`)
- Staff grants/revokes.
- Market ops + Food ops shortcuts on Home.

---

## 6. Role cheat sheet

| Role | How you get it | Main screens |
|------|----------------|--------------|
| Defaults (customer/seller/passenger) | Automatic on OTP | Ride / Food / Market customer flows |
| `platform_admin` | `ADMIN_PHONES` or Staff | Staff, all ops |
| `market_moderator` / `market_ops` | Staff | `/market/ops` |
| `food_ops` | Staff | `/food/ops` |
| `food_merchant` | Staff + owner assign | `/food/console` (own store only) |
| `food_rider` | Staff | `/food/rider` |
| Ride driver | No staff role | `/ride/driver` |

---

## 7. Printable checklist

- [ ] `999999999` admin login + Staff works  
- [ ] `911111111` customer Market + Food + Ride  
- [ ] `922222222` Market approve  
- [ ] `944444444` Food ops onboard + assign owner `955555555`  
- [ ] `955555555` menu CRUD + kitchen queue  
- [ ] `966666666` rider OTP delivery  
- [ ] `988888888` cannot edit other restaurant  
- [ ] After every grant: target user re-OTP  

---

*Demo API may sleep on Render free tier — first request after idle can take ~30–60s.*
