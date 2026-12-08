#!/usr/bin/env python3
"""Trigger room peers via the P2PShare signaling Worker and receive LZ4 logs over a cloudflared tunnel."""

from __future__ import annotations

import argparse
import datetime as dt
import getpass
import hmac
import http.server
import json
import os
import pathlib
import re
import secrets
import shutil
import socketserver
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

LZ4_FRAME_MAGIC = 0x184D2204
MAX_REPORT_BYTES = 4 * 1024 * 1024
TUNNEL_URL_RE = re.compile(r"https://[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com", re.IGNORECASE)


def decompress_lz4_frame(data: bytes) -> bytes:
    """Decompress one or more concatenated LZ4 frames (standard magic 0x184D2204)."""
    pos = 0
    n = len(data)
    out = bytearray()
    while pos < n:
        if pos + 4 > n:
            raise ValueError("Truncated LZ4 frame header")
        magic = struct.unpack_from("<I", data, pos)[0]
        pos += 4
        if magic != LZ4_FRAME_MAGIC:
            raise ValueError(f"Invalid LZ4 frame magic: 0x{magic:08x}")
        if pos + 2 > n:
            raise ValueError("Truncated LZ4 frame descriptor")
        flg = data[pos]
        pos += 2  # skip FLG and BD
        if (flg >> 6) != 0b01:
            raise ValueError(f"Unsupported LZ4 frame version: {flg >> 6}")
        b_checksum = bool(flg & 0x10)
        c_size = bool(flg & 0x08)
        c_checksum = bool(flg & 0x04)
        dict_id = bool(flg & 0x01)
        if c_size:
            pos += 8
        if dict_id:
            pos += 4
        pos += 1  # HC byte
        if pos > n:
            raise ValueError("Truncated LZ4 frame header fields")

        while True:
            if pos + 4 > n:
                raise ValueError("Truncated LZ4 block size")
            block_header = struct.unpack_from("<I", data, pos)[0]
            pos += 4
            if block_header == 0:
                if c_checksum:
                    pos += 4
                break
            uncompressed = bool(block_header & 0x80000000)
            block_size = block_header & 0x7FFFFFFF
            if pos + block_size > n:
                raise ValueError("Truncated LZ4 block payload")
            block = data[pos : pos + block_size]
            pos += block_size
            if b_checksum:
                pos += 4
            if pos > n:
                raise ValueError("Truncated LZ4 block checksum")
            if uncompressed:
                out.extend(block)
            else:
                _decompress_lz4_block(block, out)
    return bytes(out)


def _decompress_lz4_block(block: bytes, out: bytearray) -> None:
    bpos = 0
    blen = len(block)
    while bpos < blen:
        token = block[bpos]
        bpos += 1
        lit_len = token >> 4
        if lit_len == 15:
            while True:
                if bpos >= blen:
                    raise ValueError("Truncated LZ4 literal length")
                extra = block[bpos]
                bpos += 1
                lit_len += extra
                if extra != 255:
                    break
        if bpos + lit_len > blen:
            raise ValueError("Truncated LZ4 literals")
        if lit_len:
            out.extend(block[bpos : bpos + lit_len])
            bpos += lit_len
        if bpos >= blen:
            break
        if bpos + 2 > blen:
            raise ValueError("Truncated LZ4 match offset")
        offset = block[bpos] | (block[bpos + 1] << 8)
        bpos += 2
        if offset == 0 or offset > len(out):
            raise ValueError(f"Invalid LZ4 match offset: {offset}")
        match_len = (token & 0x0F) + 4
        if (token & 0x0F) == 15:
            while True:
                if bpos >= blen:
                    raise ValueError("Truncated LZ4 match length")
                extra = block[bpos]
                bpos += 1
                match_len += extra
                if extra != 255:
                    break
        start = len(out) - offset
        if offset >= match_len:
            out.extend(out[start : start + match_len])
        else:
            for _ in range(match_len):
                out.append(out[-offset])


def sanitize_filename_part(value: str, fallback: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9_-]+", "-", value.strip()).strip("-")
    return cleaned[:48] or fallback


