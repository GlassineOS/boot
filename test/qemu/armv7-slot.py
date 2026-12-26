#!/usr/bin/env python3
"""The bootloader's stand-in of test/qemu/armv7.sh: DISK SLOT KERNEL RAMDISK CMDLINE
takes the Android boot image (header v0) in MBR partition SLOT apart; refuses a
command line over the device's limits."""
import struct, sys

disk, slot, kernel, ramdisk, cmdline = sys.argv[1:]
with open(disk, 'rb') as f:
    mbr = f.read(512)
    start, count = struct.unpack_from('<II', mbr, 446 + 16 * (int(slot) - 1) + 8)
    f.seek(start * 512)
    img = f.read(count * 512)
if img[:8] != b'ANDROID!':
    sys.exit(f'slot {slot} holds no boot image')
ksize, rsize, page = (struct.unpack_from('<I', img, o)[0] for o in (8, 16, 36))
cmd = img[64:576].split(b'\0')[0]
if len(cmd) >= 150 or len(cmd.split()) > 12 or any(c in cmd for c in b';$"\'\\'):
    sys.exit(f'command line the bootloader cannot take: {cmd!r}')
at = page
for path, size in ((kernel, ksize), (ramdisk, rsize)):
    open(path, 'wb').write(img[at:at + size])
    at += -(-size // page) * page
open(cmdline, 'wb').write(cmd)
