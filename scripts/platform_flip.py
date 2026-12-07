#!/usr/bin/env python3
"""Flip every Mach-O LC_BUILD_VERSION in an app bundle from iOS (platform 2)
to Mac Catalyst (platform 6), including every slice of FAT binaries.

Usage: platform_flip.py /path/to/FortniteClient-IOS-Shipping.app [--check]
"""
import os
import struct
import sys

LC_BUILD_VERSION = 0x32
PLATFORM_IOS = 2
PLATFORM_MACABI = 6
MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA


def flip_thin(data, base=0):
    if len(data) < base + 32:
        return 0, 0
    magic, = struct.unpack_from('<I', data, base)
    if magic != MH_MAGIC_64:
        return 0, 0
    ncmds, = struct.unpack_from('<I', data, base + 16)
    off = base + 32
    flipped = already = 0
    for _ in range(ncmds):
        if off + 8 > len(data):
            break
        cmd, cmdsize = struct.unpack_from('<II', data, off)
        if cmdsize < 8 or off + cmdsize > len(data):
            break
        if cmd == LC_BUILD_VERSION and cmdsize >= 24:
            platform, = struct.unpack_from('<I', data, off + 8)
            if platform == PLATFORM_IOS:
                struct.pack_into('<I', data, off + 8, PLATFORM_MACABI)
                flipped += 1
            elif platform == PLATFORM_MACABI:
                already += 1
        off += cmdsize
    return flipped, already


def flip_file(path, check=False):
    with open(path, 'rb') as f:
        original = f.read()
    if len(original) < 4:
        return None
    data = bytearray(original)
    magic_be, = struct.unpack_from('>I', original, 0)
    flipped = already = 0

    if magic_be == FAT_MAGIC:
        nfat, = struct.unpack_from('>I', original, 4)
        for i in range(nfat):
            rec = 8 + i * 20
            if rec + 20 > len(original):
                break
            _cputype, _subtype, slice_off, slice_size, _align = struct.unpack_from('>IIIII', original, rec)
            if slice_off + slice_size <= len(original):
                f, a = flip_thin(data, slice_off)
                flipped += f
                already += a
    elif magic_be in (FAT_CIGAM,):
        # Fortnite's FAT dylibs are normal FAT_MAGIC, but handle reverse-endian
        # headers defensively.
        nfat, = struct.unpack_from('<I', original, 4)
        for i in range(nfat):
            rec = 8 + i * 20
            if rec + 20 > len(original):
                break
            _cputype, _subtype, slice_off, slice_size, _align = struct.unpack_from('<IIIII', original, rec)
            if slice_off + slice_size <= len(original):
                f, a = flip_thin(data, slice_off)
                flipped += f
                already += a
    else:
        flipped, already = flip_thin(data, 0)
        if flipped == 0 and already == 0:
            return None

    if flipped and not check:
        with open(path, 'wb') as f:
            f.write(data)
    return flipped, already


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    root = sys.argv[1]
    check = '--check' in sys.argv[2:]
    files = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in {'.git', '__pycache__'}]
        for name in filenames:
            if name.startswith('.'):
                continue
            path = os.path.join(dirpath, name)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            files.append(path)

    machos = flipped_files = already_files = total_flips = total_already = 0
    for path in files:
        try:
            result = flip_file(path, check)
        except (OSError, struct.error):
            result = None
        if result is None:
            continue
        machos += 1
        flips, already = result
        total_flips += flips
        total_already += already
        if flips:
            flipped_files += 1
        if already:
            already_files += 1

    mode = 'checked' if check else 'patched'
    print(f'{mode}: {machos} Mach-O files, {total_flips} build-version commands flipped, {total_already} already Catalyst')
    if check and total_flips:
        print('ERROR: iOS platform tags remain', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
