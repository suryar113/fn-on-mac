#!/usr/bin/env python3
"""Version-agnostic Mach-O patcher for Fortnite iOS-on-macOS (PlayCover / WrappedBundle IPA).

Locates every patch site dynamically from Mach-O symbol stubs and unique string xrefs
so minor/major game updates (e.g. 44.00 -> 44.10) do not depend on hardcoded offsets.
Idempotent: safe to re-run on an already-patched app bundle.
"""

import argparse
import glob
import os
import struct
import subprocess
import sys

LC_SYMTAB = 0x2
LC_DYSYMTAB = 0xB
LC_LOAD_DYLIB = 0xC
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D

INSN_NOP = 0xD503201F
INSN_RET = 0xD65F03C0

DYLIBS_TO_INJECT = [
    "@rpath/FnViabilityFix.dylib",
    "@rpath/FnKBMBridge.dylib",
]


def parse_macho(data: bytearray):
    magic, _, _, _, ncmds, sizeofcmds, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != 0xFEEDFACF:
        raise ValueError(f"Expected 64-bit little-endian Mach-O (0xfeedfacf), got {magic:#x}")

    cmds = []
    symtab = None
    dysymtab = None
    stubs = None
    text_sect = None
    first_sect_off = None

    off = 32
    for idx in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, off)
        cmds.append((idx, cmd, cmdsize, off))
        if cmd == LC_SYMTAB:
            _, _, symoff, nsyms, stroff, strsize = struct.unpack_from("<IIIIII", data, off)
            symtab = (symoff, nsyms, stroff, strsize)
        elif cmd == LC_DYSYMTAB:
            indirectsymoff, nindirectsyms = struct.unpack_from("<II", data, off + 56)
            dysymtab = (indirectsymoff, nindirectsyms)
        elif cmd == LC_SEGMENT_64:
            segname = data[off + 8 : off + 24].split(b"\x00", 1)[0]
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            soff = off + 72
            for sidx in range(nsects):
                sectname = data[soff : soff + 16].split(b"\x00", 1)[0]
                addr, size, foff, _, _, _, _, r1, r2, _ = struct.unpack_from(
                    "<QQIIIIIIII", data, soff + 32
                )
                # Note: soff+32 has addr(8), size(8), offset(4), align(4), reloff(4), nreloc(4),
                # flags(4), reserved1(4), reserved2(4), reserved3(4) -> format <QQIIIIIIII is 8+8+8*4 = 48 bytes
                if segname == b"__TEXT" and sidx == 0 and foff:
                    if first_sect_off is None or foff < first_sect_off:
                        first_sect_off = foff
                if segname == b"__TEXT" and sectname == b"__text":
                    text_sect = (foff, size)
                elif segname == b"__TEXT" and sectname == b"__stubs":
                    stubs = (foff, size, r1, r2)
                soff += 80
        off += cmdsize

    return {
        "ncmds": ncmds,
        "sizeofcmds": sizeofcmds,
        "cmds": cmds,
        "symtab": symtab,
        "dysymtab": dysymtab,
        "stubs": stubs,
        "text": text_sect,
        "first_sect_off": first_sect_off,
    }


def find_stub_offsets(data: bytearray, info, target_names):
    symoff, _, stroff, _ = info["symtab"]
    indirectsymoff, _ = info["dysymtab"]
    foff, size, ind_start, stride = info["stubs"]
    if stride == 0:
        stride = 12
    count = size // stride
    found = {}
    for i in range(count):
        sym_idx = struct.unpack_from("<I", data, indirectsymoff + (ind_start + i) * 4)[0]
        if sym_idx & 0xC0000000:
            continue
        n_strx = struct.unpack_from("<I", data, symoff + sym_idx * 16)[0]
        end = data.find(b"\x00", stroff + n_strx)
        name = data[stroff + n_strx : end].decode("utf-8", errors="replace")
        if name in target_names:
            found[name] = foff + i * stride
    return found


def find_unique_utf16(data: bytearray, s: str, text_end: int):
    pat = (s + "\x00").encode("utf-16-le")
    matches = []
    idx = text_end
    while True:
        idx = data.find(pat, idx)
        if idx < 0:
            break
        matches.append(idx)
        idx += 2
    return matches


