#!/usr/bin/env python3
"""Package P2PShare (Odin) Windows x64 release ZIP + latest.json (+ optional Ed25519 .sig).

Produces a bundle strictly compatible with the Rust v0.13.x updater allowlist:
  - P2PShare.exe
  - config.example.toml
  - app/* (FFmpeg DLLs + SDL3.dll + datachannel.dll + notices)
  - data/assets/* (fonts & icon font)
  - data/updates/managed.json (SHA-256 inventory of every other ZIP entry)
"""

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
INVENTORY_NAME = "data/updates/managed.json"
MAX_FILES = 256
MAX_UNPACKED = 512 * 1024 * 1024 - 256 * 1024
MAX_ZIP = 256 * 1024 * 1024

RESERVED_NAMES = {
    "CON", "PRN", "AUX", "NUL",
    *(f"COM{i}" for i in range(10)),
    *(f"LPT{i}" for i in range(10)),
}
ALLOWED_PART_RE = re.compile(r"^[A-Za-z0-9._-]+$")


def read_app_version() -> str:
    updater_odin = ROOT / "src" / "ops" / "updater.odin"
    m = re.search(r'APP_VERSION\s*::\s*"([^"]+)"', updater_odin.read_text(encoding="utf-8"))
    if not m:
        raise RuntimeError("Could not find APP_VERSION in src/ops/updater.odin")
    return m.group(1).strip()


def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1024 * 1024):
            h.update(chunk)
    return h.hexdigest().lower()


def is_managed_name(name: str) -> bool:
    if not name or len(name) > 180 or "\\" in name:
        return False
    for part in name.split("/"):
        if (
            not part
            or part.startswith(".")
            or part.endswith(".")
            or not ALLOWED_PART_RE.match(part)
            or part.split(".")[0].upper() in RESERVED_NAMES
        ):
            return False
    if name in ("P2PShare.exe", "config.example.toml"):
        return True
    if name.startswith("app/") or name.startswith("codecs/"):
        leaf = name.split("/", 1)[1]
        return bool(leaf) and "/" not in leaf
    if name.startswith("licenses/"):
        return bool(name[len("licenses/"):])
    if name.startswith("data/assets/"):
        return bool(name[len("data/assets/"):])
    return False


