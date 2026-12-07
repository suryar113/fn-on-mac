#!/usr/bin/env python3
"""Apply the verified Fortnite 44.00 Tweaked-IPA patch set.

Usage: patch_44.py /path/to/FortniteClient-IOS-Shipping [--check]

Offsets are file offsets in the thin arm64 executable. Every entry is checked
before writing; already-patched bytes are accepted so the script is idempotent.
"""
import os
import shutil
import sys

# offset, original, patched, description
PATCHES = [
    (0xb02b43c, bytes.fromhex('e0030037'), bytes.fromhex('1f000014'), 'device-viability TBNZ -> unconditional pass branch'),
    (0xbf919a8, bytes.fromhex('70d300b0'), bytes.fromhex('c0035fd6'), '__Exit import stub -> RET'),
    (0xbf92914, bytes.fromhex('70d30090'), bytes.fromhex('c0035fd6'), '_exit import stub -> RET'),
    # 44.00 Tweaked-specific completion-gate correction. Do not patch 0x8883f70:
    # in this variant that path is already movz w20,#1.
    (0x8883f54, bytes.fromhex('14008052'), bytes.fromhex('34008052'), 'null-response download completion bWasSuccess=1'),
    (0xaf92870, bytes.fromhex('000140b9'), bytes.fromhex('00008052'), 'Fort.pippen.Enabled read -> 0 (BuildPatchServices fallback)'),
    (0xd52abae, bytes.fromhex('79'), bytes.fromhex('78'), 'rename Fort.Mobile.120FPS.MaxQuality final y->x'),
    (0xd52ace4, bytes.fromhex('79'), bytes.fromhex('78'), 'rename Fort.Mobile.120FPS.MaxResQuality final y->x'),
    # Texture/memory quality endgame patches.
    (0x20f1dec, bytes.fromhex('01088252'), bytes.fromhex('01088052'), 'clear r.Streaming.PoolSize cheat flag'),
    (0x20f1d08, bytes.fromhex('01088252'), bytes.fromhex('01088052'), 'clear r.Streaming.Boost cheat flag'),
    (0x8f742d8, bytes.fromhex('21f01d91'), bytes.fromhex('21001d91'), 'frontend pool read merged to ingame cvar (site 1)'),
    (0x9718c04, bytes.fromhex('21f01d91'), bytes.fromhex('21001d91'), 'frontend pool read merged to ingame cvar (site 2)'),
    (0x97190a4, bytes.fromhex('21f01d91'), bytes.fromhex('21001d91'), 'frontend pool read merged to ingame cvar (site 3)'),
    (0x9718c1c, bytes.fromhex('20020054'), bytes.fromhex('1f2003d5'), 'frontend pool write always fires'),
    (0x9718c24, bytes.fromhex('4147a596'), bytes.fromhex('00008252'), 'frontend pool write constant 4096'),
]


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    path = sys.argv[1]
    check = '--check' in sys.argv[2:]
    if not os.path.isfile(path):
        sys.exit(f'not a file: {path}')
    with open(path, 'rb') as f:
        data = bytearray(f.read())

    errors = []
    todo = already = 0
    for off, old, new, desc in PATCHES:
        got = bytes(data[off:off + len(new)])
        if len(old) != len(new):
            raise AssertionError('bad table entry')
        if got == new:
            already += 1
            print(f'ALREADY {off:#x}  {desc}')
        elif check:
            errors.append(f'{off:#x}: expected {old.hex()} or {new.hex()}, found {got.hex()} ({desc})')
        elif got == old:
            data[off:off + len(new)] = new
            todo += 1
            print(f'PATCH   {off:#x}  {desc}')
        else:
            errors.append(f'{off:#x}: expected {old.hex()}, found {got.hex()} ({desc})')

    if errors:
        print('\nPatch verification failed:', file=sys.stderr)
        for err in errors:
            print('  ' + err, file=sys.stderr)
        print('This script is for the 44.00 Tweaked IPA variant. Re-derive offsets with docs/PATCHES.md instead of guessing.', file=sys.stderr)
        return 1

    if check:
        print(f'check OK: {already}/{len(PATCHES)} patch sites already patched')
        return 0

    if todo:
        backup = path + '.bak-before-44-friendsetup'
        if not os.path.exists(backup):
            shutil.copy2(path, backup)
            print('backup:', backup)
        with open(path, 'wb') as f:
            f.write(data)
        print(f'wrote {todo} patches')
    else:
        print('nothing to write')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
