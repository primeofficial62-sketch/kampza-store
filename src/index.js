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
  if (purpose === "product") {
    const vendors = await userRows(env,
      `vendors?user_id=eq.${encodeURIComponent(auth.user.id)}&status=eq.approved&select=user_id&limit=1`, auth.token);
    if (!Array.isArray(vendors) || vendors.length === 0) {
      return fail("Only approved vendors can upload product images.", 403);
    }
    prefix = `products/${auth.user.id}/`;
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
  if (!key.startsWith("products/") || key.includes("..") || key.length > 500) {
    return fail("Not found.", 404);
  }
  const { bucket, client } = b2Client(env);
  const url = await getSignedUrl(client,
    new GetObjectCommand({ Bucket: bucket, Key: key }), { expiresIn: 3600 });
  return Response.redirect(url, 302);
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
