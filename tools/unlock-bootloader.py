#!/usr/bin/env python3
"""
unlock-bootloader.py -- Patch Allwinner Secure Storage to add bootloader unlock flags.

Copyright (c) 2026 Contributors
SPDX-License-Identifier: MIT

On Allwinner A523/T527, the bootloader unlock state is stored in a proprietary
"Secure Storage" area on the eMMC (starting at sector 12288), NOT in the
standard Android misc partition. `fastboot flashing unlock` is a no-op.

This tool reads the Secure Storage binary, adds the required unlock entries
(`fastboot_status_flag` and `device_unlock`), recalculates CRCs, and writes
the patched image back.

Secure Storage format:
  - First 4096 bytes: Map (index of item names + sizes)
  - Next 4096 bytes: Map backup (exact copy)
  - Then pairs of (item, item_backup), each 4096 bytes
  - Each item: 100-byte header + 3072-byte payload + padding + CRC at offset 3172
  - Map: entries as "name:size\\0", magic at offset 4088, CRC at offset 4092

Usage:
    python3 unlock-bootloader.py dump <ss_file>
    python3 unlock-bootloader.py patch <ss_input> <ss_output>
    python3 unlock-bootloader.py verify <ss_file>
"""
import struct, binascii, sys

MAGIC = 0x17253948
ITEM_SIZE = 4096
MAP_SIZE = 4096
SS_TOTAL = 131072
# Item CRC at offset 3172 covers bytes 0-3171 (header 100 + payload 3072)
ITEM_CRC_OFF = 3172
# Map CRC at offset 4092 covers bytes 0-4091, magic at 4088
MAP_MAGIC_OFF = 4088
MAP_CRC_OFF = 4092

def crc32(data):
    """Calculate CRC32 matching Allwinner's Secure Storage format."""
    return binascii.crc32(data) & 0xFFFFFFFF

def parse_map(data):
    """Parse the Secure Storage map block, returning entries and CRC status."""
    entries, pos = [], 0
    while pos < MAP_MAGIC_OFF:
        end = data.index(b'\x00', pos) if b'\x00' in data[pos:MAP_MAGIC_OFF] else MAP_MAGIC_OFF
        entry = data[pos:end].decode('ascii', errors='replace')
        if not entry: break
        if ':' in entry:
            name, size = entry.split(':', 1)
            entries.append((name, int(size)))
        pos = end + 1
    magic = struct.unpack('<I', data[MAP_MAGIC_OFF:MAP_MAGIC_OFF+4])[0]
    stored = struct.unpack('<I', data[MAP_CRC_OFF:MAP_CRC_OFF+4])[0]
    return entries, magic, stored, crc32(data[0:MAP_CRC_OFF])

def parse_item(data):
    """Parse a single Secure Storage item, returning its fields and CRC status."""
    actual_len = struct.unpack('<I', data[96:100])[0]
    stored = struct.unpack('<I', data[ITEM_CRC_OFF:ITEM_CRC_OFF+4])[0]
    computed = crc32(data[0:ITEM_CRC_OFF])
    return {
        'magic': struct.unpack('<I', data[0:4])[0],
        'id': struct.unpack('<i', data[4:8])[0],
        'name': data[8:72].rstrip(b'\x00').decode('ascii', errors='replace'),
        're_encrypt': struct.unpack('<I', data[72:76])[0],
        'version': struct.unpack('<I', data[76:80])[0],
        'actual_len': actual_len,
        'payload': data[100:100 + min(actual_len, 3072)],
        'stored_crc': stored, 'computed_crc': computed,
        'crc_ok': stored == computed,
    }

def build_item(name, payload_bytes, item_id=0):
    """Build a new Secure Storage item with correct CRC."""
    item = bytearray(ITEM_SIZE)
    struct.pack_into('<I', item, 0, MAGIC)
    struct.pack_into('<i', item, 4, item_id)
    nb = name.encode('ascii')[:63]
    item[8:8+len(nb)] = nb
    struct.pack_into('<I', item, 76, 1)  # version=1
    struct.pack_into('<I', item, 96, len(payload_bytes))
    item[100:100+len(payload_bytes)] = payload_bytes
    struct.pack_into('<I', item, ITEM_CRC_OFF, crc32(bytes(item[0:ITEM_CRC_OFF])))
    return bytes(item)

def build_map(entries):
    """Build a new Secure Storage map block with correct CRC."""
    m = bytearray(MAP_SIZE)
    pos = 0
    for name, size in entries:
        e = f"{name}:{size}".encode('ascii')
        m[pos:pos+len(e)] = e; pos += len(e)
        m[pos] = 0; pos += 1
    struct.pack_into('<I', m, MAP_MAGIC_OFF, MAGIC)
    struct.pack_into('<I', m, MAP_CRC_OFF, crc32(bytes(m[0:MAP_CRC_OFF])))
    return bytes(m)

