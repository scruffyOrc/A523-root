# Windows / WSL2 setup

This workflow was exercised on Windows with Debian WSL2 and usbipd-win. Native Linux remains a useful alternative, especially if USB passthrough is unstable. Keep the tablet charged and attached to a reliable USB data cable; do not interrupt an eMMC write.

## Windows prerequisites

Install the official [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) and extract them. In PowerShell, change to the extracted platform-tools directory and use the explicit executable prefix:

    .\adb.exe devices
    .\adb.exe shell getprop ro.build.fingerprint
    .\adb.exe shell getprop ro.boot.slot_suffix

Enable USB debugging in Developer options and authorize the computer on the tablet. The OEM unlocking switch alone does not establish that the bootloader supports standard unlock commands.

Install USBIPD from PowerShell:

    winget install --interactive --exact dorssel.usbipd-win
    wsl --list --verbose
    wsl -d Debian

Keep the WSL distribution running. Open another PowerShell window (administrator for the bind command), put the tablet in FEL, and find it:

    usbipd list

Find the row with VID:PID 1f3a:efe8. Substitute its actual bus ID for BUSID below:

    usbipd bind --busid BUSID
    usbipd attach --wsl --hardware-id 1f3a:efe8

Binding is needed if the device shows Not shared. Attachment is needed whenever it re-enumerates and is no longer Attached. The bus ID can change across reboots. Do not attach another device at the same time by mistake.

## Debian WSL2 prerequisites

    sudo apt update
    sudo apt install --no-install-recommends git build-essential pkg-config libusb-1.0-0-dev usbutils python3 xxd gcc-arm-none-eabi binutils-arm-none-eabi u-boot-tools openssl
    git clone https://github.com/xboot/xfel.git ~/xfel
    cd ~/xfel
    make -j"$(nproc)"
    sudo make install
    git clone https://github.com/scruffyOrc/A523-root.git ~/A523-root
    cd ~/A523-root/tools
    make fel-emmc.bin

Verify USB and FEL:

    lsusb -d 1f3a:efe8
    sudo xfel version
    sudo bash emmc-tool.sh info
    sudo bash emmc-tool.sh gpt

The Makefile supports a local ARM toolchain. Docker is optional and unnecessary for this workflow. The WSL2 path uses the Linux FEL tools, not Windows fastboot, for eMMC reads and writes.

## Switching back to Android

When returning to Android, remove the SD recovery card and cold boot. Windows ADB should see the normal Android device after USB debugging authorization. If necessary, detach the old FEL attachment:

    usbipd detach --hardware-id 1f3a:efe8

When transferring the boot image to Magisk, /sdcard normally points to the tablet's emulated internal storage. No external SD card is needed for the image transfer. If /sdcard/Download is missing, unlock the screen, wait for Android storage to finish mounting, and check:

    .\adb.exe shell ls -ld /sdcard /storage/emulated/0
    .\adb.exe shell ls /storage/emulated/0/
    .\adb.exe shell mkdir -p /storage/emulated/0/Download

If it still cannot be created, stop and investigate the storage mount rather than assuming the push succeeded. An adb message indicating a file was pushed does not override a preceding remote file-creation error. Verify the exact file exists.

Use the Windows Downloads directory to exchange files with WSL. For example, in WSL, replace USER with your Windows username:

    cp ~/A10-Pro-backup/init_boot_a_original.img /mnt/c/Users/USER/Downloads/

In PowerShell, use an explicit destination filename:

    .\adb.exe push "$env:USERPROFILE\Downloads\init_boot_a_original.img" /sdcard/Download/init_boot_a_original.img
    .\adb.exe shell ls -l /sdcard/Download/init_boot_a_original.img

After Magisk patches it, list the files and pull the actual generated filename (not a shell wildcard):

    .\adb.exe shell ls /sdcard/Download/
    .\adb.exe pull /sdcard/Download/ACTUAL_MAGISK_FILENAME.img "$env:USERPROFILE\Downloads\init_boot_a_patched.img"

In WSL, copy that file into the modified-image directory. Keep the stock and modified images separate.

See [A10 Pro workflow](jeazans-a10-pro.md) for the actual flash sequence.
