import {test} from "node:test";
import assert from "node:assert/strict";
import {createHash, generateKeyPairSync, randomBytes, sign} from "node:crypto";
import {fileURLToPath} from "node:url";
import {Miniflare} from "miniflare";
import worker, {namedProofMessage, canonicalRoom} from "../src/index.js";

test("uploads default to disabled", async () => {
  const response = await worker.fetch(new Request("https://worker.test/diagnostics", {method: "POST"}), {});
  assert.equal(response.status, 503);
});

test("private KV accepts tokenless uploads within the shared quota", async () => {
  const mf = new Miniflare({
    modules: true, modulesRules: [{type: "ESModule", include: ["**/*.js"]}],
    scriptPath: fileURLToPath(new URL("../src/index.js", import.meta.url)),
    compatibilityDate: "2026-08-01",
    bindings: {DIAGNOSTICS_ENABLED: "true"},
    durableObjects: {DIAGNOSTICS_QUOTA: {className: "DiagnosticsQuota", useSQLite: true}},
    kvNamespaces: ["DIAGNOSTICS"],
  });
  try {
    const report = Uint8Array.of(4, 34, 77, 24, 1);
    const send = body => mf.dispatchFetch("https://worker.test/diagnostics", {method: "POST", headers: {"Content-Length": String(body.length), "X-P2P-Device": "DESKTOP/Test"}, body});
    assert.equal((await send(Uint8Array.of(0, 0, 0, 0))).status, 400);
    assert.equal((await send(new Uint8Array(4194305))).status, 413);
    const accepted = await send(report);
    assert.equal(accepted.status, 201);
    const {id, timestamp} = await accepted.json();
    assert.match(id, /^[a-f0-9]{8}$/);
    const key = timestamp.slice(0, 19).replace("T", "_").replaceAll(":", "-") + "Z_DESKTOP-Test_" + id + ".jsonl.lz4";
    const kv = await mf.getKVNamespace("DIAGNOSTICS");
    assert.deepEqual(new Uint8Array(await kv.get(key, "arrayBuffer")), report);
    const {keys} = await kv.list();
    assert.ok(Math.abs(keys[0].expiration - Date.now() / 1000 - 604800) < 10);
    const statuses = await Promise.all(Array.from({length: 35}, async () => (await send(report)).status));
    assert.equal(statuses.filter(status => status === 201).length, 31);
    assert.equal(statuses.filter(status => status === 429).length, 4);
  } finally {
    await mf.dispose();
  }
});

