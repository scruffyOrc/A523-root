# A523-root: First Root Method for Allwinner A523/T527

**A tested root method for selected Allwinner A523 tablets via FEL mode -- no UART or standard fastboot unlock required.**

A bare-metal eMMC driver that runs entirely from 40 KB of SRAM, bypassing TrustZone, signed boot chains, and every other obstacle the A523 puts in your way.

| | |
|---|---|
| **Target SoC** | Allwinner A523 / T527 (sun55iw3p1 "saturn") |
| **Method** | FEL mode -> SRAM eMMC driver -> Secure Storage flags -> Magisk-patched init_boot |
| **Confirmed on** | Jeazans KT1016 (863C_MB_V2.8) and [Jeazans A10 Pro](docs/jeazans-a10-pro.md) (863C_V2.82_A10PRO_20260325), Android 14 |
| **Root** | Magisk 28.1, `uid=0(root)` |
| **GSI migration** | [Jeazans A10 Pro: LineageOS 21 / Android 14, root retained](docs/jeazans-a10-pro-lineage.md) |

[Quick Start](#quick-start) | [Full Procedure](#full-root-procedure) | [Technical Deep Dive](#technical-deep-dive) | [Tools](#tools) | [Compatibility](#compatibility) | [Contributing](#contributing)

---

## Quick Start

**Read the device-specific guide before writing eMMC.** This project writes raw internal storage; an incorrect offset, incompatible image or interrupted write may make your tablet unbootable. Confirm independent FEL recovery and preserve your own stock images first.

- [Jeazans A10 Pro / 863C_V2.82: tested root workflow](docs/jeazans-a10-pro.md)
- [Jeazans A10 Pro: tested Fastbootd and LineageOS GSI migration](docs/jeazans-a10-pro-lineage.md) (after root; destructive, firmware-specific)
- [A10 Pro Bluetooth audio fix after GSI migration](docs/jeazans-a10-pro-lineage.md#bluetooth-audio-fix) (disable system-wide BT HAL if the dock pairs but does not play; verified with TECHO5 Panel)
- [Build a repeatable recovery microSD from source](docs/fel-recovery.md) (the previously referenced TOC0 was not distributed)
- [Windows and Debian WSL2 setup](docs/windows-wsl2.md)

For experienced users, the sequence is:

1. Record the exact firmware and active Android slot. Build the driver: `cd tools && make fel-emmc.bin` (or `make docker`).
2. Enter FEL and verify `xfel version` (A523 family ID `0x00189000` on the A10 Pro), then `emmc-tool.sh info` and `emmc-tool.sh gpt`.
3. Back up your pre-partition boot region, Secure Storage, both init_boot images, environment, and AVB partitions. Verify independent reads and copy the originals off the working disk.
4. Confirm repeatable FEL entry using the recovery SD. Patch your own active-slot init_boot with Magisk and verify the patched file.
5. Patch Secure Storage offline; verify it, write only the validated region, read it back, reboot stock Android, and return to FEL to check persistence.
6. Confirm the current active slot and original init_boot still match the backup. Flash only the patched active-slot init_boot, then read it back and compare.
7. Leave vbmeta unchanged. Remove the recovery card, boot Android and verify `adb shell su -c id`.

The A10 Pro still reported locked/green after the Secure Storage write, but flags persisted and Magisk subsequently provided root. Do not use the Android lock-state properties alone as proof of failure.

---

## Why the A523 Is Hard to Root

The Allwinner A523 is a budget SoC that is surprisingly difficult to root:

- **Locked bootloader with no unlock mechanism.** The tested bootloaders do not expose a working standard fastboot unlock path; the OEM unlocking switch alone is not proof of unlock support.
- **Signed boot chain with per-item RSA certificates.** Patching U-Boot is cryptographically rejected.
- **TrustZone blocks DRAM writes from Non-Secure code.** FEL mode gives Non-Secure SVC (EL1). The SPC at the bus fabric silently drops all DRAM writes.
- **TOC0 SD boot gives Secure SVC, not EL3.** Self-signed TOC0 payloads cannot reconfigure TrustZone.
- **No UART visibility.** Debugging is entirely via register dumps over USB.
- **GKI kernel hardening** (kCFI, SCS) blocks software exploit paths.
- **No firmware images available** publicly for this device.

Five approaches were tried and failed before the working method was found. See [docs/failed-approaches.md](docs/failed-approaches.md) for the full story.

### The Key Insight

Instead of fighting TrustZone or the signed boot chain, the working method bypasses them entirely: **run everything from SRAM, never touch DRAM.**

The A523 BROM maps 40 KB of SRAM. The SMHC2 eMMC controller supports PIO/FIFO mode (no DMA needed). A bare-metal C driver can read and write the entire eMMC from SRAM alone -- no DRAM, no TrustZone, no signed code in the way.

---

## Full Root Procedure

### Prerequisites

- Working FEL access and independently tested recovery (see [FEL recovery](docs/fel-recovery.md)).
- xfel with A523-family support ([source](https://github.com/xboot/xfel)).
- A Linux host, or Windows with [WSL2/USBIPD](docs/windows-wsl2.md).
- Local ARM cross-toolchain or Docker for building the eMMC driver, Python 3, and a reliable USB data cable.
- Magisk 28.1 (the tested version) from [official releases](https://github.com/topjohnwu/Magisk/releases/tag/v28.1).
- Enough space to save device-specific original images on a second disk.

### Step 1: Confirm FEL entry

The original KT1016 procedure uses either an SD recovery image or a hardware power-button sequence. On the A10 Pro, physical-button-only entry was not reliably reproducible; the source-built SD recovery image worked. See the full [SD build and recovery instructions](docs/fel-recovery.md), including how to write the image at sector 16. On a bootable system, adb reboot efex may also work.

### Step 2: Build tools and inventory

    cd tools
    make fel-emmc.bin
    sudo xfel version
    sudo bash emmc-tool.sh info
    sudo bash emmc-tool.sh gpt

Use the actual GPT and storage capacity from your device. Confirm the active Android slot before dumping and patching its init_boot. The following device-specific guides provide the sector layout and commands; do not blindly reuse another model's offsets.

### Step 3: Backup and prepare

Follow [the complete A10 Pro workflow](docs/jeazans-a10-pro.md#2-enter-fel-and-make-backups) for original partition backups, checksums, independent reads and preparing the two modified files. The original KT1016 research is in [partition-map.md](docs/partition-map.md) and [secure-storage-format.md](docs/secure-storage-format.md).

The script adds the Secure Storage items fastboot_status_flag = "unlocked" and device_unlock = "unlock". A stock input may report that these two flags are absent; other checksum or integrity errors are a reason to stop.

### Step 4: Write and verify the Secure Storage change

Use the exact offset confirmed for your own firmware. On both documented devices it was sector 12288, 256 sectors (128 KiB). Verify the original against a fresh read, write only the validated modified file, read back and compare byte-for-byte. Boot stock Android, then return to FEL and verify the data persisted.

See [the staged write and persistence checks](docs/jeazans-a10-pro.md#4-write-secure-storage-first-then-verify-persistence). A persisted flag does not necessarily imply standard fastboot unlock.

### Step 5: Flash Magisk-patched init_boot

Reconfirm the active slot and that the on-device image matches your original backup. Flash only the patched active-slot init_boot. Read it back and compare before rebooting. See [the tested flash sequence](docs/jeazans-a10-pro.md#5-flash-the-patched-active-init_boot).

**Keep original vbmeta.** Upstream observed a boot halt with disabled vbmeta; the A10 Pro needed no vbmeta changes.

### Step 6: Boot, verify and preserve recovery

Remove the recovery card and cold boot normally. In Linux:

    adb shell su -c id

Or PowerShell:

    .\adb.exe shell su -c id

Successful root reports uid=0(root). A boot warning may appear on the KT1016, but it is not required to establish root. Preserve stock files and the recovery SD. [Rollback instructions](docs/jeazans-a10-pro.md#6-restore-stock-if-necessary) restore the original active init_boot before restoring Secure Storage.

---

## Technical Deep Dive

### Architecture

```
Host (xfel) <--USB--> BROM FEL <--SRAM--> fel-emmc.c <--SMHC2/FIFO--> eMMC
                                    |
                                    +-- 40KB SRAM only, no DRAM
```

### Memory Map

```
0x20000           Code (loaded by xfel, ~4KB)
0x2FFF0           Command block (16 bytes, written by host before each exec)
0x30000-0x4FFFF   Data buffer (128KB = 256 sectors)
0x58000           Stack (grows down)
```

### Command Protocol

The host writes a 16-byte command block to SRAM, then executes the code:

| Offset | Field | Description |
|--------|-------|-------------|
| +0x00 | cmd | 0x01=read, 0x02=write, 0x03=info, 0x04=boot_read, 0x06=fix_extcsd |
| +0x04 | sector | Starting eMMC sector (LBA) |
| +0x08 | count | Number of sectors (max 128 for reads, 64 for writes) |
| +0x0C | flags | Reserved / PARTITION_CONFIG for boot_read |

Status is reported via RTC General Purpose registers (0x07090100), which survive across FEL exec calls:

| Register | Purpose |
|----------|---------|
| GP0 | State: 0x01=init, 0x02=card_ready, 0x10=reading, 0x20=writing, 0xAA=done, 0xEE=error |
| GP1 | Progress (sectors completed) or error code |
| GP2 | Diagnostic: first data word / CID / error detail |
| GP3 | Diagnostic: CID[1] |

### The Orchestration Layer

Since each FEL exec call must complete within ~3 seconds (BROM USB timeout), large operations are chunked by `emmc-tool.sh`:

1. Write command block to 0x2FFF0 (+ data to 0x30000 for writes)
2. Write code to 0x20000 and exec
3. Poll RTC_GP(0) until state = 0xAA (done) or 0xEE (error)
4. Read data from 0x30000 (for reads)

A full init_boot_a dump (8 MB) takes about 2-3 minutes.

### Critical Bugs Discovered During Development

**Bug 1: Stack Pointer Corruption.** FEL exec payloads must preserve the BROM's stack pointer. Overwriting it kills the FEL USB handler, requiring a full power cycle.

**Bug 2: Bus Width Mismatch.** The BROM's boot attempt leaves SMHC2 in 8-bit mode. Software reset does NOT clear the WIDTH register. Must explicitly write `0` to SMHC_WIDTH after every reset.

**Bug 3: END_ERR After BROM Boot.** The BROM's high-speed eMMC config causes spurious END_ERR on 400 kHz reads. The data is valid -- accept reads when DATA_OVER is set regardless of END_ERR.

**Bug 4: PARTITION_CONFIG Wipe.** Writing EXT_CSD[179] without preserving BOOT_PARTITION_ENABLE bits [5:3] permanently disables eMMC boot mode. Always use read-modify-write for non-volatile EXT_CSD fields.

### FIFO Gotchas

Three undocumented SMHC2 FIFO behaviors:

1. **FIFO_RESET clears ACCESS_BY_AHB**: Setting GCTRL BIT(1) clears BIT(31) as a hardware side effect. Without BIT(31), FIFO reads return the same first word infinitely. Re-assert after every reset.

2. **Stale FIFO between CMD17s**: A second CMD17 times out if the FIFO is not reset between reads. Each sector drain must be followed by FIFO_RESET + ACCESS_BY_AHB.

3. **BROM USB timeout (~3 seconds)**: Code via `xfel exec` must return quickly. This limits chunk sizes at 400 kHz / 1-bit to 128 sectors (reads) and 64 sectors (writes).

### SyterKit-Informed Improvements

After discovering [SyterKit](https://github.com/YuzukiHD/SyterKit) (A523/T527 bare-metal reference), five improvements were applied:

1. Proper CCU reset dance (assert reset, deassert gate, wait, set gate, set reset)
2. Missing init registers: `csdc`, `dbgc`, `thldc`, `samp_dl`
3. D0 masking during clock changes (CLKCR BIT(31))
4. Hardware reset on command errors (full GCTRL reset instead of just clearing RINT)
5. 12 MHz clock with graceful fallback (~30x speed improvement over 400 kHz)

---

## Tools

| Tool | File | Purpose |
|------|------|---------|
| eMMC driver | [`tools/fel-emmc.c`](tools/fel-emmc.c) | Bare-metal eMMC read/write from SRAM via FEL |
| Orchestration | [`tools/emmc-tool.sh`](tools/emmc-tool.sh) | Shell script for chunked eMMC operations |
| SD recovery builder | [`tools/build-fel-sdboot.sh`](tools/build-fel-sdboot.sh) | Build a local FEL-entry TOC0 and raw microSD image |
| Bootloader unlock | [`tools/unlock-bootloader.py`](tools/unlock-bootloader.py) | Patch Allwinner Secure Storage for bootloader unlock |
| A10 Pro preflight | [`tools/A10-Pro-Lineage-Preflight-v3.ps1`](tools/A10-Pro-Lineage-Preflight-v3.ps1) | Verified partition backups and snapshot inventory using ADB |
| A10 Pro Fastbootd builder | [`tools/A10-Pro-build-fastbootd-v2.py`](tools/A10-Pro-build-fastbootd-v2.py) | Firmware-hash-gated intermediate image; offline build only |
| A10 Pro GSI builder | [`tools/A10-Pro-build-gsi-ready-v3.py`](tools/A10-Pro-build-gsi-ready-v3.py) | Firmware-hash-gated vendor boot with first-stage fstab changes; offline build only |
| PMIC power-off | [`tools/fel-pmic-poweroff.c`](tools/fel-pmic-poweroff.c) | Full cold shutdown via AXP717 I2C |
| I2C scanner | [`tools/fel-i2c-scan.c`](tools/fel-i2c-scan.c) | Discover PMIC addresses on R_TWI bus |
| Register dump | [`tools/fel-regdump.c`](tools/fel-regdump.c) | DRAM controller/PHY register dump |

### Building

```bash
cd tools

# Option 1: Docker (no local toolchain needed)
make docker

# Option 2: Local ARM toolchain
make

# Option 3: Individual tool
make fel-emmc.bin
```

### Third-Party Dependencies

| Tool | Version | Source |
|------|---------|--------|
| xfel | 1.3.5+ (git HEAD) | [github.com/xboot/xfel](https://github.com/xboot/xfel) |
| Magisk | 28.1+ | [github.com/topjohnwu/Magisk](https://github.com/topjohnwu/Magisk) |

Optional:
| sunxi-fel | 1.4.2+ | [github.com/linux-sunxi/sunxi-tools](https://github.com/linux-sunxi/sunxi-tools) |

---

## Documentation

| Document | Description |
|----------|-------------|
| [docs/jeazans-a10-pro.md](docs/jeazans-a10-pro.md) | Confirmed A10 Pro root, staged writes, verification and rollback |
| [docs/jeazans-a10-pro-lineage.md](docs/jeazans-a10-pro-lineage.md) | Confirmed LineageOS GSI migration on the exact A10 Pro firmware; backups, Fastbootd, AVB, partition changes and recovery boundaries |
| [docs/fel-recovery.md](docs/fel-recovery.md) | Build the missing recovery TOC0 and microSD image from source |
| [docs/windows-wsl2.md](docs/windows-wsl2.md) | Windows ADB, USBIPD, Debian WSL2 and toolchain setup |
| [docs/secure-storage-format.md](docs/secure-storage-format.md) | Complete Allwinner Secure Storage binary format (original research) |
| [docs/hardware-profile.md](docs/hardware-profile.md) | KT1016 hardware specifications, DRAM parameters, thermal zones |
| [docs/partition-map.md](docs/partition-map.md) | GPT partition layout, boot area structure, eMMC layout |
| [docs/failed-approaches.md](docs/failed-approaches.md) | Five failed approaches and why they did not work |

---

## Compatibility

### Confirmed Working

- Jeazans KT1016 (863C_MB_V2.8, 863C_V28_C10_EEA_20240807)

- Jeazans A10 Pro (A10-PRO-BK, 863C_V2.82_A10PRO_20260325, Android 14, kernel 5.15.189), [tested root workflow](docs/jeazans-a10-pro.md) and [confirmed LineageOS 21 GSI migration](docs/jeazans-a10-pro-lineage.md). Boot completion, Magisk root, Bluetooth dock pairing and A2DP playback verified on one tablet. Playback and TECHO5 Panel operation with the Bluetooth dock required [disabling the system-wide BT HAL](docs/jeazans-a10-pro-lineage.md#bluetooth-audio-fix); full hardware and OTA compatibility not established.

### Potentially Compatible (Not Yet Confirmed)

Candidate devices with:
- Allwinner A523 or T527 SoC
- Accessible FEL mode (Vol Down + Power, or hardware FEL button)
- eMMC storage (not NAND)

The FEL eMMC driver talks to SMHC2 at 0x04022000, the standard Allwinner eMMC controller address. The PIO/FIFO approach avoids DRAM-specific parameters, but storage initialization, boot policy and offsets must still be verified on each device.

### What Might Need Adjustment

- **Partition layout**: Other devices may have different GPT offsets. Run `emmc-tool.sh gpt` first.
- **Boot area layout**: TOC0 position (sector 16 vs 48) and related offsets may differ.
- **vbmeta behavior**: The "flags=0x02 kills boot" behavior may be specific to this U-Boot build.

### Known Compatible Boards (Unconfirmed)

These use the same 863C board design:
- Pritom B8
- Pritom M10
- Teclast P85T (different firmware, may need different parameters)

Other A523/T527 devices with FEL access:
- Avaota A1 (A523 dev board)
- Radxa Cubie A5E (A523 dev board)
- Various TV boxes using T527

---

## FAQ

**Q: Can I use this without a second device for reference?**
A: Yes. Make full backups before starting (init_boot_a, Secure Storage, env_a, full pre-GPT boot area). The FEL eMMC driver makes comprehensive backups straightforward. A second device is only needed if you need to recover from corruption without backups.

**Q: Can this brick my device?**
A: Yes. The BROM is mask ROM, but usable FEL recovery is not guaranteed on every board or after every failure. Wrong-sector writes or corrupt non-volatile EXT_CSD fields can leave the device unbootable. Prove independent recovery before writing and keep verified backups.

**Q: Why not just use `fastboot flashing unlock`?**
A: It did not provide an unlock path on the tested devices. The bootloader ignores the standard Android unlock mechanism. Unlock state is stored in a proprietary Secure Storage area, not in the misc partition.

**Q: Does root survive OTA updates?**
A: Unknown. Magisk patches init_boot, and the Secure Storage unlock persists across reboots. An OTA that replaces init_boot would remove root (re-patchable via FEL). An OTA that rewrites Secure Storage would re-lock the bootloader (re-unlockable via FEL).

**Q: What about T527 devices?**
A: T527 is the same die as A523 with different marketing. The eMMC controller, SRAM layout, and FEL mode should be identical. Compatibility remains unconfirmed; the partition layout, boot policy and boot area offsets may differ.

**Q: Can I use this to install a custom ROM?**
A: Yes, on the exact A10 Pro firmware documented in [the LineageOS migration guide](docs/jeazans-a10-pro-lineage.md). DSU failed to boot the selected GSI, but a firmware-specific userspace Fastbootd patch, regenerated local AVB footer, first-stage fstab edits and logical partition migration enabled an unofficial vanilla LineageOS 21 GSI. The stock kernel, vendor and signed top-level VBMeta remain in place. This is not a general bootloader unlock or official device port: the procedure reduces system AVB enforcement, erases userdata, and requires verified backups and independent FEL recovery. Other models/builds remain unverified.

---

## References

- [linux-sunxi A523 wiki](https://linux-sunxi.org/A523)
- [SyterKit](https://github.com/YuzukiHD/SyterKit) -- A523/T527 bare-metal reference
- [xfel](https://github.com/xboot/xfel) -- FEL mode tool
- [ARM Trusted Firmware A523 branch](https://github.com/jernejsk/arm-trusted-firmware/tree/a523)
- [U-Boot A523 patches](https://mail-archive.com/u-boot@lists.denx.de/msg550320.html)
- [CVE-2024-4610 advisory](https://developer.arm.com/Arm%20Security%20Center/Mali%20GPU%20Driver%20Vulnerabilities) (ARM-SA-2024-006)

---

## Contributing

If you have an A523 or T527 device and attempt this procedure, please:

1. **Report your results** -- success or failure, with device model and firmware version
2. **Share partition maps** -- run `./emmc-tool.sh gpt` and share the output
3. **Note any differences** -- different TOC0 offsets, Secure Storage layouts, or vbmeta behavior
4. **Submit fixes** -- if you adapt the tools for a different A523/T527 device

The more devices confirmed compatible, the better the documentation becomes. Do not share device-specific raw dumps, serial numbers, credentials or signing keys.

---

## Acknowledgments

- **linux-sunxi community** for decades of Allwinner reverse engineering
- **YuzukiHD** (SyterKit) for the A523 SMHC reference driver
- **jernejsk** for the ARM Trusted Firmware A523 branch
- **Andre Przywara** (apritzel) for sunxi-fw and A523 U-Boot upstreaming
- **topjohnwu** for Magisk
- **xboot project** for xfel
- **Andy Yan / TrebleDroid** for the [tested LineageOS GSI](https://sourceforge.net/projects/andyyan-gsi/files/lineage-21-pre-qpr2-td/)
- **MeisterLone** for the [related A523 LineageOS investigation](https://github.com/MeisterLone/A523-TrebleDroid-LineageOS-23)
- **scruffyOrc** for the A10 Pro validation, WSL2 workflow, recovery-card documentation and confirmed LineageOS migration
