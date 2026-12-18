# Jeazans A10 Pro: confirmed root workflow

This is a device-specific record of a successful Magisk 28.1 installation on December 17, 2026, using the original project's SRAM eMMC driver. It describes the tested sequence and adds verification and backup safeguards for future attempts.

**Follow-up:** The same tablet subsequently booted an unofficial vanilla LineageOS 21 GSI and retained Magisk root. See [the tested LineageOS migration guide](jeazans-a10-pro-lineage.md) for the separate, destructive procedure. Do not apply the root-only rollback below to a modified super layout without restoring the matching original system partitions first.

## Confirmed hardware and software

| Property | Observed value |
|---|---|
| Retail model | Jeazans A10 Pro, A10-PRO-BK |
| Android model/device | A10 |
| Board / platform | exdroid / saturn |
| Hardware | sun55iw3p1 (Allwinner A523 family) |
| Build display ID | 863C_V2.82_A10PRO_20260325 |
| Build fingerprint | Caxilysh/A10/A10:14/UP1A.231105.001.A1/20260320:user/release-keys |
| Android / vendor release | 14 / 13 (VNDK 33) |
| Kernel | 5.15.189-android13-8, aarch64 |
| Security patch reported | 2026-03-05 |
| eMMC user area | 122159104 sectors, 59648 MiB (58.25 GiB) |
| Partition layout | Dynamic partitions, virtual A/B, 28 GPT entries |
| Active slot at time of rooting | _a |
| Root | Magisk 28.1; adb shell su -c id returned uid=0(root), context=u:r:magisk:s0 |

The display ID suggests an 863C family board; the physical PCB revision was not inspected. The advertised 14 GB RAM was not the actual physical memory: /proc/meminfo reported roughly 2.72 GiB usable RAM, with roughly 2.04 GiB zram swap.

## Before starting

**This procedure modifies internal flash. A wrong sector, a mismatched image, or an interrupted write can make the tablet unbootable. Back up personal data. Verify repeatable SD-based FEL recovery before writing anything. Do not use another tablet's Secure Storage or boot images.**

