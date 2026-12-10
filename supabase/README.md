# KAMPZA Supabase migrations

These SQL files are exported from the migration history of the active KAMPZA Supabase project `goclxohjewrafjndtngw`. They document the database changes already applied there.

Apply in filename/version order to recreate the schema. Auth users and Supabase Storage are intentionally not migrated here. File objects remain on the separate Backblaze B2 plan.

The active project currently has no migrated customer, vendor, product, order, wallet or payout rows.

## Edge Function secrets

The `resolve-account` and `paystack-verify` Edge Functions require the Supabase Edge Function secret `PAYSTACK_SECRET_KEY`. Add it in Supabase Dashboard → Edge Functions → Secrets. Never place this key in frontend code or commit it. Supabase provides `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` to Edge Functions.

The Brevo-dependent `notify-ts` and `admin-broadcast` flows and the PIN-based admin authentication flow are intentionally not deployed while the Auth/Brevo work is postponed.


## Production activation notes

- The new project's Auth user count is currently zero; existing Auth users were intentionally left untouched and have not been migrated.
- The `kampza_private.admin_members` table has no initial owner yet. Provision the owner by verified email after the project Auth account exists; do not open a public self-service admin bootstrap.
- The current `settings` row has `delivery_fee = 0` and `commission_pct = 0`. These were left at safe neutral defaults because the inaccessible source database's values could not be recovered. Confirm the business values before taking live orders.
- Account deletion records a request, but actual Auth identity removal remains pending the separate Auth migration.
- Cloudflare deployment must include the latest `wrangler.toml`, static assets and PWA files. The repository has `html_handling = \"auto\"` so the root URL resolves to `index.html`.
