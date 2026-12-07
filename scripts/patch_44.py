#!/usr/bin/env python3
"""Apply Fortnite 44.00 binary patches and inject FnViabilityFix/FnKBMBridge LC_LOAD_DYLIBs."""

import argparse
import os
import struct
import subprocess
import sys

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_CODE_SIGNATURE = 0x1D

PATCHES_44_00 = [
    (
        0x01624224,
        bytes.fromhex("620280522300805204008052050080122c7dfe971f040031a10d0054"),
        bytes.fromhex("e200805298310094200e00371f2003d51f2003d51f2003d51f2003d5"),
        "ConvertToIOSPath: replace ODR Find() with StartsWith(\"/Users/\", 7)",
    ),
    (
        0x0D0B1E08,
        bytes.fromhex("2f004f006e00440065006d0061006e0064005200650073006f00750072006300650073002f000000"),
        bytes.fromhex("2f00550073006500720073002f000000000000000000000000000000000000000000000000000000"),
        "ConvertToIOSPath UTF-16LE literal: \"/OnDemandResources/\" -> \"/Users/\"",
    ),
    (
        0x01624C48,
        bytes.fromhex("6bae9795"),
        bytes.fromhex("1f2003d5"),
        "NOP BL tramp___Exit in RequiredEntitlements check (keep ADRP x20 at +4)",
    ),
    (
        0x0B02B43C,
        bytes.fromhex("e0030037"),
        bytes.fromhex("1f000014"),
        "CheckForDeviceViability: TBNZ w0, #0, +0x7c -> B +0x7c",
    ),
    (
        0x0BF919A8,
        bytes.fromhex("70d300b0"),
        bytes.fromhex("c0035fd6"),
        "__Exit stub -> RET",
    ),
    (
        0x0BF923A4,
        bytes.fromhex("70d30090"),
        bytes.fromhex("c0035fd6"),
        "__exit stub -> RET",
    ),
]

DYLIBS_TO_INJECT = [
    "@rpath/FnViabilityFix.dylib",
    "@rpath/FnKBMBridge.dylib",
]


def parse_load_commands(data: bytearray):
    magic, _, _, _, ncmds, sizeofcmds, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != 0xFEEDFACF:
        raise ValueError(f"Expected 64-bit little-endian Mach-O (0xfeedfacf), got {magic:#x}")

    cmds = []
    off = 32
    first_sect_off = None
    for idx in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        cmds.append((idx, cmd, cmdsize, off))
        if cmd == LC_SEGMENT_64:
            segname = data[off + 8 : off + 24].split(b"\x00", 1)[0]
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            if segname == b"__TEXT" and nsects > 0:
                # First section's file offset
                sect_offset = struct.unpack_from("<I", data, off + 72 + 48)[0]
                if sect_offset and (first_sect_off is None or sect_offset < first_sect_off):
                    first_sect_off = sect_offset
        off += cmdsize
    return ncmds, sizeofcmds, cmds, first_sect_off


def get_existing_dylibs(data: bytearray, cmds):
    names = set()
    for _, cmd, cmdsize, off in cmds:
        if cmd in (LC_LOAD_DYLIB, 0x18, 0x1F, 0x80000018):
            name_off = struct.unpack_from("<I", data, off + 8)[0]
            raw = data[off + name_off : off + cmdsize].split(b"\x00", 1)[0]
            names.add(raw.decode("utf-8", errors="replace"))
    return names


def build_load_dylib_cmd(dylib_path: str) -> bytes:
    path_bytes = dylib_path.encode("utf-8") + b"\x00"
    raw_size = 24 + len(path_bytes)
    cmdsize = (raw_size + 7) & ~7
    pad = cmdsize - raw_size
    return struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 0, 0, 0) + path_bytes + (b"\x00" * pad)