- [Windows/WSL2 setup](windows-wsl2.md) for platform-tools, USB passthrough and building the eMMC driver.
- [Building the recovery microSD](fel-recovery.md) for repeatable FEL entry independent of Android.
- [Magisk releases](https://github.com/topjohnwu/Magisk/releases/tag/v28.1) for the tested version.

On this device, fastboot bootloader mode rejected ordinary getvar commands with "secure mode,fastboot limited used". Fastbootd did respond to getvar is-userspace and getvar unlocked, but reported locked. The DSU Loader downloaded and enabled a GSI; Android nevertheless rebooted back into the original build. Neither was the proven rooting path.

## 1. Inventory the running tablet

In PowerShell, from platform-tools:

    .\adb.exe devices
    .\adb.exe shell getprop ro.build.fingerprint
    .\adb.exe shell getprop ro.build.display.id
    .\adb.exe shell getprop ro.boot.slot_suffix
    .\adb.exe shell getprop ro.boot.flash.locked
    .\adb.exe shell getprop ro.boot.verifiedbootstate
    .\adb.exe shell getprop ro.boot.vbmeta.device_state
    .\adb.exe shell ls -l /dev/block/by-name

Before proceeding, confirm the actual active slot. The commands below explicitly use slot A because that was the observed slot on this tablet. If yours is slot B, adapt the init_boot commands to slot B and patch that slot's original image instead. Never flash both slots merely to make root survive an update.

## 2. Enter FEL and make backups

In Debian WSL2 (or native Linux), after entering FEL and checking USB attachment:

    cd ~/A523-root/tools
    sudo xfel version
    sudo bash emmc-tool.sh info
    sudo bash emmc-tool.sh gpt

Compare your own GPT, not just the model name. The relevant observed LBAs (512-byte sectors) were:

| Region or partition | First LBA | Sectors |
|---|---:|---:|
| Pre-partition boot region | 0 | 73728 |
| Secure Storage (inside pre-partition region) | 12288 | 256 |
| bootloader_a | 73728 | 65536 |
| env_a | 204800 | 512 |
| env_b | 205312 | 512 |
| boot_a | 205824 | 131072 |
| boot_b | 336896 | 131072 |
| vendor_boot_a | 467968 | 65536 |
| vendor_boot_b | 533504 | 65536 |
| init_boot_a | 599040 | 16384 |
| init_boot_b | 615424 | 16384 |
| super | 631808 | 7340032 |
| vbmeta_a | 8004608 | 256 |
| vbmeta_b | 8004864 | 256 |
| vbmeta_system_a | 8005120 | 128 |
| vbmeta_system_b | 8005248 | 128 |
| vbmeta_vendor_a | 8005376 | 128 |
| vbmeta_vendor_b | 8005504 | 128 |
| Secondary GPT area | 122159071 | 33 |

The raw Secure Storage offset is device-specific; these numbers are not a universal A523 partition map.

Create separate directories for stock and modified files (a fresh path, not an old backup). In the tools directory:

    umask 077
    mkdir ~/A10-Pro-backup ~/A10-Pro-modified
    cp .gpt-cache ~/A10-Pro-backup/gpt-cache.txt
    sudo bash emmc-tool.sh read 0 73728 ~/A10-Pro-backup/boot_region_original.bin
    sudo bash emmc-tool.sh read 12288 256 ~/A10-Pro-backup/secure_storage_original.bin
    sudo bash emmc-tool.sh dump init_boot_a ~/A10-Pro-backup/init_boot_a_original.img
    sudo bash emmc-tool.sh dump init_boot_b ~/A10-Pro-backup/init_boot_b_original.img
    sudo bash emmc-tool.sh dump env_a ~/A10-Pro-backup/env_a_original.img
    sudo bash emmc-tool.sh dump env_b ~/A10-Pro-backup/env_b_original.img

Additional recommended backups (not all needed for the tested root procedure):

    for p in vbmeta_a vbmeta_b vbmeta_system_a vbmeta_system_b vbmeta_vendor_a vbmeta_vendor_b; do
        sudo bash emmc-tool.sh dump "$p" "$HOME/A10-Pro-backup/${p}_original.img"
    done
    sudo bash emmc-tool.sh read 122159071 33 ~/A10-Pro-backup/secondary_gpt_original.bin

Check that the Secure Storage read matches the copy embedded in the original boot-region backup:

    dd if=~/A10-Pro-backup/boot_region_original.bin bs=512 skip=12288 count=256 status=none | cmp - ~/A10-Pro-backup/secure_storage_original.bin

Verify the active init_boot by reading it independently a second time:

    sudo bash emmc-tool.sh dump init_boot_a /tmp/init_boot_a_second_read.img
    cmp ~/A10-Pro-backup/init_boot_a_original.img /tmp/init_boot_a_second_read.img

Both cmp commands must exit successfully (no output). If not, stop. Check lengths and hashes:

    cd ~/A10-Pro-backup
    ls -lh
    xxd -l 64 init_boot_a_original.img
    sha256sum *.img *.bin > SHA256SUMS.txt
    sha256sum -c SHA256SUMS.txt

init_boot_a and init_boot_b must be 8388608 bytes each; Secure Storage must be 131072 bytes. The active stock init_boot starts with ANDROID! and uses header version 4. Preserve the originals, hashes and GPT map on a second storage device. These backups are not a complete factory firmware or personal-data backup. If you require a full disaster-recovery image, separately back up the rest of your own eMMC before proceeding. Do not publish dumps: Secure Storage and other regions can contain device-specific credentials or identifiers.

## 3. Prepare modified files offline

The original Secure Storage verification on this tablet reported only "No unlock flag" and "No device_unlock". This was expected before patching; a map, item, CRC or backup mismatch is not expected. If you see any other errors, stop.

    cd ~/A523-root/tools
    python3 unlock-bootloader.py verify ~/A10-Pro-backup/secure_storage_original.bin
    python3 unlock-bootloader.py patch ~/A10-Pro-backup/secure_storage_original.bin ~/A10-Pro-modified/secure_storage_unlocked.bin
    python3 unlock-bootloader.py verify ~/A10-Pro-modified/secure_storage_unlocked.bin

The patched result here reported PASS: 13 items, all valid, unlock flags present (11 original items plus two new entries). A different model may have a different count. Confirm the output is exactly 131072 bytes. Do not proceed on verification errors.

Now remove the recovery SD, reboot Android and install the official Magisk 28.1 APK. Use Magisk's "Select and Patch a File" on the tablet to patch its own original init_boot_a image, not boot_a. Follow [file transfer steps](windows-wsl2.md#switching-back-to-android) for PowerShell and WSL.

Store the pulled image as ~/A10-Pro-modified/init_boot_a_patched.img. Verify the header and length:

    cd ~/A10-Pro-modified
    ls -lh
    xxd -l 64 init_boot_a_patched.img
    sha256sum *.img *.bin > SHA256SUMS.txt
    sha256sum -c SHA256SUMS.txt

The patched image on the tested tablet was also 8 MiB and had the ANDROID! header with a changed ramdisk size. Do not flash an image from another device or one that is unexpectedly sized.

## 4. Write Secure Storage first, then verify persistence

Return to FEL with the recovery SD image. Verify xfel and eMMC info, then re-read and compare Secure Storage immediately before writing:

    cd ~/A523-root/tools
    sudo bash emmc-tool.sh read 12288 256 /tmp/secure_storage_current.bin
    cmp /tmp/secure_storage_current.bin ~/A10-Pro-backup/secure_storage_original.bin

Do not continue if this differs. The next command changes the internal eMMC. Verify the modified file again before running it:

    python3 unlock-bootloader.py verify ~/A10-Pro-modified/secure_storage_unlocked.bin
    sudo bash emmc-tool.sh write 12288 ~/A10-Pro-modified/secure_storage_unlocked.bin
    sudo bash emmc-tool.sh read 12288 256 /tmp/secure_storage_readback.bin
    cmp /tmp/secure_storage_readback.bin ~/A10-Pro-modified/secure_storage_unlocked.bin
    python3 unlock-bootloader.py verify /tmp/secure_storage_readback.bin

All readback checks must pass. If the readback differs or a write fails, do not reboot into Android until the affected region is restored and verified.

Remove the SD and reboot stock Android. In this test, Android still reported flash.locked=1, verifiedbootstate=green, vbmeta.device_state=locked and slot _a. These properties did not prove that the write failed.

Enter FEL again, verify the device, then check whether the flags persisted:

    cd ~/A523-root/tools
    sudo bash emmc-tool.sh read 12288 256 /tmp/secure_storage_after_reboot.bin
    cmp /tmp/secure_storage_after_reboot.bin ~/A10-Pro-modified/secure_storage_unlocked.bin
    python3 unlock-bootloader.py verify /tmp/secure_storage_after_reboot.bin

On the tested device both checks passed. If yours does not, stop rather than guessing at other offsets or disabling AVB.

## 5. Flash the patched active init_boot

Refresh GPT and verify the currently installed active image still matches the saved original:

    sudo bash emmc-tool.sh gpt
    sudo bash emmc-tool.sh dump init_boot_a /tmp/init_boot_a_before_flash.img
    cmp /tmp/init_boot_a_before_flash.img ~/A10-Pro-backup/init_boot_a_original.img

Confirm the active slot has not changed. With the exact 8 MiB patched active image and the verified GPT:

    sudo bash emmc-tool.sh flash init_boot_a ~/A10-Pro-modified/init_boot_a_patched.img
    sudo bash emmc-tool.sh dump init_boot_a /tmp/init_boot_a_readback.img
    cmp /tmp/init_boot_a_readback.img ~/A10-Pro-modified/init_boot_a_patched.img

Stop on any failed check. **Leave the original vbmeta partitions untouched.** A disabled vbmeta caused a boot halt on the upstream device; no vbmeta change was needed here.

Remove the recovery card and cold boot. In Windows PowerShell:

    .\adb.exe devices
    .\adb.exe shell su -c id

Approve the Magisk root prompt if presented. Actual observed result:

    uid=0(root) gid=0(root) groups=0(root) context=u:r:magisk:s0

Magisk showed version 28.1. This stage confirms root, not standard bootloader unlock or GSI boot. Verified-boot properties were checked after the Secure Storage write, not again at this root-only stage. The later [LineageOS follow-up](jeazans-a10-pro-lineage.md) separately verified patched userspace Fastbootd and GSI boot.

## 6. Restore stock if necessary

If Android fails to boot, use the previously tested SD recovery method. Verify the device and GPT again. Restore the exact original active init_boot first and read it back:

    sudo bash emmc-tool.sh flash init_boot_a ~/A10-Pro-backup/init_boot_a_original.img
    sudo bash emmc-tool.sh dump init_boot_a /tmp/init_boot_a_restored.img
    cmp /tmp/init_boot_a_restored.img ~/A10-Pro-backup/init_boot_a_original.img

Only if you also intend to restore the original Secure Storage, and after the original boot image is verified:

    sudo bash emmc-tool.sh write 12288 ~/A10-Pro-backup/secure_storage_original.bin
    sudo bash emmc-tool.sh read 12288 256 /tmp/secure_storage_restored.bin
    cmp /tmp/secure_storage_restored.bin ~/A10-Pro-backup/secure_storage_original.bin

Verify both before attempting a normal boot. This is a rollback procedure derived from the verified read/write operations, not a rollback that was required and performed in this successful test.

Treat OTA updates as a new firmware version: save updated stock images and check the active slot before patching again. Do not assume old patched init_boot images remain compatible.