def cmd_dump(f):
    """Dump Secure Storage contents showing all items and their status."""
    with open(f, 'rb') as fh: ss = fh.read()
    entries, magic, stored, computed = parse_map(ss[0:MAP_SIZE])
    print(f"File: {f} ({len(ss)} bytes)")
    print(f"Map: magic=0x{magic:08X} CRC {'OK' if stored==computed else 'FAIL'}")
    for i, (name, _) in enumerate(entries):
        off = MAP_SIZE*2 + i*ITEM_SIZE*2
        if off+ITEM_SIZE > len(ss): print(f"  [{i:2d}] {name:25s} TRUNCATED"); continue
        it = parse_item(ss[off:off+ITEM_SIZE])
        enc = "TZ-enc" if it['re_encrypt']==0x86734716 else "plain"
        pv = ""
        if it['actual_len'] <= 64 and it['re_encrypt'] == 0:
            try:
                payload_text = it["payload"].rstrip(b"\x00").decode("ascii")
                pv = f' = "{payload_text}"'
            except: pass
        print(f"  [{i:2d}] {name:25s} {it['actual_len']:5d}B {enc:6s} {'CRC OK' if it['crc_ok'] else 'CRC FAIL'}{pv}")
    print(f"\nBootloader: {'UNLOCKED' if any(n=='fastboot_status_flag' for n,_ in entries) else 'LOCKED'}")

def cmd_patch(inp, out):
    """Add bootloader unlock flags to Secure Storage and write patched output."""
    with open(inp, 'rb') as f: ss = bytearray(f.read())
    if len(ss) < SS_TOTAL: ss.extend(b'\x00'*(SS_TOTAL-len(ss)))
    entries, magic, _, _ = parse_map(ss[0:MAP_SIZE])
    if magic != MAGIC: print(f"ERROR: Invalid map"); sys.exit(1)
    existing = [n for n,_ in entries]
    for fn, fv in [('fastboot_status_flag',b'unlocked'),('device_unlock',b'unlock')]:
        if fn in existing: print(f"Already has {fn}"); continue
        item = build_item(fn, fv)
        idx = len(entries)
        off = MAP_SIZE*2 + idx*ITEM_SIZE*2
        if off+ITEM_SIZE*2 > SS_TOTAL: print(f"ERROR: No space"); sys.exit(1)
        ss[off:off+ITEM_SIZE] = item
        ss[off+ITEM_SIZE:off+ITEM_SIZE*2] = item
        entries.append((fn, ITEM_SIZE-100))
        print(f"ADDED: {fn} = '{fv.decode()}' at item {idx}")
    nm = build_map(entries)
    ss[0:MAP_SIZE] = nm; ss[MAP_SIZE:MAP_SIZE*2] = nm
    with open(out, 'wb') as f: f.write(bytes(ss))
    print(f"\nPATCH COMPLETE: {out} ({len(entries)} items)")
    print(f"Flash: ./emmc-tool.sh write 12288 {out}")

def cmd_verify(f):
    """Verify Secure Storage integrity: map CRC, item CRCs, backup consistency, unlock flags."""
    with open(f, 'rb') as fh: ss = fh.read()
    entries, magic, stored, computed = parse_map(ss[0:MAP_SIZE])
    e = 0
    if magic != MAGIC: print("FAIL: Map magic"); e += 1
    if stored != computed: print("FAIL: Map CRC"); e += 1
    if ss[0:MAP_SIZE] != ss[MAP_SIZE:MAP_SIZE*2]: print("FAIL: Map backup"); e += 1
    for i, (name,_) in enumerate(entries):
        off = MAP_SIZE*2 + i*ITEM_SIZE*2
        if off+ITEM_SIZE > len(ss): e += 1; continue
        it = parse_item(ss[off:off+ITEM_SIZE])
        if it['magic'] != MAGIC: print(f"FAIL: Item {i} ({name}) magic"); e += 1
        if not it['crc_ok']: print(f"FAIL: Item {i} ({name}) CRC"); e += 1
        if ss[off:off+ITEM_SIZE] != ss[off+ITEM_SIZE:off+ITEM_SIZE*2]:
            print(f"FAIL: Item {i} ({name}) backup"); e += 1
    if not any(n=='fastboot_status_flag' for n,_ in entries): print("FAIL: No unlock flag"); e += 1
    if not any(n=='device_unlock' for n,_ in entries): print("FAIL: No device_unlock"); e += 1
    if e == 0: print(f"PASS: {len(entries)} items, all valid, unlock flags present")
    else: print(f"\n{e} error(s)")
    return e

if __name__ == '__main__':
    if len(sys.argv) < 2: print(__doc__); sys.exit(1)
    c = sys.argv[1]
    if c=='dump' and len(sys.argv)==3: cmd_dump(sys.argv[2])
    elif c=='patch' and len(sys.argv)==4: cmd_patch(sys.argv[2], sys.argv[3])
    elif c=='verify' and len(sys.argv)==3: sys.exit(cmd_verify(sys.argv[2]))
    else: print(__doc__); sys.exit(1)
