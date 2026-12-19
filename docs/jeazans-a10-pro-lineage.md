# Jeazans A10 Pro: LineageOS GSI migration

**Confirmed December 17, 2026 on one owner-controlled A10-PRO-BK tablet, after completing the [root workflow](jeazans-a10-pro.md).** This is a firmware-specific migration, not an official device port or universal Allwinner unlock procedure. The Android bootloader remains restricted; the modified userspace Fastbootd accepts writes. No physical disassembly was needed.

## Result and scope

| Item | Observed |
|---|---|
| Stock display ID | 863C_V2.82_A10PRO_20260325 |
| Stock fingerprint | Caxilysh/A10/A10:14/UP1A.231105.001.A1/20260320:user/release-keys |
| SoC / platform | Allwinner A523 / sun55iw3p1 / saturn |
| Architecture | ARM64 |
| Android / vendor | Android 14 / Android 13 (VNDK 33) |
| Kernel | 5.15.189 (stock) |
| Target slot | A only |
| GSI | Andy Yan's unofficial TrebleDroid LineageOS 21, 20261109, arm64_bvN |
| Boot | sys.boot_completed=1, ro.lineage.version=21.0-20261109-UNOFFICIAL-arm64_bvN |
| Root after migration | Magisk 28.1; uid=0(root), context=u:r:magisk:s0 after reinstalling APK |
| Bluetooth | Dock pairing and A2DP playback confirmed after disabling the system-wide BT HAL (December 18, 2026; see [Bluetooth audio fix](#bluetooth-audio-fix)) |
| TECHO5 Panel | Running; Bluetooth dock audio playback works without the previous application crash |
| Package inventory | No Softwinner, YHK, Caxilysh, Google Play Services or Play Store matching the tested filter |
| Not yet fully validated | Sustained stability, all peripherals (camera, microphone, Bluetooth call/microphone routing, Wi-Fi, brightness, sleep), full TECHO5 feature coverage, OTA and full rollback |

The boot property still reported green. This is **not evidence that the modified operating system is authenticated by the OEM**: system AVB enforcement was intentionally reduced, the original signed VBMeta digest does not match the modified vendor boot, and the system image was replaced. Do not relock or apply an OEM OTA to this configuration. Keep the device on an appropriately trusted or isolated network. Never use this procedure on a device you do not own or have authorization to modify.

## 0. Prerequisites and recovery

- Finish the [tested rooting procedure](jeazans-a10-pro.md), including repeatable [SD-based FEL recovery](fel-recovery.md). Windows users: [WSL2 and USB/IP](windows-wsl2.md).
- Have a reliable data cable, power and adequate storage. Android platform-tools, Python 3.10+, lz4, and AOSP mkbootimg and avbtool (see below) are required. The host used Windows PowerShell for ADB/Fastboot and Debian WSL2 for building images. Commands assume those environments; native Linux can use adb/fastboot without .exe.
- This procedure **destroys the original product and system partitions and wipes userdata**. Back up personal files and application configuration separately. The original super and boot images are not a data or metadata-encryption backup. Do not proceed unless you accept loss of local apps/settings/files.
- Back up and verify your original pre-GPT boot region, GPT, Secure Storage, bootloader/env, active and inactive boot/init_boot/vendor_boot, dtbo, VBMeta partitions and the entire physical super partition on another disk. Keep original root backups separate from current-rooted backups. Full recovery after a failed repartitioning was not exercised; FEL entry and partition reads/writes were tested, which is not a guarantee of recovery after every failure.
- Do not publish raw backups, serials, credentials or device-specific Secure Storage. This repository only distributes scripts and public references, not firmware blobs.
- Confirm the active slot is A and the original vendor_boot digest matches the fingerprint below. Other A523 models and firmware are not supported by the binary patch. Do not simply change the hash or offset to force compatibility.

## 1. Inventory and create verified recovery backups

On rooted stock Android, run from the Windows platform-tools directory. The optional script performs read-only partition inventory and, with -Backup, stages private files on the tablet, checks source/staged/host SHA256 and size, and copies selected partitions including super. It does not write raw partitions.

    .\adb.exe shell getprop ro.boot.slot_suffix
    .\adb.exe shell su -c id
    .\adb.exe shell "su -c 'lpdump'"
    .\adb.exe shell "su -c 'snapshotctl dump'"
    .\adb.exe shell gsi_tool status

Download or copy [A10-Pro-Lineage-Preflight-v3.ps1](../tools/A10-Pro-Lineage-Preflight-v3.ps1) to a convenient local directory, then from platform-tools:

    & "C:\path\to\A10-Pro-Lineage-Preflight-v3.ps1" -OutputRoot "D:\A10-backup"
    & "C:\path\to\A10-Pro-Lineage-Preflight-v3.ps1" -OutputRoot "D:\A10-backup" -Backup

Replace example paths with existing private directories. Use the report to confirm the exact stock firmware and idle snapshots; stop on any unexpected errors. A missing bootctl executable occurred on this device; snapshotctl and Fastbootd independently reported none. DSU had been discarded (normal). If an OTA/DSU merge or snapshot is active or unclear, stop; do not force-cancel a merge or delete COW partitions.

The original preflight approach streamed binary through a shell/PowerShell path and produced a vendor_boot file larger than the 32 MiB partition. Treat any .partial file or checksum mismatch as invalid. v3 uses verified ADB file transfer instead. Keep the successful timestamped backup folder and its SHA256SUMS.txt, not a failed prior run.

The physical super backup is **3,758,096,384 bytes (3.5 GiB)**. The script includes it. If backing it up separately, use a private staging directory and verify size and source/host hashes; raw Android super includes logical metadata and underlying data, including allocated COW extents. Do not assume a live backup with active snapshots is a standalone recovery image. Make a cold FEL backup if unable to prove the running layout is stable.

On the tested tablet, snapshotctl reported no update, no snapuserd, no userspace snapshots; gsi_tool reported normal. system_a and product_a had direct linear mappings. system-verity mapped over system_a; the COW allocations remained but were not active snapshot targets. They were retained.

    .\adb.exe shell "su -c 'dmctl table system_a'"
    .\adb.exe shell "su -c 'dmctl table product_a'"
    .\adb.exe shell "su -c 'dmctl table system-verity'"

## 2. Build the intermediate Fastbootd image

Why: standard bootloader Fastboot was restricted, and stock Fastbootd reported unlocked=no even after Secure Storage flags persisted and Magisk root was proven. The earlier DSU install reported enabled but rebooted into stock instead of the selected image. Inspection of the vendor ramdisk identified a firmware-specific Fastbootd lock-state check based on ro.boot.verifiedbootstate rather than the persisted Secure Storage flags. The tested eight-byte AArch64 patch changes the returned lock status; it does not change the reported verified boot property or unlock the standard bootloader.

The vendor_boot_a partition is 33,554,432 bytes (LBA 467968, 65536 sectors on this GPT only). The stock body is 22,358,016 bytes, with embedded unsigned AVB metadata at 22,360,064 and a 640-byte VBMeta structure. Stock top-level vbmeta_a is signed SHA256_RSA2048 and contains the original vendor_boot hash; regenerating the embedded footer alone does not fix this independent trust relationship. On this device the modified image was accepted without changing top-level VBMeta. This behavior is not assumed on other firmware.

Prepare a workspace in Linux/WSL. Copy the **verified stock** vendor_boot_a_current.img from the successful preflight folder into it, not a previously modified image.

    mkdir -p ~/A10-Pro-Lineage
    cd ~/A10-Pro-Lineage
    git clone https://android.googlesource.com/platform/system/tools/mkbootimg
    git clone https://android.googlesource.com/platform/external/avb
    sha256sum vendor_boot_a_current.img

Original SHA256 must be:

    b8d0b1893507821f64f7ee5a1f08bf56302bf534361ef9aae89dd562a1ea8f6c

Install lz4 (Debian: sudo apt install lz4) and ensure Python 3.10+ is available. The AOSP tools' exact commits and lz4 version were not recorded; future versions may produce different compression or output hashes. Do not bypass the builder's checks if tool behavior changes.

    python3 ~/A523-root/tools/A10-Pro-build-fastbootd-v2.py --work fastbootd-only-build-v2

The script validates the full original hash and byte-identical mkbootimg baseline, verifies the stock AVB footer, patches only the confirmed Fastbootd ELF bytes at file offset 0xA4D1C, preserves CPIO metadata, re-compresses the ramdisk and verifies the extracted candidate against the exact change. It regenerates the unsigned embedded AVB footer with the stock salt, partition name, fingerprint and release string; avbtool independently verifies its digest. Nothing is written to the tablet.

| Checkpoint | SHA256 or AVB digest |
|---|---|
| Stock Fastbootd ELF SHA256 | b882a0b596cd5c5c2ff7d4422bc332a0eafc7618cb9f800c4281bf3f4248a4c1 |
| Patched Fastbootd ELF SHA256 | 506fee97e929693cc5107fa9256e8e41cc024adf587deea1e507afbeca6bb9b2 |
| Stock vendor_boot AVB descriptor digest | 590185f824845c7b9b26e088eeaf289057ba990c6a25faa9164b82b4f9b354b9 |
| v2 full image SHA256 (observed) | 908764c1dda1db5c8ba750ff52a062c29560b363e15692d834585bbc52d74235 |
| v2 embedded AVB digest (observed) | 93e51150404cc0240f732ae21bf7b67d4beeee176d39b58d4027a8a272896b88 |

The v2 script in this repo incorporates the one-line correction for avbtool's offset output (no bytes suffix). The initial v1 correctly refused the nonzero AVB trailer. Recompression enlarged the unpadded image from about 21.3 to 25.7 MiB, still fitting the 32 MiB partition. The original firmware hash is a hard gate; compare your output's own verified SHA256 through transfer, and record any differences from the observed build before flashing.

### Install only v2 and confirm Fastbootd before changing logical partitions

Enter the independently tested FEL recovery, reconnect USB to WSL if needed, and verify the device and fresh GPT. With the exact matching stock file and verified generated image:

    cd ~/A523-root/tools
    sudo xfel version
    sudo bash emmc-tool.sh info
    sudo bash emmc-tool.sh gpt
    sudo bash emmc-tool.sh dump vendor_boot_a /tmp/vendor_boot_before.img
    cmp /tmp/vendor_boot_before.img ~/A10-Pro-Lineage/vendor_boot_a_current.img
    sudo bash emmc-tool.sh flash vendor_boot_a ~/A10-Pro-Lineage/fastbootd-only-build-v2/vendor_boot_a_fastbootd_only.img
    sudo bash emmc-tool.sh dump vendor_boot_a /tmp/vendor_boot_after.img
    cmp /tmp/vendor_boot_after.img ~/A10-Pro-Lineage/fastbootd-only-build-v2/vendor_boot_a_fastbootd_only.img

Run separately, stop on any error. Do not write if slot or GPT changed. Remove the recovery SD, boot normal Android, check Magisk and active slot, then:

    .\adb.exe reboot fastboot
    .\fastboot.exe getvar is-userspace
    .\fastboot.exe getvar unlocked
    .\fastboot.exe getvar current-slot
    .\fastboot.exe getvar snapshot-update-status

Observed yes, yes, a, none. The later successful logical resize/flash confirmed real write access, not merely a changed status string. Until this check succeeds, do not change system or product. Preserve v2 as an intermediate recovery image.

## 3. Download and verify the GSI

This exact unofficial vanilla build (no bundled GApps or microG) was tested: [lineage-21.0-20261109-UNOFFICIAL-arm64_bvN.img.gz](https://sourceforge.net/projects/andyyan-gsi/files/lineage-21-pre-qpr2-td/lineage-21.0-20261109-UNOFFICIAL-arm64_bvN.img.gz/download). No claim is made about other images or builds. The vendor is Android 13; staying on Android 14 initially limits compatibility changes.

Download to the Windows Downloads directory, then from WSL:

    cd "/mnt/c/Users/<WindowsUser>/Downloads"
    GSI=lineage-21.0-20261109-UNOFFICIAL-arm64_bvN.img
    printf '%s  %s\n' 7e56f0ea7a58e7bda51801b36d946e7751daf2203a4536e263f277f70781c75e "$GSI.gz" | sha256sum -c
    gzip -dc "$GSI.gz" > "$GSI.partial" && mv "$GSI.partial" "$GSI"
    stat -c '%s bytes' "$GSI"
    file "$GSI"

Stop unless the publisher's compressed hash matches. Decompressed size **2,548,965,376 bytes**. file identified a Linux ext filesystem with extents. Keep the verified image on the Windows side for Fastboot. Use a new filename if a prior file already exists.

## 4. Build the GSI-ready vendor boot

The stock first-stage fstab (first_stage_ramdisk/fstab.sun55iw3p1) has two system entries, EROFS and ext4, with AVB mount parameters and a required separate product entry. This causes verification and mount problems for a replacement system when product space is reclaimed. The second builder makes just three targeted fstab edits in addition to the already-proven Fastbootd patch: removes the two system AVB mount options and comments out product. Preserves original mount options for vendor, DLKM, userdata encryption, metadata, recovery and other entries. The file length, CPIO metadata, DTB and bootconfig remain unchanged.

Inspired by the analogous A523 TrebleDroid port's [boot-chain and first-stage fstab investigation](https://github.com/MeisterLone/A523-TrebleDroid-LineageOS-23). This is our separate firmware-specific validated implementation, not a claim to have invented that approach.

    cd ~/A10-Pro-Lineage
    python3 ~/A523-root/tools/A10-Pro-build-gsi-ready-v3.py --work gsi-ready-build-v3

Use the stock vendor_boot input again, not v2. Review fstab.original and fstab.patched in the work directory. The builder validates the patched Fastbootd hash matches the known v2 result, independently unpacks and verifies the candidate, and regenerates the embedded AVB footer. Observed v3 full image SHA256:

    d40e7c07a228b178674836103d0f52a73d623baab9c7301a91cdfd442fc56313

Observed embedded AVB digest:

    09ff1fea021f84b0cab615c1da24b0e0a0a44dd56c9a144d8a2561c77c8c11da

Size **33,554,432 bytes**. Changing the first-stage mount policy deliberately reduces system integrity enforcement. Do not boot stock Android normally with this intermediate configuration. Do not replace vbmeta, change global verification flags, or relock.

## 5. Install LineageOS using Fastbootd

Only proceed after all backups and the verified GSI and v3 image are ready. Copy v3 to Downloads:

    cp ~/A10-Pro-Lineage/gsi-ready-build-v3/vendor_boot_a_gsi_ready.img "/mnt/c/Users/<WindowsUser>/Downloads/"

PowerShell (from platform-tools):

    $VendorBoot = "$env:USERPROFILE\Downloads\vendor_boot_a_gsi_ready.img"
    $GSI = "$env:USERPROFILE\Downloads\lineage-21.0-20261109-UNOFFICIAL-arm64_bvN.img"
    Get-FileHash $VendorBoot -Algorithm SHA256
    Get-Item $VendorBoot, $GSI | Select-Object Name, Length

Check the vendor boot image matches the locally verified builder output. Both sizes must match. If currently in Android, enter Fastbootd with adb reboot fastboot. Read these properties again:

    .\fastboot.exe getvar is-userspace
    .\fastboot.exe getvar unlocked
    .\fastboot.exe getvar current-slot
    .\fastboot.exe getvar snapshot-update-status
    .\fastboot.exe getvar partition-size:super
    .\fastboot.exe getvar partition-size:system_a
    .\fastboot.exe getvar partition-size:product_a
    .\fastboot.exe getvar is-logical:system_a

Observed yes, yes, a, none, 0xE0000000, 0x4BEBE000, 0x611A4000, yes.

| Partition | Original capacity |
|---|---:|
| super | 3,758,096,384 bytes |
| system_a | 1,273,749,504 bytes |
| product_a | 1,629,110,272 bytes |
| vendor_a | 137,023,488 bytes |

Combined system+product capacity is 2,902,859,776 bytes; GSI requires 2,548,965,376, leaving 353,894,400 bytes (337.5 MiB) within those former allocations before accounting for alignment/metadata. No need to reclaim the 371.4 MiB in COW extents, change physical GPT or touch slot B.

Flash only v3. Reboot **directly into Fastbootd**, not normal Android, and recheck all prerequisites. If vendor_boot flash fails, stop and use your proven FEL workflow rather than deleting partitions.

    .\fastboot.exe flash vendor_boot_a $VendorBoot
    .\fastboot.exe reboot fastboot

Wait for enumeration, then confirm is-userspace=yes, unlocked=yes, current-slot=a, snapshot-update-status=none again. Stop on any difference.

**Destructive step:** from here original product and system are being removed or overwritten. Run one command at a time; stop if any operation fails.

    .\fastboot.exe delete-logical-partition product_a
    .\fastboot.exe resize-logical-partition system_a 2548965376
    .\fastboot.exe getvar partition-size:system_a

Expected 0x97EE2000. If resize fails, do not delete other partitions to force it. The documented procedure needs no additional space. Then:

    .\fastboot.exe flash system_a $GSI

The tested transfer succeeded in ten sparse chunks in 94.467 seconds. The raw image initially produced "Invalid sparse file format at header magic" as Fastboot tested its input format; it then converted it to sparse chunks and all writes returned OKAY. This is not permission to ignore a genuine transfer or write failure.

The standard [AOSP GSI procedure](https://source.android.com/docs/core/tests/vts/gsi) describes reclaiming product space and wiping user data. This device-specific method uses the verified modified fstab instead of flashing replacement VBMeta. Do not blindly follow Pixel-specific steps. Do not touch boot, init_boot, VBMeta, vendor, DLKM, COW or slot B.

**Factory reset:** this erases existing apps, settings, files and TECHO5 data. Confirm personal backups before proceeding.

    .\fastboot.exe -w

Stop on errors. Only after the wipe succeeds:

    .\fastboot.exe reboot

Allow several minutes for initial setup.

## 6. Validate and restore the Magisk app

Enable USB debugging and authorize the host after initial setup. Observed:

    .\adb.exe shell getprop sys.boot_completed
    1
    .\adb.exe shell getprop ro.lineage.version
    21.0-20261109-UNOFFICIAL-arm64_bvN
    .\adb.exe shell getprop ro.build.version.release
    14
    .\adb.exe shell getprop ro.vendor.build.version.release
    13
    .\adb.exe shell getprop ro.boot.slot_suffix
    _a

su was initially missing after factory reset. Reinstall the same [Magisk 28.1 APK](https://github.com/topjohnwu/Magisk/releases/tag/v28.1), open it, complete any requested environment setup, and reboot if prompted (see [Magisk installation notes](https://topjohnwu.github.io/Magisk/install)). The previously patched init_boot was not replaced.

    .\adb.exe install "$env:USERPROFILE\Downloads\Magisk-v28.1.apk"
    .\adb.exe shell su -c id

Observed: uid=0(root) gid=0(root) groups=0(root) context=u:r:magisk:s0.

If Magisk does not report installed, stop to investigate rather than reuse another device's image. Bluetooth dock pairing also succeeded. Bluetooth playback required the configuration fix below. Camera, microphone, Wi-Fi, display/sleep and remaining TECHO5 features should be tested separately. No claim of a full hardware certification, secure attestation, or guaranteed OTA support.

### Bluetooth audio fix

Validated December 18, 2026 on the same A10 Pro with LineageOS 21 (20261109), the original Android 13 vendor firmware, and an A2DP Bluetooth speaker dock.

**Symptoms:** the dock pairs and connects normally, but audio does not play. TECHO5 Panel may force quit when starting playback, with `java.lang.IllegalStateException: play() called on uninitialized AudioTrack` in `PanelService.play()`. This is not just a TECHO5-specific audio format issue: Android also failed to create 44.1 kHz system sound tracks and 48 kHz media tracks.

**Verified fix (no root commands, reflashing or additional modules required):**

1. Open Android **Settings → Phh Treble Settings → Misc features**.
2. Turn **Use System Wide BT HAL** **off**.
3. Leave **Bluetooth workarounds** on **None**; no MediaTek/Huawei workaround or A2DP offload change was needed on this unit.
4. Reboot Android, reconnect the dock and verify playback. TECHO5 Panel no longer crashed when connected, and audio played through the dock.

**Why:** the failing audio policy dump contained both the stock vendor `bluetooth` module and the GSI system-side `sysbta` module. The vendor HAL reported that the A2DP software encoding datapath was not ready; AudioFlinger then could not create output tracks (status -38). After disabling the system-wide HAL and rebooting, the policy dump no longer contained `sysbta` and selected the connected A2DP device through the vendor Bluetooth module. This establishes which configuration works on this device, though the exact internal HAL interaction is not fully characterized.

The retained vendor identifies its Bluetooth implementation as `aic`, with serial interface `/dev/ttyAS1`. Root-visible properties confirmed the resulting state:

```text
[persist.bluetooth.system_audio_hal.enabled]: [false]
[persist.log.tag.bluetooth_vendor]: [aic]
[persist.vendor.bluetooth_port]: [/dev/ttyAS1]
```

Read-only verification from PowerShell:

```powershell
.\adb.exe shell su -c "getprop persist.bluetooth.system_audio_hal.enabled"
.\adb.exe shell dumpsys media.audio_policy | Select-String "sysbta|bluetooth"
```

Expected property value: `false`. Root is required to read this property on the tested build; ordinary `adb shell getprop` did not expose it. With the dock connected, the working policy showed a vendor Bluetooth output and an A2DP sink/selected device, with no `sysbta` module.

For automated provisioning, the likely shell equivalent is shown below, **but it was not independently tested**; use the verified GUI procedure when possible. Do not run it if Bluetooth is already working.

```powershell
.\adb.exe shell su -c "setprop persist.bluetooth.system_audio_hal.enabled false"
.\adb.exe reboot
```

This fix is specific to the tested GSI/vendor combination; other devices may require the opposite setting. Bluetooth microphone/SCO behavior and all other peripherals have not been fully validated. The TECHO5 crash also reveals a separate application error-handling issue: an unavailable/uninitialized AudioTrack should be handled without terminating the app. The OS configuration workaround does not fix that application code.

## 7. Failure handling and rollback checkpoints

- Before product or system changes: if Fastbootd v2/v3 cannot boot, use the tested SD FEL method to restore the original vendor_boot_a with the verified GPT and readback (or restore v2 to regain Fastbootd). v2 is not a replacement for the original super.
- After changing super: restoring vendor_boot alone is **not** sufficient. Restore the complete *original* super image, matching original vendor_boot (and original init_boot if stock unrooted is intended). Verify sizes, SHA256 and readback. FEL can write named GPT partitions; full 3.5 GiB restore can be very slow. Use the private verified original super backup, not a GSI file; confirm exactly 3,758,096,384 bytes on this device and unchanged GPT. A cold-device rollback of the entire super was not executed during the successful migration, so this is a proposed recovery path, not an independently validated rollback. Do not restore raw Secure Storage or boot region wholesale to fix a logical partition problem.
- Do not reboot until all affected partitions have been restored and verified together. Wiped user data cannot be recovered from these images; stock encryption/metadata compatibility may require another factory reset.
- If returning fully to stock, follow [original root rollback](jeazans-a10-pro.md#6-restore-stock-if-necessary) only after stock system and boot images are restored. Do not relock a modified system.
- Preserve the original, v2, and v3 images, checksums, reports and the GSI offline. Separate current rooted firmware from original factory backups.

## References and credit

- [A523-root upstream](https://github.com/chrislennon/A523-root): SRAM eMMC and Secure Storage tooling.
- [xfel](https://github.com/xboot/xfel), [AOSP mkbootimg](https://android.googlesource.com/platform/system/tools/mkbootimg), [AOSP AVB](https://android.googlesource.com/platform/external/avb), [AOSP userspace Fastboot](https://source.android.com/docs/core/architecture/bootloader/fastbootd), [Magisk](https://github.com/topjohnwu/Magisk).
- [Andy Yan GSI builds](https://sourceforge.net/projects/andyyan-gsi/files/lineage-21-pre-qpr2-td/), [TrebleDroid](https://github.com/TrebleDroid/treble_experimentations), and [MeisterLone A523 LineageOS research](https://github.com/MeisterLone/A523-TrebleDroid-LineageOS-23).
- scruffyOrc: device testing, recovery validation, staged migration, and reproduction on the exact A10 Pro build.
