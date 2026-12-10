import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import webpush from "npm:web-push@3.6.7";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8",
};
const reply = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: cors });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "POST only" }, 405);
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) return reply({ error: "Sign in required." }, 401);

  const url = Deno.env.get("SUPABASE_URL")!;
  const publishables = JSON.parse(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS") || "{}");
  const secrets = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}");
  const anon = publishables.default || Deno.env.get("SUPABASE_ANON_KEY") || "";
  const service = secrets.default || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  const privateKey = Deno.env.get("KAMPZA_VAPID_PRIVATE_KEY") || "";
  if (!url || !anon || !service) return reply({ error: "Push service is not configured." }, 503);
  if (!privateKey) return reply({ error: "VAPID private key is not configured yet." }, 503);

  const userResponse = await fetch(url + "/auth/v1/user", {
    headers: { apikey: anon, Authorization: "Bearer " + token },
  });
  if (!userResponse.ok) return reply({ error: "Your session is invalid. Sign in again." }, 401);
  const user = await userResponse.json();
  let body: { orderCode?: string; event?: string; message?: string };
  try { body = await req.json(); } catch { return reply({ error: "Invalid request." }, 400); }
  const orderCode = String(body.orderCode || "").slice(0, 64);
  if (!orderCode) return reply({ error: "Order code is required." }, 400);

  const headers = { apikey: service, Authorization: "Bearer " + service };
  const orderUrl = new URL(url + "/rest/v1/orders");
  orderUrl.searchParams.set("code", "eq." + orderCode);
  orderUrl.searchParams.set("select", "id,buyer_id");
  orderUrl.searchParams.set("limit", "1");
  const orderResponse = await fetch(orderUrl, { headers });
  if (!orderResponse.ok) return reply({ error: "Could not verify the order." }, 502);
  const order = (await orderResponse.json())?.[0];
  if (!order) return reply({ error: "Order not found." }, 404);

  const targetUser = order.buyer_id;
  if (user.id !== targetUser) {
    const itemUrl = new URL(url + "/rest/v1/order_items");
    itemUrl.searchParams.set("order_id", "eq." + order.id);
    itemUrl.searchParams.set("vendor_id", "eq." + user.id);
    itemUrl.searchParams.set("select", "id");
    itemUrl.searchParams.set("limit", "1");
    const itemResponse = await fetch(itemUrl, { headers });
    const items = itemResponse.ok ? await itemResponse.json() : [];
    if (!items.length) return reply({ error: "You cannot send an update for this order." }, 403);
  }

  const subsUrl = new URL(url + "/rest/v1/push_subscriptions");
  subsUrl.searchParams.set("user_id", "eq." + targetUser);
  subsUrl.searchParams.set("select", "endpoint,subscription");
  const subsResponse = await fetch(subsUrl, { headers });
  if (!subsResponse.ok) return reply({ error: "Could not load notification devices." }, 502);
  const subscriptions = await subsResponse.json();
  if (!subscriptions.length) return reply({ ok: true, sent: 0, message: "No push-enabled devices for this customer yet." });

  webpush.setVapidDetails(
    "mailto:kampzastore@gmail.com",
    "BL59pah3AeVmthiDv0GfJMKcVLIurRdj6iUCF5mqTBpmUmOo4veHuyd6NpuaoBVZtT_f0nxerSqLhvPdrGNoeRc",
    privateKey
  );
  const payload = JSON.stringify({
    title: String(body.event || "KAMPZA order update").slice(0, 80),
    body: String(body.message || ("There is an update to order " + orderCode + ".")).slice(0, 180),
    url: "/store.html?order=" + encodeURIComponent(orderCode),
    tag: "kampza-" + orderCode,
  });
  let sent = 0, removed = 0;
  for (const row of subscriptions) {
    try {
      await webpush.sendNotification(row.subscription, payload, { TTL: 3600 });
      sent++;
    } catch (error) {
      const status = Number(error?.statusCode || error?.status || 0);
      if (status === 404 || status === 410) {
        const del = new URL(url + "/rest/v1/push_subscriptions");
        del.searchParams.set("user_id", "eq." + targetUser);
        del.searchParams.set("endpoint", "eq." + row.endpoint);
        await fetch(del, { method: "DELETE", headers });
        removed++;
      }
    }
  }
  return reply({ ok: true, sent, removed });
});
