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
