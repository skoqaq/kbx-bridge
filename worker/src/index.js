/**
 * Minimal Cloudflare Worker + R2 gateway for sync-keybox.
 * Secrets:
 *   PUSH_TOKEN - write-only Bearer token for PUT /<key>
 *   PULL_TOKEN - read-only Bearer token for GET / HEAD /<key>
 */

const ALLOWED_KEY = /^[A-Za-z0-9._-]{1,64}$/;
const SHA256_RE = /^[a-f0-9]{64}$/;
const MAX_BYTES = 1024 * 1024; // 1 MiB safety cap

function timingSafeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string") return false;
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.length !== bb.length) return false;
  let diff = 0;
  for (let i = 0; i < ab.length; i += 1) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

function extractBearer(request) {
  const header = request.headers.get("Authorization") || "";
  if (!header.startsWith("Bearer ")) return null;
  return header.slice(7).trim();
}

async function sha256Hex(buffer) {
  const digest = await crypto.subtle.digest("SHA-256", buffer);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const key = url.pathname.replace(/^\/+/, "");
    if (!ALLOWED_KEY.test(key)) {
      return new Response("Invalid key\n", { status: 400 });
    }

    const token = extractBearer(request);
    if (!token) {
      return new Response("Unauthorized\n", { status: 401 });
    }

    if (request.method === "PUT") {
      if (!env.PUSH_TOKEN || !timingSafeEqual(token, env.PUSH_TOKEN)) {
        return new Response("Forbidden\n", { status: 403 });
      }
      const body = await request.arrayBuffer();
      if (body.byteLength === 0 || body.byteLength > MAX_BYTES) {
        return new Response("Invalid payload size\n", { status: 413 });
      }
      const actualSha = await sha256Hex(body);
      const declaredSha = (request.headers.get("X-Content-SHA256") || "").trim().toLowerCase();
      if (declaredSha && (!SHA256_RE.test(declaredSha) || declaredSha !== actualSha)) {
        return new Response("SHA-256 mismatch\n", { status: 400 });
      }
      await env.KEYBOX_BUCKET.put(key, body, {
        httpMetadata: { contentType: "application/octet-stream" },
        customMetadata: { sha256: actualSha, updatedAt: new Date().toISOString() },
      });
      return new Response(JSON.stringify({ ok: true, key, sha256: actualSha, size: body.byteLength }), {
        status: 200,
        headers: { "Content-Type": "application/json", "X-Content-SHA256": actualSha },
      });
    }

    if (request.method === "GET" || request.method === "HEAD") {
      const canPull = env.PULL_TOKEN && timingSafeEqual(token, env.PULL_TOKEN);
      const canPush = env.PUSH_TOKEN && timingSafeEqual(token, env.PUSH_TOKEN);
      if (!canPull && !canPush) {
        return new Response("Forbidden\n", { status: 403 });
      }
      const obj = request.method === "HEAD"
        ? await env.KEYBOX_BUCKET.head(key)
        : await env.KEYBOX_BUCKET.get(key);
      if (!obj) {
        return new Response("Not found\n", { status: 404 });
      }
      const sha = (obj.customMetadata && obj.customMetadata.sha256) || "";
      const headers = {
        "Content-Type": "application/octet-stream",
        "Cache-Control": "no-store",
        "X-Content-SHA256": sha,
      };
      if (request.method === "HEAD") {
        return new Response(null, { status: 200, headers });
      }
      return new Response(obj.body, { status: 200, headers });
    }

    return new Response("Method not allowed\n", { status: 405 });
  },
};
