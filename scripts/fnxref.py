#!/usr/bin/env python3
"""Find string xrefs in the Fortnite Mach-O binary (arm64, thin).

Usage: fnxref.py BINARY [--wide] STRING [STRING...]

For each probe string, prints file offsets where it occurs (narrow and/or
UTF-16LE per --wide, default both) and every ADRP+ADD xref in __text that
references it. This is the tool that located all 44.00 patch sites in
docs/PATCHES.md; use it to re-derive them after any Epic update.

Assumes vaddr = fileoff + 0x100000000 (true for every Fortnite iOS build
seen so far — verify with `otool -l` if results look wrong).
"""
import sys
import numpy as np

def main():
    args = sys.argv[1:]
    if len(args) < 2:
        sys.exit(__doc__)
    path = args[0]
    wide_only = '--wide' in args
    probes = [a for a in args[1:] if a != '--wide']
    data = open(path, 'rb').read()
    BASE = 0x100000000

    # __text from the first LC_SEGMENT_64 whose segname is __TEXT:
    # cheap heuristic validated on 43.x/44.00 — text starts at 0x4000 and
    # is the longest executable range; documented sizes in PATCHES.md.
    # For robustness parse the mach-o header minimally.
    import struct
    magic, = struct.unpack('<I', data[:4])
    if magic != 0xFEEDFACF:
        sys.exit('not a thin 64-bit Mach-O (FAT? extract the arm64 slice first)')
    ncmds, = struct.unpack('<I', data[16:20])
    off = 32
    text_off = text_size = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack('<II', data[off:off+8])
        if cmd == 0x19:  # LC_SEGMENT_64
            segname = data[off+8:off+24].rstrip(b'\x00')
            if segname == b'__TEXT':
                nsects, = struct.unpack('<I', data[off+64:off+68])
                soff = off + 72
                for _s in range(nsects):
                    sname = data[soff:soff+16].rstrip(b'\x00')
                    if sname == b'__text':
                        _size, = struct.unpack('<Q', data[soff+32:soff+40])
                        text_size = _size
                        text_off, = struct.unpack('<I', data[soff+48:soff+52])
                        break
            if text_off is not None:
                break
        off += cmdsize
    if text_off is None:
        sys.exit('__text not found')

    text = np.frombuffer(data[text_off:text_off+text_size], dtype='<u4')
    ins = text
    is_adrp = (ins & 0x9f000000) == 0x90000000
    idx = np.nonzero(is_adrp)[0]
    immlo = ((ins[idx] >> 29) & 3).astype(np.int64)
    immhi = ((ins[idx] >> 5) & 0x7ffff).astype(np.int64)
    imm = (immhi << 2) | immlo
    imm = np.where(imm & (1 << 20), imm - (1 << 21), imm)
    pc_page = ((BASE + text_off + idx * 4) >> 12).astype(np.int64)
    adrp_page = pc_page + imm

    def xrefs(strfoff):
        tv = strfoff + BASE
        page_t, lo = tv >> 12, tv & 0xfff
        hit = idx[adrp_page == page_t]
        out = []
        for h in hit:
            if h + 1 >= len(text):
                continue
            add = int(text[h+1])
            if (add & 0xff000000) != 0x91000000:
                continue
            if (add & 31) != (int(ins[h]) & 31):
                continue
            imm12, shift = (add >> 10) & 0xfff, (add >> 22) & 3
            if shift == 0 and imm12 == lo:
                out.append(text_off + int(h) * 4)
        return out

    for probe in probes:
        encs = [] if wide_only else [('narrow', probe.encode())]
        encs.append(('wide', probe.encode('utf-16-le')))
        for label, needle in encs:
            pos = data.find(needle)
            if pos < 0:
                print(f'{probe!r} ({label}): not found')
                continue
            xs = xrefs(pos)
            print(f'{probe!r} ({label}): string at {hex(pos)}, '
                  f'{len(xs)} xrefs: {[hex(x) for x in xs]}')

if __name__ == '__main__':
    main()
