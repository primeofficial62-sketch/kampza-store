# KAMPZA Supabase migrations

These SQL files are exported from the migration history of the active KAMPZA Supabase project `goclxohjewrafjndtngw`. They document the database changes already applied there.

Apply in filename/version order to recreate the schema. Auth users and Supabase Storage are intentionally not migrated here. File objects remain on the separate Backblaze B2 plan.

The active project currently has no migrated customer, vendor, product, order, wallet or payout rows.

## Edge Function secrets

The `resolve-account` and `paystack-verify` Edge Functions require the Supabase Edge Function secret `PAYSTACK_SECRET_KEY`. Add it in Supabase Dashboard → Edge Functions → Secrets. Never place this key in frontend code or commit it. Supabase provides `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` to Edge Functions.

The Brevo-dependent `notify-ts` and `admin-broadcast` flows and the PIN-based admin authentication flow are intentionally not deployed while the Auth/Brevo work is postponed.
