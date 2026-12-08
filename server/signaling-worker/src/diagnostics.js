const LIMIT = 4 * 1024 * 1024;
const DAILY_BYTES = 64 * 1024 * 1024;
const DAILY_REPORTS = 32;
const ADMIN_BODY_LIMIT = 8192;
const textEncoder = new TextEncoder();

export async function constantTimeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string") return false;
  const [da, db] = await Promise.all([
    crypto.subtle.digest("SHA-256", textEncoder.encode(a)),
    crypto.subtle.digest("SHA-256", textEncoder.encode(b)),
  ]);
  const va = new Uint8Array(da);
  const vb = new Uint8Array(db);
  let diff = 0;
  for (let i = 0; i < va.length; i++) diff |= va[i] ^ vb[i];
  return diff === 0;
}

export function validateRemoteUploadUrl(raw) {
  if (typeof raw !== "string" || !raw || raw.length > 256) {
    throw new Error("invalid_upload_url");
  }
  const url = new URL(raw);
  if (
    url.protocol !== "https:" ||
    url.username ||
    url.password ||
    url.port ||
    url.search ||
    url.hash ||
    url.pathname.length > 128
  ) {
    throw new Error("invalid_upload_url");
  }
  if (!/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com$/i.test(url.hostname)) {
    throw new Error("invalid_upload_url");
  }
  return url.toString();
}

export async function handleAdminDiagnosticsRequest(request, env, canonicalRoomFn) {
  if (typeof env.DIAGNOSTICS_ADMIN_SECRET !== "string" || !env.DIAGNOSTICS_ADMIN_SECRET) {
    return Response.json({error: "admin_diagnostics_unavailable"}, {status: 503, headers: {"Cache-Control": "no-store"}});
  }
  if (request.method !== "POST") {
    return Response.json({error: "method_not_allowed"}, {status: 405, headers: {"Cache-Control": "no-store"}});
  }
  const auth = request.headers.get("Authorization") ?? "";
  const match = /^Bearer (.+)$/.exec(auth);
  if (!match || !await constantTimeEqual(match[1], env.DIAGNOSTICS_ADMIN_SECRET)) {
    return Response.json({error: "unauthorized"}, {status: 401, headers: {"Cache-Control": "no-store"}});
  }
  const contentLength = Number(request.headers.get("Content-Length") ?? "0");
  if (Number.isFinite(contentLength) && contentLength > ADMIN_BODY_LIMIT) {
    return Response.json({error: "payload_too_large"}, {status: 413, headers: {"Cache-Control": "no-store"}});
  }
  let body;
  try {
    const rawText = await request.text();
    if (textEncoder.encode(rawText).length > ADMIN_BODY_LIMIT) {
      return Response.json({error: "payload_too_large"}, {status: 413, headers: {"Cache-Control": "no-store"}});
    }
    body = JSON.parse(rawText);
  } catch {
    return Response.json({error: "invalid_json"}, {status: 400, headers: {"Cache-Control": "no-store"}});
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return Response.json({error: "invalid_request"}, {status: 400, headers: {"Cache-Control": "no-store"}});
  }
  let room;
  let uploadUrl;
  try {
    room = canonicalRoomFn(body.room);
    uploadUrl = validateRemoteUploadUrl(body.upload_url);
  } catch {
    return Response.json({error: "invalid_request"}, {status: 400, headers: {"Cache-Control": "no-store"}});
  }
  const count = body.count === undefined ? 1 : body.count;
  if (!Number.isInteger(count) || count < 1 || count > 10) {
    return Response.json({error: "invalid_count"}, {status: 400, headers: {"Cache-Control": "no-store"}});
  }
  if (typeof body.upload_token !== "string" || !/^[A-Za-z0-9_-]{16,128}$/.test(body.upload_token)) {
    return Response.json({error: "invalid_upload_token"}, {status: 400, headers: {"Cache-Control": "no-store"}});
  }
  let peers = null;
  if (body.peers !== undefined && body.peers !== null) {
    if (!Array.isArray(body.peers) || body.peers.length > 32) {
      return Response.json({error: "invalid_peers"}, {status: 400, headers: {"Cache-Control": "no-store"}});
    }
    peers = [];
    for (const p of body.peers) {
      if (typeof p !== "string") {
        return Response.json({error: "invalid_peers"}, {status: 400, headers: {"Cache-Control": "no-store"}});
      }
      const trimmed = p.trim();
      if (!trimmed || trimmed.length > 64) {
        return Response.json({error: "invalid_peers"}, {status: 400, headers: {"Cache-Control": "no-store"}});
      }
      peers.push(trimmed);
    }
  }
  if (!env.ROOMS) {
    return Response.json({error: "rooms_unavailable"}, {status: 503, headers: {"Cache-Control": "no-store"}});
  }
  const digest = await crypto.subtle.digest("SHA-256", textEncoder.encode(`P2PShare named room v1:${room}`));
  const hash = Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("");
  const roomObj = env.ROOMS.get(env.ROOMS.idFromName(`public:${hash}`));
  return roomObj.fetch("https://room.internal/admin/diagnostics/request", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-P2P-Internal-Admin": "1",
    },
    body: JSON.stringify({
      room,
      count,
      upload_url: uploadUrl,
      upload_token: body.upload_token,
      peers,
    }),
  });
}