def verify_and_read_bytes(src_stream, expected: dict, name: str) -> bytes:
    buf = bytearray()
    sha = hashlib.sha256()
    limit = int(expected["bytes"])
    while chunk := src_stream.read(1024 * 1024):
        if len(buf) + len(chunk) > limit:
            raise ValueError(f"{name} exceeds pinned size {limit}")
        buf.extend(chunk)
        sha.update(chunk)
    if len(buf) != limit or sha.hexdigest().lower() != expected["sha256"].lower():
        raise ValueError(f"{name} does not match pinned size/SHA-256")
    return bytes(buf)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", default=str(ROOT / "dist"), help="Output directory for release artifacts")
    parser.add_argument("--exe", default=str(ROOT / "P2PShare.exe"), help="Path to P2PShare.exe")
    parser.add_argument("--sdl-dll", default="", help="Path to SDL3.dll (defaults to ROOT/app/SDL3.dll or ROOT/SDL3.dll)")
    parser.add_argument("--datachannel-dll", default="", help="Path to datachannel.dll (defaults to ROOT/app/datachannel.dll or ROOT/datachannel.dll)")
    parser.add_argument("--codec-dir", default="", help="Directory containing pinned FFmpeg DLLs (defaults to ROOT/app or ROOT/codecs)")
    parser.add_argument("--seed-zip", default="", help="Previous release ZIP containing pinned FFmpeg DLLs")
    parser.add_argument("--version", default="", help="Override release version")
    args = parser.parse_args()

    if args.codec_dir and args.seed_zip:
        print("Specify either --codec-dir or --seed-zip, not both", file=sys.stderr)
        return 1

    version = args.version.strip() or read_app_version()
    out_dir = Path(args.out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    exe_path = Path(args.exe).resolve()
    app_meta_dir = ROOT / "app" if (ROOT / "app").is_dir() else ROOT / "codecs"
    sdl_path = Path(args.sdl_dll).resolve() if args.sdl_dll else (
        (app_meta_dir / "SDL3.dll") if (app_meta_dir / "SDL3.dll").is_file() else (ROOT / "SDL3.dll")
    )
    dc_path = Path(args.datachannel_dll).resolve() if args.datachannel_dll else (
        (app_meta_dir / "datachannel.dll") if (app_meta_dir / "datachannel.dll").is_file() else (ROOT / "datachannel.dll")
    )
    cfg_example = ROOT / "config.example.toml"
    codecs_meta_dir = app_meta_dir
    assets_dir = ROOT / "assets"

    build_info = json.loads((codecs_meta_dir / "build-info.json").read_text(encoding="utf-8"))

    required_files = [
        exe_path,
        sdl_path,
        dc_path,
        cfg_example,
        codecs_meta_dir / "README.txt",
        codecs_meta_dir / "build-info.json",
        codecs_meta_dir / "ffmpeg-build-configuration.txt",
        codecs_meta_dir / "FFmpeg-COPYING.GPLv3.txt",
        assets_dir / "Inter-Regular.ttf",
        assets_dir / "JetBrainsMono-Regular.ttf",
        assets_dir / "lucide" / "lucide.ttf",
    ]
    for f in required_files:
        if not f.is_file():
            print(f"Missing required release file: {f}", file=sys.stderr)
            return 1

    zip_path = out_dir / ZIP_NAME
    if zip_path.exists():
        zip_path.unlink()

    inventory: dict[str, str] = {}
    seen_lower: set[str] = set()
    total_unpacked = 0

    def add_bytes(zf: zipfile.ZipFile, arc_name: str, data: bytes) -> None:
        nonlocal total_unpacked
        if not is_managed_name(arc_name):
            raise ValueError(f"ZIP entry not allowed by Rust updater allowlist: {arc_name}")
        low = arc_name.lower()
        if low in seen_lower:
            raise ValueError(f"Duplicate ZIP entry (case-insensitive): {arc_name}")
        seen_lower.add(low)
        total_unpacked += len(data)
        if total_unpacked > MAX_UNPACKED:
            raise ValueError("Unpacked archive exceeds updater size limit")
        zf.writestr(arc_name, data)
        inventory[arc_name] = hashlib.sha256(data).hexdigest().lower()

    def add_file(zf: zipfile.ZipFile, arc_name: str, src: Path) -> None:
        add_bytes(zf, arc_name, src.read_bytes())

    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        add_file(zf, "P2PShare.exe", exe_path)
        add_file(zf, "config.example.toml", cfg_example)

        # Runtime DLLs placed in app/ (delay-loaded via SetDllDirectoryW("<exe>/app")).
        add_file(zf, "app/SDL3.dll", sdl_path)
        add_file(zf, "app/datachannel.dll", dc_path)

        for meta_name in ("README.txt", "build-info.json", "ffmpeg-build-configuration.txt", "FFmpeg-COPYING.GPLv3.txt"):
            add_file(zf, f"app/{meta_name}", codecs_meta_dir / meta_name)

        if args.seed_zip:
            seed_path = Path(args.seed_zip).resolve()
            seed_meta = json.loads((codecs_meta_dir / "codec-seed.json").read_text(encoding="utf-8"))
            actual_seed = file_sha256(seed_path)
            if actual_seed != seed_meta["sha256"].lower():
                raise ValueError(f"Seed ZIP SHA-256 mismatch: expected {seed_meta['sha256']}, got {actual_seed}")
            with zipfile.ZipFile(seed_path, "r") as seed_zf:
                for dll_name, expected in build_info["files"].items():
                    src_entry = f"app/{dll_name}" if f"app/{dll_name}" in seed_zf.namelist() else f"codecs/{dll_name}"
                    with seed_zf.open(src_entry, "r") as stream:
                        add_bytes(zf, f"app/{dll_name}", verify_and_read_bytes(stream, expected, dll_name))
        else:
            codec_dir = Path(args.codec_dir).resolve() if args.codec_dir else codecs_meta_dir
            for dll_name, expected in build_info["files"].items():
                dll_path = codec_dir / dll_name
                if not dll_path.is_file():
                    raise FileNotFoundError(f"Missing codec DLL: {dll_path}")
                with dll_path.open("rb") as stream:
                    add_bytes(zf, f"app/{dll_name}", verify_and_read_bytes(stream, expected, dll_name))

        add_file(zf, "data/assets/Inter-Regular.ttf", assets_dir / "Inter-Regular.ttf")
        add_file(zf, "data/assets/JetBrainsMono-Regular.ttf", assets_dir / "JetBrainsMono-Regular.ttf")
        add_file(zf, "data/assets/lucide/lucide.ttf", assets_dir / "lucide" / "lucide.ttf")

        if len(inventory) > MAX_FILES:
            raise ValueError(f"Too many managed entries: {len(inventory)} > {MAX_FILES}")
        inv_bytes = json.dumps(inventory, sort_keys=True).encode("utf-8")
        if len(inv_bytes) > 256 * 1024:
            raise ValueError("managed.json exceeds 256 KiB limit")
        zf.writestr(INVENTORY_NAME, inv_bytes)

    with zipfile.ZipFile(zip_path, "r") as zf:
        if bad := zf.testzip():
            raise ValueError(f"ZIP integrity check failed on entry: {bad}")

    size = zip_path.stat().st_size
    if size > MAX_ZIP:
        raise ValueError(f"Compressed ZIP exceeds 256 MiB limit: {size}")
    sha256_hex = file_sha256(zip_path)

    manifest = {
        "tag_name": f"v{version}",
        "draft": False,
        "prerelease": False,
        "body": "",
        "assets": [
            {
                "name": ZIP_NAME,
                "size": size,
                "state": "uploaded",
                "digest": f"sha256:{sha256_hex}",
            },
            {
                "name": SIG_NAME,
                "size": 64,
                "state": "uploaded",
            },
        ],
    }
    (out_dir / "latest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    priv_hex = os.environ.get("P2PSHARE_UPDATE_SIGNING_KEY_HEX", "").strip()
    if priv_hex:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

        key = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(priv_hex))
        msg = f"P2PShare Windows x64 ZIP update v2\n{version}\n{sha256_hex}\n{size}\n".encode("utf-8")
        sig = key.sign(msg)
        (out_dir / SIG_NAME).write_bytes(sig)
        print(f"Signed {SIG_NAME} ({len(sig)} bytes)")

    print(f"Packaged {zip_path} ({len(inventory) + 1} entries, {size} bytes, version={version}, sha256={sha256_hex})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