def main():
    parser = argparse.ArgumentParser(description="Patch Fortnite 44.00 executable and inject bridge dylibs.")
    parser.add_argument("app_path", help="Path to FortniteClient-IOS-Shipping.app")
    parser.add_argument(
        "--keep-update-fix",
        action="store_true",
        help="Keep Frameworks/FnMacUpdateFix-V0.5.8-beta.dylib (removed by default to avoid patcher wedge)",
    )
    args = parser.parse_args()

    app_path = os.path.abspath(args.app_path)
    bin_path = os.path.join(app_path, "FortniteClient-IOS-Shipping")
    if not os.path.isfile(bin_path):
        print(f"error: executable not found at {bin_path}", file=sys.stderr)
        sys.exit(1)

    with open(bin_path, "rb") as f:
        probe = bytearray(f.read(16384))
    _, _, cmds, _ = parse_load_commands(probe)
    if any(cmd == LC_CODE_SIGNATURE for _, cmd, _, _ in cmds):
        print("Removing existing code signature before patching Mach-O header...")
        subprocess.run(["codesign", "--remove-signature", bin_path], check=True)

    with open(bin_path, "rb") as f:
        data = bytearray(f.read())

    # 1. Verify and apply code patches
    for off, orig, patched, desc in PATCHES_44_00:
        cur = bytes(data[off : off + len(orig)])
        if cur == patched:
            print(f"[skip] {off:#010x}: already patched ({desc})")
        elif cur == orig:
            data[off : off + len(patched)] = patched
            print(f"[ok]   {off:#010x}: {orig.hex()} -> {patched.hex()} ({desc})")
        else:
            raise RuntimeError(
                f"Byte mismatch at {off:#x}: expected {orig.hex()} or {patched.hex()}, got {cur.hex()}"
            )

    # 2. Verify CVar strings (already renamed to *Qualitz in 44.00 tweaked IPA)
    for off, expected in [
        (0x0D52AB76, "Fort.Mobile.120FPS.MaxQualitz"),
        (0x0D52ACA6, "Fort.Mobile.120FPS.MaxResQualitz"),
    ]:
        enc = expected.encode("utf-16le")
        actual = bytes(data[off : off + len(enc)])
        if actual == enc:
            print(f"[ok]   {off:#010x}: CVar string already {expected!r}")
        else:
            print(f"[warn] {off:#010x}: unexpected UTF-16LE CVar bytes: {actual!r}")

    # 3. Inject LC_LOAD_DYLIB commands into Mach-O header slack
    ncmds, sizeofcmds, cmds, first_sect_off = parse_load_commands(data)
    existing = get_existing_dylibs(data, cmds)
    insert_off = 32 + sizeofcmds

    for dylib in DYLIBS_TO_INJECT:
        if dylib in existing:
            print(f"[skip] LC_LOAD_DYLIB already present: {dylib}")
            continue
        cmd_bytes = build_load_dylib_cmd(dylib)
        if first_sect_off is not None and insert_off + len(cmd_bytes) > first_sect_off:
            raise RuntimeError(
                f"Not enough header slack to inject {dylib}: need {insert_off + len(cmd_bytes):#x}, __text at {first_sect_off:#x}"
            )
        if any(b != 0 for b in data[insert_off : insert_off + len(cmd_bytes)]):
            raise RuntimeError(f"Non-zero bytes in header slack at {insert_off:#x}")
        data[insert_off : insert_off + len(cmd_bytes)] = cmd_bytes
        insert_off += len(cmd_bytes)
        sizeofcmds += len(cmd_bytes)
        ncmds += 1
        print(f"[ok]   injected LC_LOAD_DYLIB {dylib} (size={len(cmd_bytes):#x})")

    struct.pack_into("<II", data, 16, ncmds, sizeofcmds)

    with open(bin_path, "wb") as f:
        f.write(data)
    os.chmod(bin_path, 0o755)

    update_fix = os.path.join(app_path, "Frameworks", "FnMacUpdateFix-V0.5.8-beta.dylib")
    if not args.keep_update_fix and os.path.exists(update_fix):
        os.remove(update_fix)
        print(f"[ok]   removed {update_fix} (weak ref; prevents patcher stall)")

    print("Patched binary successfully.")


if __name__ == "__main__":
    main()
