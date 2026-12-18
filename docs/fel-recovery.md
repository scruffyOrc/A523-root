# Repeatable FEL entry using a microSD card

The original procedure referenced a missing fel-sdboot-a523.toc0 file. This guide explains how to generate it from upstream [sunxi-tools](https://github.com/linux-sunxi/sunxi-tools), rather than using a factory bootloader or downloading an unknown binary.

**Confirmed on:** Jeazans A10 Pro (A10-PRO-BK, 863C_V2.82_A10PRO_20260325). The manual build and SD boot were successful. Other devices may enforce a fused signing key or have different SD boot behavior. Do not assume that FEL is recoverable until you have demonstrated it repeatedly on your own tablet.

## 1. Build the image on Linux or Debian WSL2

    sudo apt update
    sudo apt install --no-install-recommends git binutils-arm-none-eabi u-boot-tools openssl coreutils
    git clone https://github.com/linux-sunxi/sunxi-tools.git ~/sunxi-tools
    cd ~/A523-root
    bash tools/build-fel-sdboot.sh ~/sunxi-tools ~/A10-Pro-recovery

The directory must not already exist. The script assembles the upstream FEL-entry payload, links it at 0x44000, generates a local RSA key, wraps the payload in an Allwinner TOC0 container, and places that container at sector 16 (8 KiB) in a 16 MiB raw SD image. It does not access the tablet or any physical disk. The upstream assembly source retains its own license; no third-party binary or private key is committed here.

The manually tested build produced a 40-byte payload and an 8192-byte TOC0 with three items and load address 0x00044000. Output may differ with tool versions; the signing key is random. Inspect the output of mkimage -l, which checks the generated container but does not prove that the tablet will accept it.

## 2. Write the recovery image to a spare microSD

**This erases the beginning of the selected SD card. Double-check the device. Never select the tablet's internal eMMC or your computer's system disk.**

On Windows, copy fel-recovery-sd.img from WSL to your Downloads folder and write it using a raw disk image writer such as [USBImager](https://gitlab.com/bztsrc/usbimager). Select the physical microSD card, not a folder on it. If Windows later offers to format the card, cancel.

On native Linux, after identifying the exact removable block device using lsblk, unmount its mounted partitions and write the raw image to the entire device (replace /dev/sdX):

    sudo dd if="$HOME/A10-Pro-recovery/fel-recovery-sd.img" of=/dev/sdX bs=1M conv=fsync status=progress
    sync

A normal file copy to a FAT partition is not equivalent.

## 3. Enter and verify FEL

1. Completely shut the tablet down; disconnect USB.
2. Fully seat the card. On the A10 Pro the first attempt failed because of SD-slot seating; reinsertion worked.
3. Hold Volume Down, press Power, then connect USB. A blank screen alone does not prove FEL entry.
4. On Windows, check usbipd list and attach the FEL device to WSL as described in [Windows/WSL2 setup](windows-wsl2.md).
5. In Linux:

       sudo xfel version
       cd ~/A523-root/tools
       sudo bash emmc-tool.sh info
       sudo bash emmc-tool.sh gpt

Expected xfel identification: AWUSBFEX ID=0x00189000(A523/A527/T527/MR527). The USB VID:PID in FEL was 1f3a:efe8. A stock Android boot or fastboot device means the procedure did not enter FEL. On a functioning Android system, adb reboot efex is also worth trying, but it is not a recovery path when Android cannot boot.

Remove the card and cold boot normally. Repeat the SD procedure and verify that info and gpt still work before changing internal storage. Keep the card available during the entire rooting process.

## Factory TOC0 is not the recovery image

On the tested A10 Pro, sector 16 of the original eMMC starts with TOC0.GLH; its declared size is 98304 bytes (96 KiB). The additive checksum matched, although mkimage -l reported a firmware-digest error on this factory container. That alone does not establish corruption. The factory image boots the normal signed chain; it is not the tiny FEL-entry payload. Do not modify or replace it on the internal eMMC.

The recovery card is an independently generated temporary boot image; it does not require overwriting the factory TOC0.
