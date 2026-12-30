#!/usr/bin/env python3
"""Build a standalone arm64 static archive of Lottie 4.5.1 + C-ABI bridge."""

from __future__ import annotations

import os
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path

LOTTIE_REPO = "https://github.com/airbnb/lottie-ios.git"
LOTTIE_TAG = "4.5.1"

WORK_ROOT = Path("/tmp/lottie4_build")
SRC_ROOT = Path("/tmp/lottie4_src")
LOTTIE_DIR = SRC_ROOT / "lottie-ios"
REPO_ROOT = Path(__file__).resolve().parent.parent
BRIDGE_FILE = REPO_ROOT / "Bridge" / "LottieBridge.swift"
OUT_ARCHIVE = REPO_ROOT / "libLottie4_arm64.a"

EXCLUDED_SEGMENTS = (
    "/Public/MacOS/",
    "/Public/visionOS/",
)

STANDARD_IOS165_FORCE_LOADS = {
    "swiftCore",
    "swiftFoundation",
    "swiftUIKit",
    "swiftQuartzCore",
    "swiftCoreGraphics",
    "swiftCoreFoundation",
    "swiftCoreImage",
    "swiftDarwin",
    "swiftDispatch",
    "swiftMetal",
    "swiftObjectiveC",
    "swiftos",
    "swiftsimd",
    "swift_Concurrency",
    "swift_StringProcessing",
    "swift_RegexParser",
    "swiftAccelerate",
    "swiftCoreMedia",
    "swiftAVFoundation",
    "swiftUniformTypeIdentifiers",
}

COMPAT_LIBS = [
    "libswiftCompatibility56.a",
    "libswiftCompatibilityConcurrency.a",
    "libswiftCompatibilityPacks.a",
]

MH_MAGIC_64 = 0xFEEDFACF
LC_LINKER_OPTION = 0x2D


def run(cmd: list[str], cwd: Path | None = None, capture: bool = False) -> str:
    print("+", " ".join(cmd[:12]) + (" ..." if len(cmd) > 12 else ""))
    res = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )
    return res.stdout if capture else ""


def strip_lc_linker_option(obj_path: Path) -> int:
    data = bytearray(obj_path.read_bytes())
    if len(data) < 32:
        return 0
    magic, _cputype, _cpusubtype, _filetype, ncmds, sizeofcmds, _flags, _reserved = struct.unpack_from(
        "<IIIIIIII", data, 0
    )
    if magic != MH_MAGIC_64:
        return 0
    if 32 + sizeofcmds > len(data):
        return 0

    kept = bytearray()
    removed = 0
    offset = 32
    end = 32 + sizeofcmds

    for _ in range(ncmds):
        if offset + 8 > end:
            raise RuntimeError(f"Malformed load command in {obj_path}")
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmdsize < 8 or offset + cmdsize > end:
            raise RuntimeError(f"Invalid cmdsize {cmdsize} in {obj_path}")
        if cmd == LC_LINKER_OPTION:
            removed += 1
        else:
            kept.extend(data[offset : offset + cmdsize])
        offset += cmdsize

    if removed > 0:
        new_sizeofcmds = len(kept)
        new_ncmds = ncmds - removed
        pad = sizeofcmds - new_sizeofcmds
        data[32:end] = kept + (b"\x00" * pad)
        struct.pack_into("<II", data, 16, new_ncmds, new_sizeofcmds)
        obj_path.write_bytes(data)

    return removed


def sanitize_objc_names(swift_files: list[Path]) -> int:
    pattern = re.compile(r"@objc\(\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)")
    total = 0
    for path in swift_files:
        text = path.read_text(encoding="utf-8")
        new_text, count = pattern.subn(r"@objc(_L4S_\1)", text)
        if count > 0:
            path.write_text(new_text, encoding="utf-8")
            total += count
    return total


def extract_compat_objects(ios_sdk_toolchain_lib: Path, out_dir: Path) -> list[Path]:
    extracted: list[Path] = []
    for lib_name in COMPAT_LIBS:
        lib_path = ios_sdk_toolchain_lib / lib_name
        if not lib_path.is_file():
            print(f"Skipping missing compat lib: {lib_name}")
            continue
        stem = lib_path.stem
        sub = out_dir / stem
        sub.mkdir(parents=True, exist_ok=True)

        thin_lib = sub / f"{stem}_arm64.a"
        lipo_info = run(["xcrun", "lipo", "-info", str(lib_path)], capture=True)
        if "Non-fat file" in lipo_info:
            shutil.copy2(lib_path, thin_lib)
        else:
            run(["xcrun", "lipo", "-thin", "arm64", str(lib_path), "-output", str(thin_lib)])

        run(["xcrun", "ar", "-x", str(thin_lib)], cwd=sub)
        thin_lib.unlink(missing_ok=True)
        for member in sorted(sub.glob("*.o")):
            renamed = out_dir / f"{stem}_{member.name}"
            member.rename(renamed)
            extracted.append(renamed)
    print(f"Extracted {len(extracted)} compat object files")
    return extracted


def find_extra_force_loads(obj_files: list[Path]) -> list[str]:
    extras: set[str] = set()
    prefix = "__swift_FORCE_LOAD_$_"
    for obj in obj_files:
        out = run(["xcrun", "nm", "-u", str(obj)], capture=True)
        for line in out.splitlines():
            sym = line.strip().split()[-1] if line.strip() else ""
            if sym.startswith(prefix):
                name = sym[len(prefix) :]
                if name not in STANDARD_IOS165_FORCE_LOADS:
                    extras.add(name)
    return sorted(extras)


