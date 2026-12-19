#!/usr/bin/env python3
"""Package P2PShare (Odin) Windows x64 release ZIP + latest.json (+ optional Ed25519 .sig)."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ZIP_NAME = "P2PShare-Windows-x64.zip"
SIG_NAME = "P2PShare-Windows-x64.zip.sig"


def read_app_version() -> str:
    updater_odin = ROOT / "src" / "ops" / "updater.odin"
    m = re.search(r'APP_VERSION\s*::\s*"([^"]+)"', updater_odin.read_text(encoding="utf-8"))
    if not m:
        raise RuntimeError("Could not find APP_VERSION in src/ops/updater.odin")
    return m.group(1).strip()


def add_tree(zf: zipfile.ZipFile, src_dir: Path, arc_prefix: str) -> int:
    count = 0
    for p in sorted(src_dir.rglob("*")):
        if p.is_file():
            rel = p.relative_to(src_dir).as_posix()
            zf.write(p, f"{arc_prefix}/{rel}")
            count += 1
    return count


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", default=str(ROOT / "dist"), help="Output directory for release artifacts")
    parser.add_argument("--version", default="", help="Override release version")
    args = parser.parse_args()

    version = args.version.strip() or read_app_version()
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    required_files = [
        ROOT / "P2PShare.exe",
        ROOT / "SDL3.dll",
        ROOT / "datachannel.dll",
        ROOT / "config.example.toml",
    ]
    for f in required_files:
        if not f.is_file():
            print(f"Missing required release file: {f}", file=sys.stderr)
            return 1

    zip_path = out_dir / ZIP_NAME
    entries = 0
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for f in required_files:
            zf.write(f, f.name)
            entries += 1
        for folder in ("assets", "shaders", "codecs"):
            d = ROOT / folder
            if d.is_dir():
                entries += add_tree(zf, d, folder)

    data = zip_path.read_bytes()
    size = len(data)
    sha256_hex = hashlib.sha256(data).hexdigest().lower()

    manifest = {
        "version": version,
        "size": size,
        "sha256": sha256_hex,
    }
    (out_dir / "latest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    priv_hex = os.environ.get("P2PSHARE_UPDATE_SIGNING_KEY_HEX", "").strip()
    if priv_hex:
        try:
            from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

            key = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(priv_hex))
            msg = f"P2PShare Windows x64 ZIP update v2\n{version}\n{sha256_hex}\n{size}\n".encode("utf-8")
            sig = key.sign(msg)
            (out_dir / SIG_NAME).write_bytes(sig)
            print(f"Signed {SIG_NAME} ({len(sig)} bytes)")
        except Exception as exc:
            print(f"Failed to sign update: {exc}", file=sys.stderr)
            return 1

    print(f"Packaged {zip_path} ({entries} files, {size} bytes, version={version}, sha256={sha256_hex})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
