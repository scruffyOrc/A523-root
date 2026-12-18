# eMMC Partition Map and Boot Area Layout

> This document describes the upstream KT1016. For the observed Jeazans A10 Pro GPT, see [the A10 Pro partition map](jeazans-a10-pro.md#2-enter-fel-and-make-backups). Always read the actual device's GPT before writing.

## eMMC Physical Structure

The eMMC on the KT1016 (Longsys/FORESEE SCA64G, 64 GB) has four distinct areas:

```
+---------------------------+
| User Data Area (64 GB)    |  <-- GPT partitions, boot area, Secure Storage
|                           |
+---------------------------+
| Boot Partition 1 (4 MB)   |  <-- Empty on this device (PARTITION_CONFIG=0x00)
+---------------------------+
| Boot Partition 2 (4 MB)   |  <-- Empty on this device
+---------------------------+
| RPMB (4 MB)               |  <-- Virgin (write counter=0, no auth key)
+---------------------------+
```

**PARTITION_CONFIG = 0x00** means the BROM reads boot0/TOC0 from the User Data Area (sector 16), not from Boot Partition 1. This is the factory default on this device.

> **WARNING**: EXT_CSD[179] (PARTITION_CONFIG) bits [5:3] (BOOT_PARTITION_ENABLE) and bit [6] (BOOT_ACK) are **non-volatile**. Writing zero to these bits permanently disables eMMC boot mode. Always use read-modify-write when changing PARTITION_ACCESS bits [2:0].

## User Data Area Layout

```
Sector     Byte Offset    Size       Content
------     -----------    ----       -------
0          0x000000       512 B      Protective MBR
1          0x000200       512 B      GPT Header
2-8        0x000400       3.5 KB     GPT Entries (28 partitions)
9-15       0x001200       3.5 KB     Padding (zeros)
16-207     0x002000       96 KB      TOC0/boot0 (signed SPL)
208-463    0x01A000       128 KB     Boot parameters
2016       0xFC000        ---        MBR offset marker
27783+     0xD8E600       ~1.2 MB    TOC1/FIT (U-Boot + BL31 + OP-TEE + DTB, RSA-signed)
12288      0x600000       128 KB     Secure Storage (bootloader unlock state)
73728+     0x2400000      ---        First GPT partition (bootloader_a)

...GPT partitions continue...
```

## GPT Partition Table (28 partitions)

| # | Name | First LBA | Last LBA | Size | Description |
|---|------|-----------|----------|------|-------------|
| 1 | bootloader_a | 73728 | 90111 | 8 MB | FAT16, boot logos |
| 2 | bootloader_b | 90112 | 106495 | 8 MB | Backup bootloader |
| 3 | env_a | 204800 | 205311 | 256 KB | U-Boot environment variables |
| 4 | env_b | 205312 | 205823 | 256 KB | Backup env |
| 5 | boot_a | 221184 | 286719 | 32 MB | Boot image |
| 6 | boot_b | 286720 | 352255 | 32 MB | Backup boot |
| 7 | vendor_boot_a | 352256 | 417791 | 32 MB | Vendor boot |
| 8 | vendor_boot_b | 417792 | 483327 | 32 MB | Backup vendor boot |
| 9 | init_boot_a | 483328 | 499711 | 8 MB | Init boot (Magisk target) |
| 10 | init_boot_b | 499712 | 516095 | 8 MB | Backup init boot |
| 11 | vbmeta_a | 516096 | 516159 | 32 KB | AVB metadata |
| 12 | vbmeta_b | 516160 | 516223 | 32 KB | Backup AVB metadata |
| 13 | vbmeta_system_a | 516224 | 516287 | 32 KB | System AVB |
| 14 | vbmeta_system_b | 516288 | 516351 | 32 KB | Backup system AVB |
| 15 | vbmeta_vendor_a | 516352 | 516415 | 32 KB | Vendor AVB |
| 16 | vbmeta_vendor_b | 516416 | 516479 | 32 KB | Backup vendor AVB |
| 17 | frp | 516480 | 517503 | 512 KB | Factory Reset Protection |
| 18 | empty | 517504 | 517535 | 16 KB | Empty |
| 19 | dto_a | 517536 | 521631 | 2 MB | Device tree overlay |
| 20 | dto_b | 521632 | 525727 | 2 MB | Backup dto |
| 21 | media_data | 525728 | 557055 | 15.3 MB | Media data |
| 22 | Reserve0 | 557056 | 589823 | 16 MB | Reserved |
| 23 | metadata | 589824 | 622591 | 16 MB | Metadata |
| 24 | private | 622592 | 638975 | 8 MB | Private data |
| 25 | dtbo_a | 638976 | 647167 | 4 MB | DTBO |
| 26 | dtbo_b | 647168 | 655359 | 4 MB | Backup DTBO |
| 27 | super | 655360 | 114655231 | 54.4 GB | Dynamic partitions (system, vendor, product) |
| 28 | userdata | 114655232 | 122126302 | 3.6 GB | User data |

## Boot Area Detail

```
                    User Data Area (pre-GPT region)
+--------+--------+--------+-------+--------+----------+---------+
| MBR    | GPT    | GPT    | Pad   | TOC0   | Boot     | ...     |
| Sector | Header | Entries|       | boot0  | params   |         |
| 0      | 1      | 2-8    | 9-15  | 16-207 | 208-463  | ...     |
+--------+--------+--------+-------+--------+----------+---------+
                                   |        |
                                   |        +-- Boot parameters
                                   |            (frequencies, DRAM config)
                                   |
                                   +-- TOC0 = signed SPL (96 KB)
                                       Contains DRAM init code
                                       BROM loads this first

                    TOC1/FIT (at sector ~27783)
+--------+--------+--------+--------+
| FIT    | BL31   | OP-TEE | U-Boot |
| header | (ATF)  |        | (SCP)  |
+--------+--------+--------+--------+
         |                 |
         | RSA certificate | per-item
         | verification    | signatures
```

## Key Offsets for Root Procedure

| What | Sector | Byte Offset | Size |
|------|--------|-------------|------|
| Secure Storage | 12288 | 0x600000 | 128 KB |
| init_boot_a | 483328 | 0x3B000000 | 8 MB |
| init_boot_b | 499712 | 0x3D000000 | 8 MB |
| vbmeta_a | 516096 | 0x3F000000 | 32 KB |
| env_a | 204800 | 0x19000000 | 256 KB |

## Critical Notes

1. **env_a is critical for boot.** Contains `force_normal_boot=1`, `slot_suffix=_a`, `bootcmd=run setargs_nand boot_normal`. If its CRC (first 4 bytes) is 0x00000000 or the partition is zeroed, the bootloader silently hangs at the splash screen.

2. **TOC0 position varies between devices.** On this device it is at sector 16, but other 863C boards have been observed with TOC0 at sector 48. The boot parameter and TOC1 offsets are calculated relative to the TOC0 position.

3. **Secure Storage is NOT in a GPT partition.** It occupies a raw region between the boot area and the first GPT partition. The `emmc-tool.sh` script accesses it via direct sector read/write.

4. **vbmeta flags must stay at 0x00.** Flashing vbmeta with `--flags 0x02` (disable verification) causes an immediate boot halt on this Allwinner bootloader. Keep the original vbmeta and rely on the Secure Storage unlock for warn-and-continue boot.
