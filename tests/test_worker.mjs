import test from "node:test";
import assert from "node:assert/strict";
import worker from "../worker/src/index.js";

function makeBucket() {
  const store = new Map();
  return {
    async put(key, body, opts) {
      store.set(key, {
        body: new Uint8Array(body),
        customMetadata: opts?.customMetadata || {},
      });
    },
    async get(key) {
      return store.get(key) || null;
    },
    async head(key) {
      const item = store.get(key);
      return item ? { customMetadata: item.customMetadata } : null;
    },
  };
}

function makeEnv() {
  return {
    KEYBOX_BUCKET: makeBucket(),
    PUSH_TOKEN: "push-secret-token",
    PULL_TOKEN: "pull-secret-token",
  };
}

test("rejects invalid keys and missing auth", async () => {
  const env = makeEnv();
  const badKey = await worker.fetch(new Request("https://example.com/../etc/passwd"), env);
  assert.equal(badKey.status, 400);

  const noAuth = await worker.fetch(new Request("https://example.com/keybox.xml.age"), env);
  assert.equal(noAuth.status, 401);
});

test("enforces push/pull token separation and SHA-256 verification", async () => {
  const env = makeEnv();
  const payload = new TextEncoder().encode("encrypted-keybox-bytes");
  const digestBuf = await crypto.subtle.digest("SHA-256", payload);
  const sha = [...new Uint8Array(digestBuf)].map((b) => b.toString(16).padStart(2, "0")).join("");

  // Pull token cannot PUT
  const forbiddenPut = await worker.fetch(
    new Request("https://example.com/keybox.xml.age", {
      method: "PUT",
      headers: { Authorization: "Bearer pull-secret-token" },
      body: payload,
    }),
    env,
  );
  assert.equal(forbiddenPut.status, 403);

  // Bad SHA-256 rejected
  const badSha = await worker.fetch(
    new Request("https://example.com/keybox.xml.age", {
      method: "PUT",
      headers: {
        Authorization: "Bearer push-secret-token",
        "X-Content-SHA256": "0".repeat(64),
      },
      body: payload,
    }),
    env,
  );
  assert.equal(badSha.status, 400);

  // Valid PUT succeeds
  const putRes = await worker.fetch(
    new Request("https://example.com/keybox.xml.age", {
      method: "PUT",
      headers: {
        Authorization: "Bearer push-secret-token",
        "X-Content-SHA256": sha,
      },
      body: payload,
    }),
    env,
  );
  assert.equal(putRes.status, 200);
  assert.equal(putRes.headers.get("X-Content-SHA256"), sha);

  // Pull token can GET and receives exact SHA-256 header
  const getRes = await worker.fetch(
    new Request("https://example.com/keybox.xml.age", {
      method: "GET",
      headers: { Authorization: "Bearer pull-secret-token" },
    }),
    env,
  );
  assert.equal(getRes.status, 200);
  assert.equal(getRes.headers.get("X-Content-SHA256"), sha);
  const got = new Uint8Array(await getRes.arrayBuffer());
  assert.deepEqual(got, payload);
});

test("returns 404 for missing objects and 405 for unsupported methods", async () => {
  const env = makeEnv();
  const missing = await worker.fetch(
    new Request("https://example.com/missing.age", {
      method: "GET",
      headers: { Authorization: "Bearer pull-secret-token" },
    }),
    env,
  );
  assert.equal(missing.status, 404);

  const del = await worker.fetch(
    new Request("https://example.com/keybox.xml.age", {
      method: "DELETE",
      headers: { Authorization: "Bearer push-secret-token" },
    }),
    env,
  );
  assert.equal(del.status, 405);
});
