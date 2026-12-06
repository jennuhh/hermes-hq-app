#!/usr/bin/env python3
"""Optimize a built Mac Catalyst app bundle (and optionally Sparkle.framework) for size without
affecting functionality or visual quality:

  1. Thin fat Mach-O binaries inside Contents/Frameworks/ (e.g. WebRTC.framework) to arm64.
  2. Strip the 13 unused alternate AppIcon-* 1024x1024 fallback `Icon Image` rasters from
     Contents/Resources/Assets.car while preserving primary `AppIcon`, all 14 Icon Composer
     `IconImageStack` / `IconGroup` / `Vector` / `Image` / `Color` layers, and all previews.
     Mac Catalyst never invokes UIApplication.setAlternateIconName; MacDockIcon renders every
     alternate icon live through IconServices (`ISIconStackAssetCatalogResource`).
  3. With `--sparkle <path/to/Sparkle.framework>`, thin all Mach-O executables inside Sparkle to
     arm64 and remove development-only Headers, PrivateHeaders, and Modules directories.

Usage:
  python3 scripts/optimize-mac-bundle.py "/path/to/Hermes HQ.app"
  python3 scripts/optimize-mac-bundle.py --sparkle "/path/to/Sparkle.framework"
"""
from __future__ import annotations

import argparse
import ctypes
import os
import pathlib
import shutil
import struct
import subprocess
import sys


def thin_macho_to_arm64(path: pathlib.Path) -> int:
    """Thin a single Mach-O binary to arm64 in place if it is a universal binary. Returns bytes saved."""
    if not path.is_file() or path.is_symlink():
        return 0
    probe = subprocess.run(["/usr/bin/lipo", "-archs", str(path)], capture_output=True, text=True)
    if probe.returncode != 0:
        return 0
    archs = probe.stdout.split()
    if "arm64" not in archs or len(archs) <= 1:
        return 0
    before = path.stat().st_size
    tmp = path.with_name(path.name + ".arm64.tmp")
    try:
        subprocess.run(["/usr/bin/lipo", "-thin", "arm64", str(path), "-output", str(tmp)], check=True)
        shutil.copymode(path, tmp)
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()
    saved = before - path.stat().st_size
    print(f"thinned {path.name}: {before / 1e6:.2f} MB -> {path.stat().st_size / 1e6:.2f} MB (-{saved / 1e6:.2f} MB)")
    return saved