def scan_adrp_add_xrefs(data: bytearray, text_start: int, text_end: int, target_addrs):
    """Single-pass scan over __TEXT,__text for ADRP+ADD referencing any address in target_addrs."""
    page_map = {}
    for t in target_addrs:
        page_map.setdefault(t & ~0xFFF, []).append((t & 0xFFF, t))
    results = {t: [] for t in target_addrs}

    words = memoryview(data)[text_start:text_end].cast("I")
    n = len(words)
    for i in range(n - 1):
        i1 = words[i]
        if (i1 & 0x9F000000) != 0x90000000:
            continue
        immlo = (i1 >> 29) & 3
        immhi = (i1 >> 5) & 0x7FFFF
        imm = (immhi << 2) | immlo
        if imm & 0x100000:
            imm -= 0x200000
        off = text_start + i * 4
        page = (off & ~0xFFF) + (imm << 12)
        candidates = page_map.get(page)
        if not candidates:
            continue
        i2 = words[i + 1]
        if (i2 & 0xFFC00000) != 0x91000000:
            continue
        if ((i2 >> 5) & 0x1F) != (i1 & 0x1F):
            continue
        imm12 = (i2 >> 10) & 0xFFF
        for t_off, t in candidates:
            if imm12 == t_off:
                results[t].append(off)
    return results


def decode_b_or_bl(insn: int, pc: int, want_bl: bool):
    mask = 0xFC000000
    expected = 0x94000000 if want_bl else 0x14000000
    if (insn & mask) != expected:
        return None
    imm = insn & 0x03FFFFFF
    if imm & 0x02000000:
        imm -= 0x04000000
    return pc + (imm << 2)


def encode_bl(pc: int, target: int) -> int:
    delta = target - pc
    if delta & 3 or not (-0x8000000 <= delta < 0x8000000):
        raise ValueError(f"BL target {target:#x} out of range from {pc:#x}")
    return 0x94000000 | ((delta >> 2) & 0x03FFFFFF)


def encode_tbnz_w0(pc: int, target: int) -> int:
    delta = target - pc
    if delta & 3 or not (-0x8000 <= delta < 0x8000):
        raise ValueError(f"TBNZ target {target:#x} out of range from {pc:#x}")
    return 0x37000000 | (((delta >> 2) & 0x3FFF) << 5)


def patch_u32(data: bytearray, off: int, new_insn: int, desc: str, already_ok: bool = False):
    cur = struct.unpack_from("<I", data, off)[0]
    if cur == new_insn or already_ok:
        print(f"[skip] {off:#010x}: {desc} (already {cur:#010x})")
        return False
    struct.pack_into("<I", data, off, new_insn)
    print(f"[ok]   {off:#010x}: {cur:#010x} -> {new_insn:#010x} ({desc})")
    return True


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
    return (
        struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 0, 0, 0)
        + path_bytes
        + (b"\x00" * (cmdsize - raw_size))
    )