test("admin diagnostics requests validate auth, upload url, and target only matching room and peers", async () => {
  const unavailable = await worker.fetch(
    new Request("https://worker.test/admin/diagnostics/request", {method: "POST"}),
    {},
  );
  assert.equal(unavailable.status, 503);

  const mf = new Miniflare({
    modules: true,
    modulesRules: [{type: "ESModule", include: ["**/*.js"]}],
    scriptPath: fileURLToPath(new URL("../src/index.js", import.meta.url)),
    compatibilityDate: "2026-08-01",
    bindings: {DIAGNOSTICS_ADMIN_SECRET: "super-secret-passphrase"},
    durableObjects: {
      ROOMS: {className: "Room", useSQLite: true},
      DIAGNOSTICS_QUOTA: {className: "DiagnosticsQuota", useSQLite: true},
    },
  });

  const makeIdentity = () => {
    const {privateKey, publicKey} = generateKeyPairSync("ed25519");
    const id = Buffer.from(publicKey.export({format: "jwk"}).x, "base64url").toString("hex");
    return {privateKey, id};
  };
  const connectNamed = async (roomName, displayName) => {
    const canonical = canonicalRoom(roomName);
    const roomId = createHash("sha256").update(`P2PShare named room v1:${canonical}`).digest("hex");
    const peer = makeIdentity();
    const session = randomBytes(16).toString("base64url");
    const timestamp = String(Math.floor(Date.now() / 1000));
    const headers = {
      Upgrade: "websocket",
      "X-P2P-Room": canonical,
      "X-P2P-Peer": peer.id,
      "X-P2P-Session": session,
      "X-P2P-Timestamp": timestamp,
      "X-P2P-Signature": sign(null, Buffer.from(namedProofMessage(roomId, peer.id, session, timestamp)), peer.privateKey).toString("base64url"),
    };
    const res = await mf.dispatchFetch(`https://worker.test/v3/rooms/${roomId}`, {headers});
    assert.equal(res.status, 101);
    const socket = res.webSocket;
    const events = [];
    socket.addEventListener("message", e => {
      try { events.push(JSON.parse(e.data)); } catch { events.push(e.data); }
    });
    socket.accept();
    const next = async predicate => {
      const deadline = Date.now() + 5000;
      while (Date.now() < deadline) {
        const index = events.findIndex(predicate);
        if (index >= 0) return events.splice(index, 1)[0];
        await new Promise(resolve => setTimeout(resolve, 10));
      }
      throw new Error("Missing WebSocket event");
    };
    await next(m => m.type === "welcome");
    socket.send(JSON.stringify({type: "name", name: displayName}));
    await next(m => m.type === "members" && m.members.some(p => p.id === peer.id && p.name === displayName));
    return {socket, events, next, peer};
  };

  try {
    const alpha1 = await connectNamed("Alpha Room", "Chovy");
    const alpha2 = await connectNamed("Alpha Room", "Friend Two");
    const beta1 = await connectNamed("Beta Room", "Chovy");

    const postAdmin = (body, token = "super-secret-passphrase") =>
      mf.dispatchFetch("https://worker.test/admin/diagnostics/request", {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          ...(token ? {Authorization: `Bearer ${token}`} : {}),
        },
        body: JSON.stringify(body),
      });

    assert.equal((await postAdmin({room: "alpha room", count: 1, upload_url: "https://valid-tunnel.trycloudflare.com/upload", upload_token: "token_0123456789abcdef"}, "")).status, 401);
    assert.equal((await postAdmin({room: "alpha room", count: 1, upload_url: "https://valid-tunnel.trycloudflare.com/upload", upload_token: "token_0123456789abcdef"}, "wrong-secret")).status, 401);

    for (const badUrl of [
      "http://valid-tunnel.trycloudflare.com/upload",
      "https://evil.example.com/upload",
      "https://sub.valid-tunnel.trycloudflare.com/upload",
      "https://user:pass@valid-tunnel.trycloudflare.com/upload",
      "https://valid-tunnel.trycloudflare.com:8443/upload",
      "https://valid-tunnel.trycloudflare.com/upload?x=1",
    ]) {
      assert.equal((await postAdmin({room: "alpha room", count: 2, upload_url: badUrl, upload_token: "token_0123456789abcdef"})).status, 400);
    }
    assert.equal((await postAdmin({room: "alpha room", count: 0, upload_url: "https://valid-tunnel.trycloudflare.com/upload", upload_token: "token_0123456789abcdef"})).status, 400);
    assert.equal((await postAdmin({room: "alpha room", count: 11, upload_url: "https://valid-tunnel.trycloudflare.com/upload", upload_token: "token_0123456789abcdef"})).status, 400);
    assert.equal((await postAdmin({room: "alpha room", count: 2, upload_url: "https://valid-tunnel.trycloudflare.com/upload", upload_token: "short"})).status, 400);

    const res = await postAdmin({
      room: "alpha room",
      count: 3,
      upload_url: "https://cool-tunnel-123.trycloudflare.com/upload",
      upload_token: "token_0123456789abcdef",
      peers: ["chovy"],
    });
    assert.equal(res.status, 200);
    const summary = await res.json();
    assert.equal(summary.ok, true);
    assert.equal(summary.room, "alpha room");
    assert.equal(summary.notified, 1);
    assert.equal(summary.members[0].name, "Chovy");

    const req = await alpha1.next(m => m.type === "request_diagnostics");
    assert.deepEqual(req, {
      type: "request_diagnostics",
      count: 3,
      upload_url: "https://cool-tunnel-123.trycloudflare.com/upload",
      upload_token: "token_0123456789abcdef",
    });

    await new Promise(resolve => setTimeout(resolve, 100));
    assert.equal(alpha2.events.some(m => m.type === "request_diagnostics"), false);
    assert.equal(beta1.events.some(m => m.type === "request_diagnostics"), false);

    alpha1.socket.close(1000);
    alpha2.socket.close(1000);
    beta1.socket.close(1000);
  } finally {
    await mf.dispose();
  }
});
