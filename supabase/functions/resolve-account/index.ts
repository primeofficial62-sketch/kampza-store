import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
const secret = () => Deno.env.get("PAYSTACK_SECRET_KEY") || "";
const paystack = (path: string) =>
  fetch("https://api.paystack.co" + path, {
    headers: { Authorization: "Bearer " + secret(), "Content-Type": "application/json" },
  });

async function bankList() {
  const response = await paystack("/bank?country=nigeria&perPage=200");
  const data = await response.json().catch(() => ({}));
  if (!response.ok || !data.status || !Array.isArray(data.data)) throw new Error("bank_provider_unavailable");
  return data.data as Array<{ name: string; code: string }>;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "method_not_allowed" }, 405);
  if (!secret()) return reply({ error: "paystack_secret_not_configured" }, 503);

  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) return reply({ error: "unauthorized" }, 401);
  const base = Deno.env.get("SUPABASE_URL") || "";
  const anon = Deno.env.get("SUPABASE_ANON_KEY") || "";
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!base || !anon || !service) return reply({ error: "supabase_function_secrets_missing" }, 503);

  const auth = await fetch(base + "/auth/v1/user", {
    headers: { apikey: anon, Authorization: "Bearer " + token },
  });
  if (!auth.ok) return reply({ error: "unauthorized" }, 401);
  const user = await auth.json();
  let body: any;
  try { body = await req.json(); } catch { return reply({ error: "bad_request" }, 400); }

  try {
    if (body?.banks === true) {
      const banks = await bankList();
      return reply({ banks: banks.map((b) => b.name).filter(Boolean) });
    }

    if (body?.save === true) {
      const lookup = await fetch(
        base + "/rest/v1/vendors?user_id=eq." + encodeURIComponent(user.id) + "&select=id,bank_name,account_number,business_name,account_name,phone,bank_code,paystack_subaccount_code,paystack_subaccount_id",
        { headers: { apikey: service, Authorization: "Bearer " + service } },
      );
      if (!lookup.ok) return reply({ error: "vendor_lookup_failed" }, 500);
      const rows = await lookup.json();
      if (!Array.isArray(rows) || !rows.length) return reply({ error: "vendor_not_found" }, 404);
      const vendor = rows[0];
      const account = String(vendor.account_number || "");
      if (!/^\d{10}$/.test(account) || !vendor.bank_name) return reply({ error: "bad_request" }, 400);
      const banks = await bankList();
      const bank = banks.find((b) =>
        b.name.toLowerCase() === String(vendor.bank_name).toLowerCase() || b.code === String(vendor.bank_name)
      );
      if (!bank) return reply({ error: "bank_unsupported" }, 400);
      const check = await paystack(
        "/bank/resolve?account_number=" + encodeURIComponent(account) + "&bank_code=" + encodeURIComponent(bank.code),
      );
      const result = await check.json().catch(() => ({}));
      if (!check.ok || !result.status || !result.data?.account_name) return reply({ error: "not_found" }, 422);
      let subaccountCode = vendor.paystack_subaccount_code || null;
      let subaccountId: number | null = Number(vendor.paystack_subaccount_id) || null;
      if (!subaccountCode || vendor.bank_code !== bank.code || String(vendor.account_number || '') !== account) {
        const created = await fetch("https://api.paystack.co/subaccount", {
          method: "POST",
          headers: { Authorization: "Bearer " + secret(), "Content-Type": "application/json" },
          body: JSON.stringify({
            business_name: String(vendor.business_name || "KAMPZA Vendor").slice(0, 100),
            settlement_bank: bank.code, account_number: account, percentage_charge: 0,
            primary_contact_email: String(user.email || ""),
            primary_contact_name: String(result.data.account_name || vendor.business_name || "Vendor").slice(0, 100),
            primary_contact_phone: String(vendor.phone || "").slice(0, 30),
            metadata: JSON.stringify({ kampza_vendor_user_id: user.id }),
          }),
        });
        const createdData = await created.json().catch(() => ({}));
        if (!created.ok || !createdData.status || !createdData.data?.subaccount_code) {
          console.error("Paystack subaccount creation failed", createdData);
          return reply({ error: createdData.message || "subaccount_creation_failed" }, 502);
        }
        subaccountCode = createdData.data.subaccount_code;
        subaccountId = Number(createdData.data.id) || null;
      }
      const update = await fetch(base + "/rest/v1/vendors?user_id=eq." + encodeURIComponent(user.id), {
        method: "PATCH",
        headers: { apikey: service, Authorization: "Bearer " + service, "Content-Type": "application/json", Prefer: "return=minimal" },
        body: JSON.stringify({
          bank_name: bank.name, bank_code: bank.code, account_name: result.data.account_name,
          payout_verified: true, payout_verified_at: new Date().toISOString(),
          paystack_subaccount_code: subaccountCode, paystack_subaccount_id: subaccountId,
          paystack_subaccount_created_at: new Date().toISOString(), paystack_subaccount_status: "active",
        }),
      });
      if (!update.ok) return reply({ error: "vendor_update_failed" }, 500);
      return reply({ ok: true, account_name: result.data.account_name, subaccount_created: true });
    }

    const bankName = String(body?.bank || "").trim();
    const account = String(body?.account || "").trim();
    if (!bankName || !/^\d{10}$/.test(account)) return reply({ error: "bad_request" }, 400);
    const banks = await bankList();
    const bank = banks.find((b) =>
      b.name.toLowerCase() === bankName.toLowerCase() || b.code === bankName
    );
    if (!bank) return reply({ error: "bank_unsupported" }, 422);
    const check = await paystack(
      "/bank/resolve?account_number=" + encodeURIComponent(account) + "&bank_code=" + encodeURIComponent(bank.code),
    );
    const result = await check.json().catch(() => ({}));
    if (!check.ok || !result.status || !result.data?.account_name) return reply({ error: "not_found" }, 422);
    return reply({ account_name: result.data.account_name, bank_name: bank.name, bank_code: bank.code });
  } catch (error) {
    console.error("resolve-account failed", error);
    return reply({ error: "provider_unavailable" }, 503);
  }
});