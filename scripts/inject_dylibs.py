#!/usr/bin/env python3
"""Inject missing LC_LOAD_WEAK_DYLIB commands into the Fortnite executable.

Usage: inject_dylibs.py /path/to/FortniteClient-IOS-Shipping [--check] \
  @rpath/FnViabilityFix.dylib @rpath/FnKBMBridge.dylib ...

Existing entries are skipped, so the script is idempotent. Commands are appended
into Mach-O header slack; no section content is moved.
"""
import os
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_SEGMENT_64 = 0x19


def align8(n):
    return (n + 7) & ~7


def command_for(name):
    raw = name.encode('utf-8') + b'\0'
    size = align8(24 + len(raw))
    cmd = struct.pack('<IIIIII', LC_LOAD_WEAK_DYLIB, size, 24, 0, 0, 0)
    return cmd + raw + b'\0' * (size - 24 - len(raw)), size


def parse(path):
    data = bytearray(open(path, 'rb').read())
    magic, = struct.unpack_from('<I', data, 0)
    if magic != MH_MAGIC_64:
        raise ValueError('main executable must be a thin arm64 Mach-O, not FAT')
    ncmds, sizeofcmds = struct.unpack_from('<II', data, 16)
    end = 32 + sizeofcmds
    off = 32
    names = set()
    first_section = 0x4000
    section_offsets = []
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from('<II', data, off)
        if cmd in (0x0c, 0x18, 0x80000018, 0x8000001c):
            nameoff, = struct.unpack_from('<I', data, off + 8)
            names.add(bytes(data[off + nameoff:off + cmdsize]).split(b'\0')[0].decode('utf-8', 'replace'))
        elif cmd == LC_SEGMENT_64:
            nsects, = struct.unpack_from('<I', data, off + 64)
            soff = off + 72
            for s in range(nsects):
                fileoff, = struct.unpack_from('<I', data, soff + s * 80 + 48)
                if fileoff:
                    section_offsets.append(fileoff)
        off += cmdsize
    if section_offsets:
        first_section = min(section_offsets)
    return data, ncmds, sizeofcmds, end, first_section, names


def main():
    args = sys.argv[1:]
    if len(args) < 2:
        sys.exit(__doc__)
    path = args[0]
    check = '--check' in args
    wanted = [a for a in args[1:] if a != '--check']
    if not wanted:
        sys.exit('no dylib names supplied')
    data, ncmds, sizeofcmds, end, first_section, existing = parse(path)
    missing = [n for n in wanted if n not in existing]
    print('existing:', ', '.join(sorted(n for n in wanted if n in existing)) or '(none)')
    print('missing:', ', '.join(missing) or '(none)')
    if check:
        return 1 if missing else 0
    if not missing:
        print('nothing to inject')
        return 0

    additions = []
    total = 0
    for name in missing:
        blob, size = command_for(name)
        additions.append((name, blob))
        total += size
    if end + total > first_section:
        print(f'ERROR: need {total} bytes of header slack at {end:#x}, but first section starts at {first_section:#x}', file=sys.stderr)
        return 1

    backup = path + '.bak-before-dylib-injection'
    if not os.path.exists(backup):
        import shutil
        shutil.copy2(path, backup)
        print('backup:', backup)

    pos = end
    for name, blob in additions:
        data[pos:pos + len(blob)] = blob
        print(f'injected {name} at {pos:#x}')
        pos += len(blob)
    struct.pack_into('<I', data, 16, ncmds + len(additions))
    struct.pack_into('<I', data, 20, sizeofcmds + total)
    with open(path, 'wb') as f:
        f.write(data)
    print(f'ncmds {ncmds}->{ncmds + len(additions)}, sizeofcmds {sizeofcmds:#x}->{sizeofcmds + total:#x}')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, struct.error, ValueError) as e:
        sys.exit(f'error: {e}')