def discover_signaling_url() -> str | None:
    env_url = os.environ.get("P2PSHARE_SIGNALING_URL", "").strip()
    if env_url:
        return env_url
    candidates = [
        pathlib.Path.cwd() / "config.toml",
        pathlib.Path(__file__).resolve().parent.parent / "config.toml",
    ]
    appdata = os.environ.get("APPDATA")
    if appdata:
        candidates.append(pathlib.Path(appdata) / "P2PShare" / "config.toml")
    for path in candidates:
        if not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        m = re.search(r'^\s*signaling_url\s*=\s*"([^"]+)"', text, re.MULTILINE)
        if m and m.group(1).strip():
            return m.group(1).strip()
    return None


def worker_admin_url(signaling: str) -> str:
    parsed = urllib.parse.urlparse(signaling.strip())
    scheme = {"wss": "https", "https": "https", "ws": "http", "http": "http"}.get(parsed.scheme.lower())
    if not scheme or not parsed.netloc:
        raise ValueError(f"Invalid signaling URL: {signaling}")
    return urllib.parse.urlunparse((scheme, parsed.netloc, "/admin/diagnostics/request", "", "", ""))


class _ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


class ReceiverState:
    def __init__(self, out_dir: pathlib.Path, upload_token: str, keep_lz4: bool) -> None:
        self.out_dir = out_dir
        self.upload_token = upload_token
        self.keep_lz4 = keep_lz4
        self.lock = threading.Lock()
        self.received = 0
        self.files: list[pathlib.Path] = []
        self.event = threading.Event()