export class DiagnosticsQuota {
  constructor(ctx) {
    this.sql = ctx.storage.sql;
    this.sql.exec("CREATE TABLE IF NOT EXISTS quota (id INTEGER PRIMARY KEY, day INTEGER NOT NULL, reports INTEGER NOT NULL, bytes INTEGER NOT NULL)");
  }

  async fetch(request) {
    const length = Number(request.headers.get("X-Report-Length"));
    if (!Number.isInteger(length) || length < 4 || length > LIMIT) {
      return new Response(null, {status: 400});
    }
    const day = Math.floor(Date.now() / 86400000);
    // A single SQLite statement atomically reserves space across all Worker instances.
    const admitted = this.sql.exec(
      "INSERT INTO quota VALUES (1, ?, 1, ?) ON CONFLICT(id) DO UPDATE SET " +
      "day=excluded.day, reports=CASE WHEN quota.day=excluded.day THEN reports+1 ELSE 1 END, " +
      "bytes=CASE WHEN quota.day=excluded.day THEN bytes+excluded.bytes ELSE excluded.bytes END " +
      "WHERE quota.day<excluded.day OR (quota.day=excluded.day AND reports<? AND bytes+excluded.bytes<=?) RETURNING id",
      day, length, DAILY_REPORTS, DAILY_BYTES,
    ).toArray().length;
    return new Response(null, {status: admitted ? 204 : 429});
  }
}

export async function uploadDiagnostics(request, env) {
  if (env.DIAGNOSTICS_ENABLED !== "true" || !env.DIAGNOSTICS || !env.DIAGNOSTICS_QUOTA) {
    return Response.json({error: "diagnostics_unavailable"}, {status: 503});
  }
  if (request.method !== "POST") {
    return Response.json({error: "method_not_allowed"}, {status: 405});
  }

  const length = Number(request.headers.get("Content-Length"));
  if (!Number.isInteger(length) || length < 4 || length > LIMIT || !request.body) {
    return Response.json({error: "invalid_length"}, {status: 413});
  }
  const report = new Uint8Array(length);
  const reader = request.body.getReader();
  let offset = 0;
  for (;;) {
    const {done, value} = await reader.read();
    if (done) break;
    if (offset + value.length > length) {
      await reader.cancel();
      return Response.json({error: "invalid_length"}, {status: 413});
    }
    report.set(value, offset);
    offset += value.length;
  }
  if (offset !== length || new DataView(report.buffer).getUint32(0, true) !== 0x184d2204) {
    return Response.json({error: "invalid_report"}, {status: 400});
  }
  const quota = env.DIAGNOSTICS_QUOTA.get(env.DIAGNOSTICS_QUOTA.idFromName("global"));
  const reservation = await quota.fetch("https://quota.internal/reserve", {
    method: "POST", headers: {"X-Report-Length": String(length)},
  });
  if (reservation.status === 429) {
    return Response.json({error: "daily_limit"}, {status: 429});
  }
  if (reservation.status !== 204) {
    return Response.json({error: "diagnostics_unavailable"}, {status: 503});
  }
  const id = crypto.randomUUID().slice(0, 8);
  const timestamp = new Date().toISOString();
  const device = (request.headers.get("X-P2P-Device") ?? "")
    .replace(/[^A-Za-z0-9-]/g, "-").slice(0, 63).replace(/^-+|-+$/g, "") || "unknown-device";
  const keyTime = timestamp.slice(0, 19).replace("T", "_").replaceAll(":", "-") + "Z";
  const key = keyTime + "_" + device + "_" + id + ".jsonl.lz4";
  await env.DIAGNOSTICS.put(key, report, {
    expirationTtl: 7 * 24 * 60 * 60,
  });
  return Response.json({id, timestamp}, {status: 201, headers: {"Cache-Control": "no-store"}});
}
