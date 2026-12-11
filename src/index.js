import { S3Client, PutObjectCommand, GetObjectCommand } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";

const json = (data, status = 200, headers = {}) => new Response(JSON.stringify(data), {
  status,
  headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store", ...headers },
});
const fail = (message, status) => json({ error: message }, status);

function b2Client(env) {
  const region = env.B2_REGION;
  const endpoint = env.B2_ENDPOINT || (region ? `https://s3.${region}.backblazeb2.com` : "");
  if (!region || !env.B2_BUCKET_NAME || !env.B2_KEY_ID || !env.B2_APPLICATION_KEY || !endpoint) {
    throw new Error("B2_NOT_CONFIGURED");
  }
  return {
    bucket: env.B2_BUCKET_NAME,
    client: new S3Client({
      region,
      endpoint,
      forcePathStyle: true,
      credentials: { accessKeyId: env.B2_KEY_ID, secretAccessKey: env.B2_APPLICATION_KEY },
    }),
  };
}

async function getUser(request, env) {
  const token = (request.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token || !env.SUPABASE_URL || !env.SUPABASE_ANON_KEY) return null;
  const response = await fetch(`${env.SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: env.SUPABASE_ANON_KEY, authorization: `Bearer ${token}` },
  });
  if (!response.ok) return null;
  return { user: await response.json(), token };
}

async function userRows(env, path, token) {
  const url = new URL(path, `${env.SUPABASE_URL}/rest/v1/`);
  const response = await fetch(url, {
    headers: { apikey: env.SUPABASE_ANON_KEY, authorization: `Bearer ${token}` },
  });
  if (!response.ok) return null;
  return response.json();
}

async function uploadUrl(request, env) {
  if (request.method !== "POST") return fail("POST only", 405);
  const auth = await getUser(request, env);
  if (!auth) return fail("Please sign in again.", 401);

  let body;
  try { body = await request.json(); } catch { return fail("Invalid request body.", 400); }
  const { purpose, conversationId, contentType, size } = body || {};
  if (!["image/jpeg", "image/png", "image/webp"].includes(contentType) ||
      !Number.isFinite(Number(size)) || Number(size) <= 0 || Number(size) > 5 * 1024 * 1024) {
    return fail("Upload must be a JPG, PNG or WebP image under 5 MB.", 400);
  }

  let prefix;
  if (purpose === "product" || purpose === "store-profile") {
    const vendors = await userRows(env,
      `vendors?user_id=eq.${encodeURIComponent(auth.user.id)}&status=eq.approved&select=user_id&limit=1`, auth.token);
    if (!Array.isArray(vendors) || vendors.length === 0) {
      return fail("Only approved vendors can upload images.", 403);
    }
    prefix = purpose === "store-profile" ? `store-profiles/${auth.user.id}/` : `products/${auth.user.id}/`;
  } else if (purpose === "chat") {
    if (typeof conversationId !== "string" || !conversationId || conversationId.length > 100) {
      return fail("Invalid conversation.", 400);
    }
    const conversations = await userRows(env,
      `conversations?id=eq.${encodeURIComponent(conversationId)}&select=id&limit=1`, auth.token);
    if (!Array.isArray(conversations) || conversations.length === 0) {
      return fail("You do not have access to this conversation.", 403);
    }
    prefix = `chat-files/${conversationId}/`;
  } else {
    return fail("Unknown upload purpose.", 400);
  }

  const { bucket, client } = b2Client(env);
  const extension = contentType === "image/png" ? "png" : contentType === "image/webp" ? "webp" : "jpg";
  const fileKey = `${prefix}${crypto.randomUUID()}.${extension}`;
  const uploadUrl = await getSignedUrl(client,
    new PutObjectCommand({ Bucket: bucket, Key: fileKey, ContentType: contentType }),
    { expiresIn: 300 });
  return json({ uploadUrl, fileKey });
}

async function downloadUrl(request, env) {
  if (request.method !== "GET") return fail("GET only", 405);
  const auth = await getUser(request, env);
  if (!auth) return fail("Sign in required.", 401);

  const key = new URL(request.url).searchParams.get("key") || "";
  if (!key.startsWith("chat-files/") || key.includes("..") || key.length > 500) {
    return fail("Invalid file key.", 400);
  }
  const visible = await userRows(env,
    `messages?image_path=eq.${encodeURIComponent(key)}&select=id&limit=1`, auth.token);
  if (!Array.isArray(visible) || visible.length === 0) {
    return fail("You cannot access this attachment.", 403);
  }

  const { bucket, client } = b2Client(env);
  const url = await getSignedUrl(client,
    new GetObjectCommand({ Bucket: bucket, Key: key }), { expiresIn: 900 });
  return json({ url });
}

async function publicProductImage(request, env) {
  if (request.method !== "GET") return fail("GET only", 405);
  const key = new URL(request.url).searchParams.get("key") || "";
  if ((!key.startsWith("products/") && !key.startsWith("store-profiles/")) || key.includes("..") || key.length > 500) {
    return fail("Not found.", 404);
  }
  const { bucket, client } = b2Client(env);
  const url = await getSignedUrl(client,
    new GetObjectCommand({ Bucket: bucket, Key: key }), { expiresIn: 3600 });
  return Response.redirect(url, 302);
}


const ADMIN_TABLES = new Set(["orders","order_items","products","vendors","wallets","wallet_tx","payouts","quotes","reviews","product_ratings","addresses","conversations","messages","promotions","settings","order_events","admin_audit_log","push_subscriptions","delivery_partners","delivery_requests","delivery_assignments","delivery_locations","delivery_events","delivery_ratings","delivery_incidents","delivery_support_tickets","delivery_rewards","delivery_referrals","service_requests","advertising_campaigns","advertising_events","paystack_payments"]);
const ADMIN_RPCS = new Set(["admin_worker_users","admin_worker_vendor_directory","admin_worker_list_staff","admin_worker_set_role","admin_worker_adjust_wallet","admin_worker_mark_payout_paid","admin_worker_approve_vendor","admin_worker_overview","admin_worker_deletion_requests","admin_worker_set_deletion_status","admin_clear_orders","admin_set_deletion_request_status","log_admin"]);
const enc = value => new TextEncoder().encode(value);
const b64 = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/=/g,"").replace(/\+/g,"-").replace(/\//g,"_");
async function hmac(secret, value) {
  const key = await crypto.subtle.importKey("raw", enc(secret), {name:"HMAC",hash:"SHA-256"}, false, ["sign"]);
  return b64(await crypto.subtle.sign("HMAC", key, enc(value)));
}
async function adminToken(env) {
  const token = (await crypto.subtle.digest("SHA-256", enc((new URLSearchParams()).toString()+crypto.randomUUID()))).slice(0,8);
  return token;
}
async function validAdmin(request, env) {
  const token = request.headers.get("authorization")?.replace(/^Bearer\s+/i,"") || request.headers.get("cookie")?.split(";").map(x=>x.trim()).find(x=>x.startsWith("kampza_admin="))?.slice(13);
  if (!token || !env.KAMPZA_ADMIN_SESSION_SECRET) return false;
  const parts=token.split(".");
  if(parts.length!==2)return false;
  const [payload,sig]=parts;
  let raw; try{raw=atob(payload.replace(/-/g,"+").replace(/_/g,"/")+"=".repeat((4-payload.length%4)%4));}catch{return false}
  let data;try{data=JSON.parse(raw)}catch{return false}
  if(!data.exp || data.exp<Date.now() || data.role!=="owner")return false;
  const expected=await hmac(env.KAMPZA_ADMIN_SESSION_SECRET,payload);
  return expected===sig;
}
async function adminLogin(request,env){
  if(request.method!=="POST")return fail("POST only",405);
  if(!env.KAMPZA_ADMIN_PIN || !env.KAMPZA_ADMIN_SESSION_SECRET)return fail("Admin access is not configured on this Worker.",503);
  let body;try{body=await request.json()}catch{return fail("Invalid request.",400)}
  const pin=String(body?.pin||"");
  if(pin.length!==4 || pin!==env.KAMPZA_ADMIN_PIN)return fail("Incorrect PIN.",401);
  const payload=b64(enc(JSON.stringify({role:"owner",exp:Date.now()+8*60*60*1000,nonce:crypto.randomUUID()})));
  const token=payload+"."+await hmac(env.KAMPZA_ADMIN_SESSION_SECRET,payload);
  return json({ok:true,expiresIn:28800},200,{"set-cookie":`kampza_admin=${token}; HttpOnly; Secure; SameSite=Strict; Path=/api/admin; Max-Age=28800`});
}
async function adminLogout(request){
  return json({ok:true},200,{"set-cookie":"kampza_admin=; HttpOnly; Secure; SameSite=Strict; Path=/api/admin; Max-Age=0"});
}
async function adminApi(request,env){
  const requestPath=new URL(request.url).pathname;
  if(request.method==="POST" && requestPath==="/api/admin/logout")return adminLogout(request);
  if(request.method==="GET" && requestPath==="/api/admin/session")return await validAdmin(request,env)?json({ok:true,authenticated:true}):fail("Admin session expired. Sign in again.",401);
  if(!await validAdmin(request,env))return fail("Admin session expired. Sign in again.",401);
  const missing=[];if(!env.SUPABASE_URL)missing.push("SUPABASE_URL");if(!env.SUPABASE_SERVICE_ROLE_KEY)missing.push("SUPABASE_SERVICE_ROLE_KEY");if(missing.length)return fail("Admin database connection is not configured. Missing Cloudflare Worker setting(s): "+missing.join(", ")+". Add them under Workers & Pages → kampza-store → Settings → Variables and Secrets, then redeploy.",503);
  const url=new URL(request.url),path=url.pathname.replace("/api/admin/","");
  const headers={apikey:env.SUPABASE_SERVICE_ROLE_KEY,authorization:"Bearer "+env.SUPABASE_SERVICE_ROLE_KEY,"content-type":"application/json"};
  if(path==="rpc"){
    if(request.method!=="POST")return fail("POST only",405);
    let body;try{body=await request.json()}catch{return fail("Invalid request.",400)}
    const name=String(body?.name||"");if(!ADMIN_RPCS.has(name))return fail("This admin operation is not enabled.",403);
    const response=await fetch(env.SUPABASE_URL+"/rest/v1/rpc/"+name,{method:"POST",headers,body:JSON.stringify(body.args||{})});
    return new Response(await response.text(),{status:response.status,headers:{"content-type":"application/json","cache-control":"no-store"}});
  }
  const table=path.split("/")[0];if(!ADMIN_TABLES.has(table))return fail("Table access is not enabled.",403);
  const rest=new URL(env.SUPABASE_URL+"/rest/v1/"+table);
  for(const [k,v] of url.searchParams)rest.searchParams.set(k,v);
  const method=request.method;if(!["GET","POST","PATCH","DELETE"].includes(method))return fail("Method not allowed.",405);
  const body=method==="GET"?undefined:await request.text();
  const response=await fetch(rest,{method,headers:{...headers,prefer:method==="GET"?"count=exact": "return=representation"},body});
  return new Response(await response.text(),{status:response.status,headers:{"content-type":"application/json","cache-control":"no-store","content-range":response.headers.get("content-range")||""}});
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/api/health") {
      return json({ ok: true, service: "kampza-store", runtime: "cloudflare-workers" });
    }
    try {
      if (url.pathname === "/api/b2-upload") return await uploadUrl(request, env);
      if (url.pathname === "/api/b2-download") return await downloadUrl(request, env);
      if (url.pathname === "/api/b2-public") return await publicProductImage(request, env);
      if (url.pathname === "/api/admin/login") return await adminLogin(request, env);
      if (url.pathname.startsWith("/api/admin/")) return await adminApi(request, env);

      // Legacy PHP source/config files must never be served as static assets.
      if (/\.php$/i.test(url.pathname) || ["/config.php", "/lib.php"].includes(url.pathname)) {
        return new Response("Not found", { status: 404 });
      }
      if (url.pathname.startsWith("/api/")) return fail("API route not found.", 404);
      return env.ASSETS.fetch(request);
    } catch (error) {
      if (error?.message === "B2_NOT_CONFIGURED") return fail("Backblaze B2 is not configured on this Worker yet.", 503);
      console.error("KAMPZA Worker request failed:", error);
      return fail("The request could not be completed. Please try again.", 500);
    }
  },
};