def make_handler(state: ReceiverState):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:  # noqa: A003
            return

        def _send_json(self, status: int, payload: dict) -> None:
            raw = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/health":
                self._send_json(200, {"ok": True})
            else:
                self._send_json(404, {"error": "not_found"})

        def do_POST(self) -> None:  # noqa: N802
            if self.path != "/upload":
                self._send_json(404, {"error": "not_found"})
                return
            auth = self.headers.get("Authorization", "")
            prefix = "Bearer "
            if not auth.startswith(prefix) or not hmac.compare_digest(auth[len(prefix) :], state.upload_token):
                self._send_json(401, {"error": "unauthorized"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self._send_json(400, {"error": "invalid_length"})
                return
            if length < 4 or length > MAX_REPORT_BYTES:
                self._send_json(413, {"error": "invalid_length"})
                return
            compressed = self.rfile.read(length)
            if len(compressed) != length:
                self._send_json(400, {"error": "truncated_body"})
                return
            try:
                decompressed = decompress_lz4_frame(compressed)
            except ValueError as err:
                self._send_json(400, {"error": str(err)})
                return

            device = sanitize_filename_part(self.headers.get("X-P2P-Device", ""), "device")
            peer_name = sanitize_filename_part(self.headers.get("X-P2P-Peer-Name", ""), "peer")
            run_id = sanitize_filename_part(self.headers.get("X-P2P-Run-Id", ""), "run")
            stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d_%H-%M-%SZ")
            stem = f"{stamp}_{peer_name}_{device}_{run_id}"
            with state.lock:
                state.out_dir.mkdir(parents=True, exist_ok=True)
                dest = state.out_dir / f"{stem}.jsonl"
                idx = 1
                while dest.exists():
                    dest = state.out_dir / f"{stem}_{idx}.jsonl"
                    idx += 1
                dest.write_bytes(decompressed)
                if state.keep_lz4:
                    dest.with_suffix(".jsonl.lz4").write_bytes(compressed)
                state.received += 1
                state.files.append(dest)
                print(
                    f"[{state.received}] Saved {dest.name} "
                    f"({len(compressed) / 1024:.1f} KiB LZ4 -> {len(decompressed) / 1024:.1f} KiB JSONL)"
                )
                state.event.set()
            self._send_json(201, {"ok": True, "file": dest.name})

    return Handler


def resolve_cloudflared(exe: str) -> str:
    found = shutil.which(exe)
    if found:
        return found
    if exe == "cloudflared":
        script_dir = pathlib.Path(__file__).resolve().parent
        for candidate in (script_dir / "cloudflared.exe", pathlib.Path.cwd() / "cloudflared.exe"):
            if candidate.is_file():
                return str(candidate)
    if pathlib.Path(exe).is_file():
        return exe
    raise FileNotFoundError(
        f"Could not find '{exe}'. Put cloudflared.exe next to pull-diagnostics.py or pass --cloudflared PATH."
    )


def start_cloudflared(exe: str, port: int) -> tuple[subprocess.Popen[str], str]:
    resolved = resolve_cloudflared(exe)
    proc = subprocess.Popen(
        [resolved, "tunnel", "--no-autoupdate", "--url", f"http://127.0.0.1:{port}"],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    tunnel_url: list[str] = []
    lines: list[str] = []
    found = threading.Event()

    def reader() -> None:
        assert proc.stdout is not None
        for line in proc.stdout:
            lines.append(line.rstrip())
            if len(lines) > 100:
                lines.pop(0)
            m = TUNNEL_URL_RE.search(line)
            if m and not tunnel_url:
                tunnel_url.append(m.group(0))
                found.set()

    threading.Thread(target=reader, daemon=True).start()
    if not found.wait(timeout=25):
        proc.terminate()
        tail = "\n".join(lines[-15:])
        raise RuntimeError(f"Timed out waiting for cloudflared quick tunnel URL.\n{tail}")

    url = tunnel_url[0].rstrip("/")
    deadline = time.monotonic() + 25.0
    health_url = f"{url}/health"
    while time.monotonic() < deadline:
        try:
            health_req = urllib.request.Request(health_url, headers={"User-Agent": "P2PShare-Admin/1.0"})
            with urllib.request.urlopen(health_req, timeout=4) as resp:
                if resp.status == 200:
                    return proc, url
        except (urllib.error.URLError, TimeoutError, OSError):
            time.sleep(0.5)
    proc.terminate()
    raise RuntimeError(f"cloudflared tunnel {url} did not become reachable in time")


def run_self_test() -> int:
    # Synthetic LZ4 frame with uncompressed + compressed (RLE overlapping match) + checksums omitted cleanly
    # Build compressed block: "ABCD" literal + match offset=4, len=8 ("ABCDABCD") -> "ABCDABCDABCD\n"
    literal = b"ABCD"
    token = (len(literal) << 4) | (8 - 4)
    block = bytes([token]) + literal + struct.pack("<H", 4)
    frame = (
        struct.pack("<I", LZ4_FRAME_MAGIC)
        + bytes([0x60, 0x70, 0x73])  # FLG=01_1_00000, BD=0x70, HC=placeholder
        + struct.pack("<I", len(block))
        + block
        + struct.pack("<I", 0)
    )
    assert decompress_lz4_frame(frame) == b"ABCDABCDABCD"

    state = ReceiverState(pathlib.Path(os.getcwd()) / ".build" / "py-self-test", "tok_0123456789abcdef", False)
    server = _ThreadingHTTPServer(("127.0.0.1", 0), make_handler(state))
    port = server.server_address[1]
    t = threading.Thread(target=server.serve_forever, daemon=True)
    t.start()
    try:
        req = urllib.request.Request(
            f"http://127.0.0.1:{port}/upload",
            data=frame,
            method="POST",
            headers={
                "Authorization": "Bearer tok_0123456789abcdef",
                "Content-Type": "application/octet-stream",
                "X-P2P-Device": "TEST-PC",
                "X-P2P-Peer-Name": "Chovy",
                "X-P2P-Run-Id": "2026-12-07-01-02-03-004-00000005",
            },
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            assert resp.status == 201
        assert state.received == 1
        assert state.files[0].read_bytes() == b"ABCDABCDABCD"
    finally:
        server.shutdown()
        server.server_close()
        shutil.rmtree(state.out_dir, ignore_errors=True)
    print("Self-test passed")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Pull P2PShare diagnostic logs from a room straight to this PC.")
    parser.add_argument("--room", help="Named room to pull logs from (case-insensitive).")
    parser.add_argument("--count", type=int, default=1, help="Number of most recent runs per peer (1..10, default: 1).")
    parser.add_argument("--peer", action="append", default=[], help="Optional peer name substring or ID (repeatable).")
    parser.add_argument("--server", help="Signaling server URL (wss://... or https://...). Defaults to P2PSHARE_SIGNALING_URL or config.toml.")
    parser.add_argument("--secret", help="Worker DIAGNOSTICS_ADMIN_SECRET. Defaults to P2PSHARE_ADMIN_SECRET or prompt.")
    parser.add_argument("--secret-file", help="Path to UTF-8 text file containing DIAGNOSTICS_ADMIN_SECRET.")
    parser.add_argument("--out", help="Output folder for received .jsonl logs.")
    parser.add_argument("--cloudflared", default="cloudflared", help="Path to cloudflared executable (default: cloudflared).")
    parser.add_argument("--timeout", type=int, default=60, help="Seconds to wait for uploads (default: 60).")
    parser.add_argument("--keep-lz4", action="store_true", help="Also keep raw .jsonl.lz4 files.")
    parser.add_argument("--self-test", action="store_true", help="Run built-in LZ4 and HTTP receiver self-test.")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()
    if not args.room:
        parser.error("--room is required")
    if not (1 <= args.count <= 10):
        parser.error("--count must be between 1 and 10")

    signaling = args.server or discover_signaling_url()
    if not signaling:
        parser.error("Missing --server (and no P2PSHARE_SIGNALING_URL / config.toml found)")
    admin_url = worker_admin_url(signaling)

    secret = args.secret
    if not secret and args.secret_file:
        secret = pathlib.Path(args.secret_file).read_text(encoding="utf-8-sig").strip()
    if not secret:
        secret = os.environ.get("P2PSHARE_ADMIN_SECRET") or getpass.getpass("Admin secret: ")
    if not secret:
        parser.error("Admin secret cannot be empty")

    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d_%H-%M-%SZ")
    out_dir = pathlib.Path(args.out) if args.out else pathlib.Path.cwd() / "pulled-diagnostics" / f"{stamp}_{sanitize_filename_part(args.room, 'room')}"
    upload_token = secrets.token_urlsafe(32)
    state = ReceiverState(out_dir, upload_token, args.keep_lz4)
    server = _ThreadingHTTPServer(("127.0.0.1", 0), make_handler(state))
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tunnel_proc = None

    try:
        print(f"Starting cloudflared quick tunnel -> 127.0.0.1:{port} ...")
        tunnel_proc, tunnel_url = start_cloudflared(args.cloudflared, port)
        print(f"Tunnel ready: {tunnel_url}")

        payload = {
            "room": args.room,
            "count": args.count,
            "upload_url": f"{tunnel_url}/upload",
            "upload_token": upload_token,
        }
        if args.peer:
            payload["peers"] = args.peer

        req = urllib.request.Request(
            admin_url,
            data=json.dumps(payload).encode("utf-8"),
            method="POST",
            headers={
                "Authorization": f"Bearer {secret}",
                "Content-Type": "application/json",
                "User-Agent": "P2PShare-Admin/1.0",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                result = json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            detail = err.read().decode("utf-8", errors="replace")
            print(f"Server error HTTP {err.code}: {detail}", file=sys.stderr)
            return 1

        notified = int(result.get("notified", 0))
        members = [m.get("name") or m.get("id", "?") for m in result.get("members", [])]
        print(f"Room '{result.get('room', args.room)}' notified {notified} peer(s): {', '.join(members) or 'none'}")
        if notified == 0:
            return 0

        expected = notified * args.count
        deadline = time.monotonic() + max(5, args.timeout)
        print(f"Waiting up to {args.timeout}s for up to {expected} log(s) into {out_dir} ...")
        while time.monotonic() < deadline:
            with state.lock:
                if state.received >= expected:
                    break
            state.event.wait(timeout=0.5)
            state.event.clear()

        if state.received < expected:
            # Allow any peer with fewer than `count` local runs a brief final grace check.
            time.sleep(1.0)
        print(f"Done. Received {state.received} log(s) in {out_dir}")
        return 0 if state.received > 0 else 1
    except KeyboardInterrupt:
        print("\nInterrupted.")
        return 130
    finally:
        if tunnel_proc is not None:
            tunnel_proc.terminate()
            try:
                tunnel_proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                tunnel_proc.kill()
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    raise SystemExit(main())