def apply_dynamic_patches(data: bytearray):
    info = parse_macho(data)
    text_start, text_size = info["text"]
    text_end = text_start + text_size

    # 1. Resolve __Exit and __exit stubs via Mach-O indirect symbol table
    stubs = find_stub_offsets(data, info, {"__Exit", "__exit"})
    for sym in ("__Exit", "__exit"):
        if sym not in stubs:
            raise RuntimeError(f"Could not find stub for {sym}")
        patch_u32(data, stubs[sym], INSN_RET, f"{sym} stub -> RET")

    exit_stub = stubs["__Exit"]

    # 2. Locate unique UTF-16LE string anchors
    odr_hits = find_unique_utf16(data, "/OnDemandResources/", text_end)
    users_hits = find_unique_utf16(data, "/Users/", text_end)
    pvar_hits = find_unique_utf16(data, "/private/var/", text_end)
    reqent_hits = find_unique_utf16(data, "RequiredEntitlements", text_end)
    nominmem_hits = find_unique_utf16(data, "NoMinMemCheck", text_end)
    viabfail_hits = find_unique_utf16(data, "FN CheckForDeviceViability failed", text_end)

    for name, hits in [
        ("/private/var/", pvar_hits),
        ("RequiredEntitlements", reqent_hits),
        ("NoMinMemCheck", nominmem_hits),
        ("FN CheckForDeviceViability failed", viabfail_hits),
    ]:
        if len(hits) != 1:
            raise RuntimeError(f"Expected 1 hit for UTF-16LE '{name}', got {len(hits)}: {[hex(x) for x in hits]}")

    # ConvertToIOSPath string might already be patched to /Users/
    if len(odr_hits) == 1:
        convert_str_off = odr_hits[0]
        convert_already_str = False
    elif users_hits:
        # Pick the /Users/ literal right near /private/var/
        pvar = pvar_hits[0]
        near = [h for h in users_hits if abs(h - pvar) < 0x100]
        if len(near) != 1:
            raise RuntimeError("Could not uniquely identify ConvertToIOSPath literal")
        convert_str_off = near[0]
        convert_already_str = True
    else:
        raise RuntimeError("Could not find ConvertToIOSPath '/OnDemandResources/' or '/Users/' literal")

    targets = [convert_str_off, pvar_hits[0], reqent_hits[0], nominmem_hits[0], viabfail_hits[0]]
    xrefs = scan_adrp_add_xrefs(data, text_start, text_end, targets)

    for t in targets:
        if len(xrefs[t]) != 1:
            raise RuntimeError(f"Expected 1 ADRP+ADD xref to {t:#x}, got {[hex(x) for x in xrefs[t]]}")

    # 3. Patch RequiredEntitlements BL __Exit -> NOP
    req_xref = xrefs[reqent_hits[0]][0]
    req_nop_off = None
    for off in range(req_xref, req_xref + 0xA0, 4):
        insn = struct.unpack_from("<I", data, off)[0]
        dest = decode_b_or_bl(insn, off, want_bl=True)
        if dest is not None:
            if dest == exit_stub:
                req_nop_off = off
                break
            if text_start <= dest < text_end:
                tramp = decode_b_or_bl(struct.unpack_from("<I", data, dest)[0], dest, want_bl=False)
                if tramp == exit_stub:
                    req_nop_off = off
                    break
    if req_nop_off is not None:
        patch_u32(data, req_nop_off, INSN_NOP, "NOP BL __Exit in RequiredEntitlements")
    else:
        # Check if an earlier run already NOPed it before printing
        print(f"[skip] RequiredEntitlements near {req_xref:#010x}: no BL __Exit found (likely already NOPed)")

    # 4. Patch CheckForDeviceViability: TBNZ w0, #0, +imm14 -> B +imm14
    nomin_xref = xrefs[nominmem_hits[0]][0]
    viab_xref = xrefs[viabfail_hits[0]][0]
    if not (0 < viab_xref - nomin_xref < 0x200):
        raise RuntimeError(f"Unexpected layout between NoMinMemCheck ({nomin_xref:#x}) and Viability fail ({viab_xref:#x})")
    viab_patched = False
    for off in range(nomin_xref + 8, nomin_xref + 0x20, 4):
        insn = struct.unpack_from("<I", data, off)[0]
        if (insn & 0x7F00001F) == 0x37000000:  # TBNZ w0, #0, imm14
            imm14 = (insn >> 5) & 0x3FFF
            if imm14 & 0x2000:
                imm14 |= ~0x3FFF
            b_insn = 0x14000000 | (imm14 & 0x03FFFFFF)
            patch_u32(data, off, b_insn, "CheckForDeviceViability: TBNZ w0, #0 -> B")
            viab_patched = True
            break
        if (insn & 0xFC000000) == 0x14000000 and off == nomin_xref + 0xC:
            print(f"[skip] {off:#010x}: CheckForDeviceViability already unconditional B ({insn:#010x})")
            viab_patched = True
            break
    if not viab_patched:
        raise RuntimeError(f"Could not locate TBNZ w0, #0 after NoMinMemCheck at {nomin_xref:#x}")

    # 5. Patch ConvertToIOSPath: replace /OnDemandResources/ Find() with StartsWith("/Users/", 7)
    conv_xref = xrefs[convert_str_off][0]
    pvar_xref = xrefs[pvar_hits[0]][0]
    if not (0 < pvar_xref - conv_xref <= 0x40):
        raise RuntimeError(f"Unexpected ConvertToIOSPath block layout ({conv_xref:#x} .. {pvar_xref:#x})")

    # pvar check layout:
    #   +0x00: ADRP
    #   +0x04: ADD
    #   +0x08: ADD x0, sp, #imm
    #   +0x0c: MOV w2, #0xd
    #   +0x10: BL FString::StartsWith
    #   +0x14: TBNZ w0, #0, ret_ok
    starts_with_addr = decode_b_or_bl(struct.unpack_from("<I", data, pvar_xref + 0x10)[0], pvar_xref + 0x10, want_bl=True)
    tbnz_pvar = struct.unpack_from("<I", data, pvar_xref + 0x14)[0]
    if starts_with_addr is None or (tbnz_pvar & 0x7F00001F) != 0x37000000:
        raise RuntimeError(f"Unexpected /private/var/ check pattern at {pvar_xref:#x}")
    imm14 = (tbnz_pvar >> 5) & 0x3FFF
    if imm14 & 0x2000:
        imm14 -= 0x4000
    ret_ok = (pvar_xref + 0x14) + (imm14 << 2)

    if not convert_already_str:
        old_bytes = (b"/\x00O\x00n\x00D\x00e\x00m\x00a\x00n\x00d\x00R\x00e\x00s\x00o\x00u\x00r\x00c\x00e\x00s\x00/\x00\x00\x00")
        if data[convert_str_off : convert_str_off + len(old_bytes)] != old_bytes:
            raise RuntimeError(f"Unexpected UTF-16LE bytes at {convert_str_off:#x}")
        new_bytes = "/Users/\x00".encode("utf-16-le").ljust(len(old_bytes), b"\x00")
        data[convert_str_off : convert_str_off + len(old_bytes)] = new_bytes
        print(f"[ok]   {convert_str_off:#010x}: '/OnDemandResources/' -> '/Users/'")
    else:
        print(f"[skip] {convert_str_off:#010x}: ConvertToIOSPath literal already '/Users/'")

    # Replace instructions from conv_xref + 0xC up to pvar_xref
    desired = [
        0x528000E2,  # mov w2, #7
        encode_bl(conv_xref + 0x10, starts_with_addr),
        encode_tbnz_w0(conv_xref + 0x14, ret_ok),
    ]
    slot_count = (pvar_xref - (conv_xref + 0xC)) // 4
    if slot_count < len(desired):
        raise RuntimeError(f"Insufficient instruction slots ({slot_count}) in ConvertToIOSPath")
    while len(desired) < slot_count:
        desired.append(INSN_NOP)
    for idx, insn in enumerate(desired):
        patch_u32(
            data,
            conv_xref + 0xC + idx * 4,
            insn,
            f"ConvertToIOSPath StartsWith('/Users/') [+{idx*4:#x}]",
        )

    # 6. Optional CVar rename (if shipping IPA uses MaxQuality / MaxResQuality)
    for base_str in ("Fort.Mobile.120FPS.MaxQuality", "Fort.Mobile.120FPS.MaxResQuality"):
        raw = base_str.encode("utf-16-le")
        patched_raw = (base_str[:-1] + "z").encode("utf-16-le")
        pos = data.find(raw + b"\x00\x00", text_end)
        if pos >= 0:
            data[pos : pos + len(raw)] = patched_raw
            print(f"[ok]   {pos:#010x}: {base_str} -> {base_str[:-1]}z")
        else:
            pos_z = data.find(patched_raw + b"\x00\x00", text_end)
            if pos_z >= 0:
                print(f"[skip] {pos_z:#010x}: CVar already renamed ({base_str[:-1]}z)")


