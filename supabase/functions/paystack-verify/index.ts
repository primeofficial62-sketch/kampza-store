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

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ ok: false, error: "POST only" }, 405);

  const base = Deno.env.get("SUPABASE_URL") || "";
  const anon = Deno.env.get("SUPABASE_ANON_KEY") || "";
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  const paystackSecret = Deno.env.get("PAYSTACK_SECRET_KEY") || "";
  if (!base || !anon || !service || !paystackSecret) {
    return reply({ ok: false, error: "payment_verification_not_configured" }, 503);
  }

  let body: any;
  try { body = await req.json(); } catch { return reply({ ok: false, error: "bad_request" }, 400); }
  const token = String(body?.token || "").trim();
  const reference = String(body?.reference || "").trim();
  if (!token || reference.length < 6 || reference.length > 120) {
    return reply({ ok: false, error: "bad_request" }, 400);
  }

  const auth = await fetch(base + "/auth/v1/user", {
    headers: { apikey: anon, Authorization: "Bearer " + token },
  });
  if (!auth.ok) return reply({ ok: false, error: "AUTH" }, 401);
  const user = await auth.json();

  const verification = await fetch(
    "https://api.paystack.co/transaction/verify/" + encodeURIComponent(reference),
    { headers: { Authorization: "Bearer " + paystackSecret } },
  );
  const verified = await verification.json().catch(() => ({}));
  if (!verification.ok || !verified.status || !verified.data) {
    return reply({ ok: false, error: "verification_unavailable" }, 502);
  }

  const tx = verified.data;
  if (tx.status !== "success" || tx.currency !== "NGN" || String(tx.metadata?.user_id || "") !== user.id) {
    return reply({ ok: false, error: "not_successful" }, 400);
  }
  if (tx.customer?.email && user.email &&
      String(tx.customer.email).toLowerCase() !== String(user.email).toLowerCase()) {
    return reply({ ok: false, error: "customer_mismatch" }, 403);
  }

  const amount = Number((Number(tx.amount) / 100).toFixed(2));
  if (!(amount > 0)) return reply({ ok: false, error: "invalid_amount" }, 400);

  const credit = await fetch(base + "/rest/v1/rpc/wallet_credit_paystack", {
    method: "POST",
    headers: {
      apikey: service, Authorization: "Bearer " + service, "Content-Type": "application/json",
    },
    body: JSON.stringify({ p_user: user.id, p_amount: amount, p_reference: reference }),
  });
  const balance = await credit.json().catch(() => null);
  if (!credit.ok) {
    console.error("wallet credit RPC failed", balance);
    return reply({ ok: false, error: "wallet_credit_failed" }, 500);
  }
  return reply({ ok: true, amount, reference, balance });
});