def main() -> int:
    if WORK_ROOT.exists():
        shutil.rmtree(WORK_ROOT)
    WORK_ROOT.mkdir(parents=True, exist_ok=True)
    if SRC_ROOT.exists():
        shutil.rmtree(SRC_ROOT)
    SRC_ROOT.mkdir(parents=True, exist_ok=True)

    run(["git", "clone", "--depth", "1", "--branch", LOTTIE_TAG, LOTTIE_REPO, str(LOTTIE_DIR)])

    sources_dir = LOTTIE_DIR / "Sources"
    swift_files: list[Path] = []
    for p in sorted(sources_dir.rglob("*.swift")):
        posix = "/" + p.relative_to(sources_dir).as_posix()
        if any(seg in posix for seg in EXCLUDED_SEGMENTS):
            continue
        swift_files.append(p)
    print(f"Collected {len(swift_files)} Lottie Swift source files")
    if not swift_files:
        raise RuntimeError("No Swift sources found in lottie-ios/Sources")

    renamed_objc = sanitize_objc_names(swift_files)
    print(f"Renamed {renamed_objc} explicit @objc(...) symbols to _L4S_*")

    ios_sdk = run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], capture=True).strip()
    dev_dir = run(["xcode-select", "-p"], capture=True).strip()
    toolchain_swift_lib = Path(dev_dir) / "Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/iphoneos"
    print(f"iOS SDK: {ios_sdk}")
    print(f"Toolchain Swift lib: {toolchain_swift_lib}")

    objs_core_dir = WORK_ROOT / "objs_core"
    objs_bridge_dir = WORK_ROOT / "objs_bridge"
    objs_compat_dir = WORK_ROOT / "objs_compat"
    for d in (objs_core_dir, objs_bridge_dir, objs_compat_dir):
        d.mkdir(parents=True, exist_ok=True)

    core_obj = objs_core_dir / "LottieCoreStatic.o"
    core_module = WORK_ROOT / "LottieCoreStatic.swiftmodule"
    swiftc_core_cmd = [
        "xcrun", "--sdk", "iphoneos", "swiftc",
        "-sdk", ios_sdk,
        "-target", "arm64-apple-ios15.0",
        "-swift-version", "5",
        "-Osize",
        "-whole-module-optimization",
        "-parse-as-library",
        "-module-name", "LottieCoreStatic",
        "-emit-module",
        "-emit-module-path", str(core_module),
        "-emit-object",
        "-o", str(core_obj),
        *[str(f) for f in swift_files],
    ]
    run(swiftc_core_cmd, cwd=objs_core_dir)

    bridge_obj = objs_bridge_dir / "LottieBridge.o"
    swiftc_bridge_cmd = [
        "xcrun", "--sdk", "iphoneos", "swiftc",
        "-sdk", ios_sdk,
        "-target", "arm64-apple-ios15.0",
        "-swift-version", "5",
        "-Osize",
        "-parse-as-library",
        "-module-name", "LottieBridge",
        "-I", str(WORK_ROOT),
        "-emit-object",
        "-o", str(bridge_obj),
        str(BRIDGE_FILE),
    ]
    run(swiftc_bridge_cmd, cwd=objs_bridge_dir)

    compat_objs = extract_compat_objects(toolchain_swift_lib, objs_compat_dir)
    all_objs = [core_obj, bridge_obj, *compat_objs]

    extra_force_loads = find_extra_force_loads(all_objs)
    if extra_force_loads:
        print(f"Generating weak shims for extra force-load symbols: {extra_force_loads}")
        shim_lines = []
        for name in extra_force_loads:
            # In C, symbol _swift_FORCE_LOAD_$_foo compiles to Mach-O __swift_FORCE_LOAD_$_foo
            shim_lines.append(
                f'__attribute__((visibility("hidden"), weak)) char _swift_FORCE_LOAD_$_{name} = 0;'
            )
        shim_c = WORK_ROOT / "force_load_shims.c"
        shim_o = WORK_ROOT / "force_load_shims.o"
        shim_c.write_text("\n".join(shim_lines) + "\n", encoding="utf-8")
        run([
            "xcrun", "--sdk", "iphoneos", "clang",
            "-arch", "arm64",
            "-isysroot", ios_sdk,
            "-miphoneos-version-min=15.0",
            "-c", str(shim_c),
            "-o", str(shim_o),
        ])
        all_objs.append(shim_o)

    total_stripped = 0
    for obj in all_objs:
        total_stripped += strip_lc_linker_option(obj)
    print(f"Stripped {total_stripped} LC_LINKER_OPTION load commands across {len(all_objs)} object files")

    OUT_ARCHIVE.unlink(missing_ok=True)
    run(["xcrun", "libtool", "-static", "-arch_only", "arm64", "-o", str(OUT_ARCHIVE), *[str(o) for o in all_objs]])

    if not OUT_ARCHIVE.is_file() or OUT_ARCHIVE.stat().st_size == 0:
        raise RuntimeError("Output archive missing or empty")

    nm_out = run(["xcrun", "nm", "-g", str(OUT_ARCHIVE)], capture=True)
    for req_sym in ("_L4Bridge_CreateView", "_L4Bridge_LoadJSON"):
        if req_sym not in nm_out:
            raise RuntimeError(f"Required symbol {req_sym} not exported by {OUT_ARCHIVE}")

    size_mb = OUT_ARCHIVE.stat().st_size / (1024 * 1024)
    print(f"SUCCESS: {OUT_ARCHIVE} ({size_mb:.2f} MB)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