def inject_dylibs(data: bytearray):
    info = parse_macho(data)
    existing = get_existing_dylibs(data, info["cmds"])
    to_add = [d for d in DYLIBS_TO_INJECT if d not in existing]
    for d in DYLIBS_TO_INJECT:
        if d in existing:
            print(f"[skip] LC_LOAD_DYLIB already present: {d}")
    if not to_add:
        return

    new_cmds = b"".join(build_load_dylib_cmd(d) for d in to_add)
    cmd_end = 32 + info["sizeofcmds"]
    if cmd_end + len(new_cmds) > info["first_sect_off"]:
        raise RuntimeError(
            f"Not enough Mach-O header slack: need {len(new_cmds)} bytes, have {info['first_sect_off'] - cmd_end}"
        )
    if any(b != 0 for b in data[cmd_end : cmd_end + len(new_cmds)]):
        raise RuntimeError(f"Non-zero bytes in Mach-O header slack at {cmd_end:#x}")

    data[cmd_end : cmd_end + len(new_cmds)] = new_cmds
    struct.pack_into("<II", data, 16, info["ncmds"] + len(to_add), info["sizeofcmds"] + len(new_cmds))
    for d in to_add:
        print(f"[ok]   injected LC_LOAD_DYLIB: {d}")


def main():
    parser = argparse.ArgumentParser(description="Universally patch Fortnite iOS binary for macOS.")
    parser.add_argument("app_path", help="Path to FortniteClient-IOS-Shipping.app")
    parser.add_argument(
        "--keep-update-fix",
        action="store_true",
        help="Keep Frameworks/FnMacUpdateFix*.dylib (removed by default)",
    )
    args = parser.parse_args()

    app_path = os.path.abspath(args.app_path)
    bin_path = os.path.join(app_path, "FortniteClient-IOS-Shipping")
    if not os.path.isfile(bin_path):
        print(f"error: executable not found at {bin_path}", file=sys.stderr)
        sys.exit(1)

    with open(bin_path, "rb") as f:
        probe = bytearray(f.read(32768))
    info = parse_macho(probe)
    if any(cmd == LC_CODE_SIGNATURE for _, cmd, _, _ in info["cmds"]):
        print("Removing existing code signature before patching Mach-O header...")
        subprocess.run(["codesign", "--remove-signature", bin_path], check=True)

    with open(bin_path, "rb") as f:
        data = bytearray(f.read())

    apply_dynamic_patches(data)
    inject_dylibs(data)

    with open(bin_path, "wb") as f:
        f.write(data)
    print("Patched binary successfully.")

    if not args.keep_update_fix:
        for p in glob.glob(os.path.join(app_path, "Frameworks", "FnMacUpdateFix*.dylib")):
            os.remove(p)
            print(f"[ok]   removed {os.path.basename(p)}")


if __name__ == "__main__":
    main()