def thin_frameworks_dir(frameworks_dir: pathlib.Path) -> int:
    saved = 0
    if not frameworks_dir.is_dir():
        return 0
    for p in sorted(frameworks_dir.rglob("*")):
        if not p.is_file() or p.is_symlink():
            continue
        # Quick magic check for Mach-O universal fat binary (0xcafebabe or 0xbebafeca)
        try:
            with p.open("rb") as f:
                magic = f.read(4)
        except OSError:
            continue
        if magic in (b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca"):
            saved += thin_macho_to_arm64(p)
    return saved


def trim_alternate_icon_fallbacks(car_path: pathlib.Path) -> int:
    """Remove alternate AppIcon-* 1024x1024 fallback rasters from Assets.car via CoreUI.
    Leaves primary AppIcon and all 14 IconImageStack / layer / preview renditions untouched."""
    if not car_path.is_file():
        return 0
    before = car_path.stat().st_size

    objc = ctypes.cdll.LoadLibrary("/usr/lib/libobjc.A.dylib")
    ctypes.cdll.LoadLibrary("/System/Library/Frameworks/Foundation.framework/Foundation")
    ctypes.cdll.LoadLibrary("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI")

    objc.objc_getClass.argtypes = [ctypes.c_char_p]
    objc.objc_getClass.restype = ctypes.c_void_p
    objc.sel_registerName.argtypes = [ctypes.c_char_p]
    objc.sel_registerName.restype = ctypes.c_void_p

    def msg(obj, sel_name, restype=ctypes.c_void_p, argtypes=(), *args):
        fn = ctypes.CFUNCTYPE(restype, ctypes.c_void_p, ctypes.c_void_p, *argtypes)(("objc_msgSend", objc))
        return fn(obj, objc.sel_registerName(sel_name.encode()), *args)

    def nsstr(s: str):
        return msg(objc.objc_getClass(b"NSString"), "stringWithUTF8String:", ctypes.c_void_p, (ctypes.c_char_p,), s.encode())

    def nsdata(raw_bytes: bytes):
        return msg(objc.objc_getClass(b"NSData"), "dataWithBytes:length:", ctypes.c_void_p, (ctypes.c_char_p, ctypes.c_ulong), raw_bytes, len(raw_bytes))

    mut_cls = objc.objc_getClass(b"CUIMutableCommonAssetStorage")
    storage = msg(msg(mut_cls, "alloc"), "initWithPath:forWriting:", ctypes.c_void_p, (ctypes.c_void_p, ctypes.c_bool), nsstr(str(car_path)), True)
    if not storage:
        raise RuntimeError(f"CoreUI failed to open {car_path} for writing")

    kf_ptr = msg(storage, "keyFormat")
    _tag, _ver, kcount = struct.unpack_from("<III", ctypes.string_at(kf_ptr, 12))
    id_list = struct.unpack_from(f"<{kcount}I", ctypes.string_at(kf_ptr + 12, 4 * kcount))
    id_to_idx = {ident: idx for idx, ident in enumerate(id_list)}

    keys = msg(storage, "allAssetKeys")
    count = msg(keys, "count", ctypes.c_ulong)
    removed = 0
    for i in range(count):
        rk = msg(keys, "objectAtIndex:", ctypes.c_void_p, (ctypes.c_ulong,), i)
        kl_ptr = msg(rk, "keyList")
        packed = [0] * kcount
        offset = 0
        while True:
            ident, val = struct.unpack_from("<HH", ctypes.string_at(kl_ptr + offset, 4))
            if ident == 0 and val == 0:
                break
            if ident in id_to_idx:
                packed[id_to_idx[ident]] = val
            offset += 4
        kd = nsdata(struct.pack(f"<{kcount}H", *packed))
        csi = msg(storage, "assetForKey:", ctypes.c_void_p, (ctypes.c_void_p,), kd)
        if not csi:
            continue
        length = msg(csi, "length", ctypes.c_ulong)
        if length < 184:
            continue
        ptr = msg(csi, "bytes", ctypes.c_void_p)
        raw_name = ctypes.string_at(ptr + 40, 128).split(b"\x00", 1)[0].decode("utf-8", "ignore")
        if raw_name.startswith("AppIcon-") and "1024x1024_" in raw_name and raw_name.endswith(".png"):
            msg(storage, "removeAssetForKey:", None, (ctypes.c_void_p,), kd)
            removed += 1

    if removed == 0:
        return 0

    ok = msg(storage, "writeToDiskAndCompact:", ctypes.c_bool, (ctypes.c_bool,), True)
    if not ok:
        raise RuntimeError(f"CoreUI writeToDiskAndCompact failed for {car_path}")

    after = car_path.stat().st_size
    saved = before - after
    print(f"trimmed Assets.car ({removed} alternate icon fallbacks): {before / 1e6:.2f} MB -> {after / 1e6:.2f} MB (-{saved / 1e6:.2f} MB)")
    return saved


def optimize_sparkle(framework: pathlib.Path) -> int:
    """Thin Sparkle.framework Mach-Os to arm64 and remove non-runtime Headers/PrivateHeaders/Modules."""
    if not framework.is_dir():
        return 0
    saved = 0
    # Remove development headers & module maps (unused at runtime; Apple recommends stripping before shipping).
    for rel in ("Headers", "PrivateHeaders", "Modules",
                "Versions/B/Headers", "Versions/B/PrivateHeaders", "Versions/B/Modules"):
        target = framework / rel
        if target.is_symlink():
            target.unlink()
        elif target.is_dir():
            saved += sum(p.stat().st_size for p in target.rglob("*") if p.is_file() and not p.is_symlink())
            shutil.rmtree(target)
    saved += thin_frameworks_dir(framework)
    return saved


def optimize_app(app: pathlib.Path) -> int:
    contents = app / "Contents"
    if not contents.is_dir():
        return 0
    saved = 0
    saved += thin_frameworks_dir(contents / "Frameworks")
    saved += trim_alternate_icon_fallbacks(contents / "Resources/Assets.car")
    return saved


def main() -> int:
    parser = argparse.ArgumentParser(description="Optimize Mac Catalyst .app bundle or Sparkle.framework for size.")
    parser.add_argument("app", nargs="?", help="Path to Hermes HQ.app")
    parser.add_argument("--sparkle", help="Path to Sparkle.framework to thin and strip headers")
    args = parser.parse_args()
    total_saved = 0
    if args.app:
        total_saved += optimize_app(pathlib.Path(args.app))
    if args.sparkle:
        total_saved += optimize_sparkle(pathlib.Path(args.sparkle))
    if not args.app and not args.sparkle:
        parser.error("Pass an .app path and/or --sparkle path.")
    print(f"optimize-mac-bundle: total saved {total_saved / 1e6:.2f} MB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
