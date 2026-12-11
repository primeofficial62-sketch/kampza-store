# KAMPZA on Cloudflare

## Current deployment architecture

- Cloudflare Worker: `kampza-store` (website assets + server-side API routes).
- Backblaze B2: private object storage bucket `kampza-storage`.
- Supabase: temporary compatibility dependency for existing login/session validation and the current vendor/conversation permission checks. This is not the final all-Cloudflare migration.

The Worker entry point is `src/index.js`. Wrangler configuration is `wrangler.toml`. Static website files are served through the Worker's `ASSETS` binding.

## Cloudflare build settings

- Root directory: `/`
- Build command: leave empty / none
- Deploy command: `npx wrangler deploy --config ./wrangler.toml`
- Production branch: `main`

Do not deploy this repository as an assets-only project. The `wrangler.toml` file declares the Worker entry point and static assets together.

## Worker variables and secrets

Add these to the `kampza-store` Worker only. Do not add them to the separate PRIME-CBT Worker.

| Name | Cloudflare setting | Value |
|---|---|---|
| `B2_KEY_ID` | Secret | Backblaze application key ID |
| `B2_APPLICATION_KEY` | Secret | Backblaze application key secret |
| `B2_BUCKET_NAME` | Variable | `kampza-storage` |
| `B2_REGION` | Variable | `us-east-005` |
| `B2_ENDPOINT` | Variable | `https://s3.us-east-005.backblazeb2.com` |
| `SUPABASE_URL` | Variable (temporary) | Existing KAMPZA Supabase project URL |
| `SUPABASE_ANON_KEY` | Secret or variable (temporary) | Existing KAMPZA Supabase anon key |

The Supabase entries are transitional because current authentication and permission checks still depend on that project. Do not add a service-role key to this Worker for the B2 routes.

## Implemented Worker routes

- `GET /api/health` — confirms that the Worker runtime is responding.
- `POST /api/b2-upload` — validates the current signed-in user and creates a short-lived B2 upload URL for approved vendor product images or permitted chat attachments. The browser uploads the file directly to the private B2 bucket using the signed URL.
- Product images, storefront chat photos, standalone chat photos, and payment receipt images now use the B2 upload flow. New chat message records store B2 object keys in `messages.image_path`.
- `GET /api/b2-download?key=...` — checks attachment visibility and creates a short-lived B2 download URL. Existing chat attachments that still have legacy Supabase Storage paths remain readable during the transition.
- `GET /api/b2-public?key=...` — creates a time-limited read URL for product objects.

B2 upload URLs expire after five minutes. Chat download URLs expire after fifteen minutes. Product image URLs expire after one hour.

## Important remaining migration work

This is the Cloudflare runtime foundation, not a completed backend migration. The storefront and account pages still use the existing Supabase client for authentication, database reads/writes, orders, wallets, vendor workflows and realtime features. Supabase Edge Function calls (including notification/email and payment verification) also need to be audited and migrated. The old PHP files are deliberately excluded from public static assets; their functionality must be ported to Worker routes before those features can be considered migrated.

Do not remove or disable the old backend until the replacement database, authentication, payments, email, scheduled jobs and realtime workflows have been migrated and tested.

## B2 browser upload CORS

The browser uploads directly to a short-lived signed B2 URL. Before testing uploads, configure the S3-compatible CORS rules on the `kampza-storage` bucket to allow the actual KAMPZA production origin, `PUT`, and the `Content-Type` request header. Use the exact deployed site origin (including `https://` and any `www` hostname) rather than a wildcard. Keep the bucket private. See Backblaze's [S3-compatible CORS guide](https://www.backblaze.com/docs/cloud-storage-enable-cors-with-the-s3-compatible-api).

The Worker issues signed upload URLs and performs authorization server-side; do not expose B2 application keys in browser code. New product images are stored as B2 object keys behind `/api/b2-public`; new chat and receipt images use `chat-files/` keys and `/api/b2-download`. Existing Supabase Storage objects are not automatically copied to B2; they remain readable while the old bucket is available.

## KAMPZA Admin Panel 2.0

The new owner console is served at `/admin/`; the legacy `/admin/admin.html` path redirects to it. It uses a four-digit PIN checked only by the Worker and an HttpOnly, Secure, SameSite=Strict session cookie. The PIN is not embedded in the HTML or GitHub source.

Configure these Worker secrets in Cloudflare → Workers & Pages → kampza-store → Settings → Variables and Secrets:

- `KAMPZA_ADMIN_PIN` — set to the owner's chosen four-digit PIN.
- `KAMPZA_ADMIN_SESSION_SECRET` — a unique random secret of at least 32 characters.
- `SUPABASE_SERVICE_ROLE_KEY` — the service_role secret from the KAMPZA Supabase project's API settings. Never put this key in browser code, GitHub, or a public variable.

The existing `SUPABASE_URL` Worker variable must point to the KAMPZA Supabase project. The Worker uses the service-role secret only after validating the signed admin session. Admin database operations are routed through the Worker; the service-role key is never returned to the browser.

The admin page at `/admin/` includes a live KPI dashboard; orders and order items; vendor listing inspection and pause/restore controls; vendor approval, rejection and suspension (approval is blocked until payout-bank verification); quote replies; customer records and wallet adjustments; Paystack transaction monitoring; vendor bank verification with automatic Paystack subaccount creation; vendor approval gated on a verified subaccount; payout completion with transfer references; account-deletion request review; promotions; homepage Advertising & Campaigns with real impression/click event counts; configurable flat service fee and three-working-day delivery SLA (weekends excluded); store settings; staff-role records; audit history; order events; push-subscription monitoring; and CSV export of the currently loaded records. Sensitive operations run through service-role-only database functions behind the signed owner session. The panel does not expose arbitrary record deletion. Staff roles can be provisioned and activated/deactivated, but individual staff sign-in and role-scoped sessions still require a separate authentication rollout; the current browser login remains owner-PIN based.

After setting the three secrets, deploy the `kampza-store` Worker using `npx wrangler deploy --config ./wrangler.toml` (Cloudflare only; do not deploy this repository through Vercel) and verify `https://kampza-store.kampzastore.workers.dev/admin/`. The PIN login will return a configuration error until all required secrets are present.
