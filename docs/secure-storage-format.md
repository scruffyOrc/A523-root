# Allwinner Secure Storage Binary Format

Original research. This format is used on Allwinner A523/T527 (and likely other modern Allwinner SoCs) to store bootloader unlock state, DRM keys, and device-specific credentials in a dedicated region of the eMMC.

## Overview

Secure Storage occupies 128 KB (256 sectors) starting at eMMC sector 12288 (byte offset 0x600000). It contains a map block followed by up to 32 items, each with a primary and backup copy.

**This is where Allwinner stores bootloader unlock state.** Unlike Qualcomm/MediaTek devices that use `fastboot flashing unlock` and the misc partition, Allwinner devices require directly patching this binary structure to unlock the bootloader.

## Layout

```
Offset    Size     Content
------    ----     -------
0x00000   4096     Map (primary)
0x01000   4096     Map (backup, exact copy of primary)
0x02000   4096     Item 0 (primary)
0x03000   4096     Item 0 (backup)
0x04000   4096     Item 1 (primary)
0x05000   4096     Item 1 (backup)
...       ...      ...
0x1E000   4096     Item 14 (primary)
0x1F000   4096     Item 14 (backup)
0x20000   ---      End (128 KB total)
```

Maximum capacity: 15 items (limited by the 128 KB total size with primary+backup copies).

## Map Block (4096 bytes)

The map is an index of all items stored in Secure Storage.

```
Offset    Size     Field
------    ----     -----
0x000     4088     Entry list (null-terminated ASCII strings)
0xFF8     4        Magic: 0x17253948
0xFFC     4        CRC32 of bytes [0x000..0xFFB]
```

### Entry List Format

Each entry is an ASCII string in the format `name:size`, followed by a null byte. Entries are packed sequentially with no padding.

Example (hexdump):
```
6b 52 6b 70 43 73 72 3a 33 39 39 36 00    "kRkpCsr:3996\0"
65 63 5f 6b 65 79 3a 33 39 39 36 00       "ec_key:3996\0"
...
```

The `size` field is always `3996` (ITEM_SIZE - header size = 4096 - 100), representing the maximum payload capacity.

### Map CRC

CRC32 is calculated over bytes [0..4091] (everything before the CRC field itself). Uses standard CRC32 (same as zlib/binascii.crc32).

### Map Backup

Bytes [0x1000..0x1FFF] must be an exact copy of [0x0000..0x0FFF]. The bootloader verifies both copies match.

## Item Block (4096 bytes)

Each item has a 100-byte header followed by the payload.

```
Offset    Size     Field
------    ----     -----
0x000     4        Magic: 0x17253948
0x004     4        Item ID (signed int32, usually sequential)
0x008     64       Name (null-terminated ASCII, max 63 chars)
0x048     4        Re-encrypt flag (0x86734716 = TrustZone-encrypted, 0 = plaintext)
0x04C     4        Version (usually 1)
0x050     16       Reserved (zeros)
0x060     4        Actual payload length (bytes)
0x064     3072     Payload data (padded with zeros)
0xC64     4        CRC32 of bytes [0x000..0xC63]
0xC68     888      Padding (zeros to fill 4096)
```

### Item CRC

CRC32 is calculated over the first 3172 bytes (offset 0x000 through 0xC63). This covers the header (100 bytes) plus the full payload area (3072 bytes).

**Important:** The CRC covers the entire 3072-byte payload area, including zero-padding beyond the actual data length. This means the CRC changes if you modify any byte in the first 3172 bytes, even padding.

### Re-encrypt Flag

- `0x00000000`: Payload is plaintext ASCII (e.g., `fastboot_status_flag`)
- `0x86734716`: Payload was encrypted by TrustZone (e.g., DRM keys like `widevine`, `ec_key`)

TrustZone-encrypted items cannot be decrypted without the OP-TEE secure world. For bootloader unlock purposes, only plaintext items need to be created.

### Item Backup

Like the map, each item has a backup copy immediately following it. Both copies must be identical.

## Known Items

Items found on a factory KT1016 (863C board):

| Index | Name | Encrypted | Description |
|-------|------|-----------|-------------|
| 0 | kRkpCsr | TZ-enc | Remote Key Provisioning CSR |
| 1 | ec_key | TZ-enc | Elliptic curve private key |
| 2 | ec_cert1 | TZ-enc | EC certificate chain (1) |
| 3 | ec_cert2 | TZ-enc | EC certificate chain (2) |
| 4 | ec_cert3 | TZ-enc | EC certificate chain (3) |
| 5 | rsa_key | TZ-enc | RSA private key |
| 6 | rsa_cert1 | TZ-enc | RSA certificate chain (1) |
| 7 | rsa_cert2 | TZ-enc | RSA certificate chain (2) |
| 8 | rsa_cert3 | TZ-enc | RSA certificate chain (3) |
| 9 | widevine | TZ-enc | Widevine DRM keybox |
| 10 | snum | plain | Device serial number |

## Unlock Mechanism

To unlock the bootloader, two plaintext items must be added:

| Name | Payload | Purpose |
|------|---------|---------|
| `fastboot_status_flag` | `unlocked` | Primary unlock flag checked by U-Boot |
| `device_unlock` | `unlock` | Secondary unlock flag |

### How the Bootloader Uses These Flags

During boot, the Allwinner U-Boot fork (2018.07) reads Secure Storage and checks for the `fastboot_status_flag` item. If present and set to `"unlocked"`:

1. AVB verification runs but switches to **warn-and-continue** mode (yellow/orange boot state)
2. A warning splash screen is displayed for 5 seconds ("Your device has been unlocked...")
3. Boot continues normally with the potentially modified init_boot/boot image
4. Magisk in the patched init_boot gains root access

Without these flags, AVB verification failures cause an immediate boot halt ("your device is corrupt").

### Patching Procedure

```bash
# Dump current Secure Storage (256 sectors from sector 12288)
./emmc-tool.sh read 12288 256 secure_storage.bin

# Add unlock flags
python3 unlock-bootloader.py patch secure_storage.bin secure_storage_unlocked.bin

# Verify integrity
python3 unlock-bootloader.py verify secure_storage_unlocked.bin

# Write back
./emmc-tool.sh write 12288 secure_storage_unlocked.bin
```

The `unlock-bootloader.py` tool handles all CRC calculations, backup copies, and format validation automatically.

## Gotchas

1. **CRC offset is 3172, not 4092.** Some online sources incorrectly state the item CRC is at offset 4092 (the map CRC offset). Item CRCs are at 3172.

2. **Backup copies are mandatory.** The bootloader checks that primary and backup are identical. Writing only the primary copy will fail verification.

3. **Do NOT modify TrustZone-encrypted items.** The encryption key is device-specific and stored in the secure world. Corrupting these items may break Widevine DRM and key attestation.

4. **Factory reset behavior is unknown.** It is unclear whether a factory reset or OTA update will rewrite Secure Storage and re-lock the bootloader.
