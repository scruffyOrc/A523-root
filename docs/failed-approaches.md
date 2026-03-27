# Failed Approaches: What Was Tried Before FEL eMMC

Over 10 sessions spanning several days, five distinct approaches were attempted before arriving at the SRAM-only FEL eMMC method that ultimately succeeded. Each failure provided critical knowledge that informed the next attempt. This document explains what was tried, why it failed, and what was learned -- to save others from repeating these dead ends.

## 1. U-Boot SPL via FEL with DRAM Init (Sessions 1-5)

### The Idea

Write a bare-metal DRAM initialization sequence in C, load it via FEL, initialize the full 3 GB of DRAM, then use U-Boot's UMS (USB Mass Storage) mode to expose the eMMC as a USB drive to the host.

### What Worked

- Complete LPDDR4 MCTL controller initialization running from SRAM
- PHY training passed successfully
- ZQ calibration completed
- Read operations returned valid calibration residue from DRAM

### Why It Failed

**TrustZone blocks DRAM writes at the bus fabric level.**

FEL mode runs as AArch32 Non-Secure SVC (EL1). The Allwinner SPC (Security Peripheral Controller) at the NoC/MBUS bus fabric level silently drops all write transactions to DRAM from Non-Secure masters. This was confirmed by reading the DBGCAM register (CTL+0x308), which proved the DDR controller never received any write transactions from the CPU -- the writes were being silently consumed at the bus level before reaching the memory controller.

The SPC registers themselves are in the Secure address space and cannot be reconfigured from Non-Secure code. This is a hardware-enforced security boundary that cannot be bypassed from FEL mode.

### What Was Learned

- The A523's TrustZone implementation operates at the bus fabric level (NoC/MBUS), not just at the CPU -- even if you control the DDR controller, the bus fabric drops writes before they arrive
- DBGCAM is invaluable for diagnosing whether writes reach the controller
- DRAM initialization code itself works correctly and could be useful for anyone with Secure access (e.g., if ROTPK were not burned, a self-signed TOC0 would grant EL3)

### Time Invested

~3 full sessions of DRAM timing research, register-level debugging, and iterative testing.

## 2. TOC0 SD Card Boot to Gain Secure Access (Session 5)

### The Idea

The Allwinner BROM has a "fail-open" model for TOC0: if the ROTPK (Root of Trust Public Key) is not burned into OTP fuses, the BROM will load any TOC0 image signed with any RSA key from an SD card. Build a custom TOC0 payload that writes to SPC registers to grant DRAM access, then continue with the DRAM approach.

### What Worked

- Successfully built custom TOC0 images that the BROM loaded and executed from SD
- Diagnostic code ran from the TOC0 payload and reported status via RTC_GP registers

### Why It Failed

**TOC0 payloads get Secure SVC (EL1), not EL3.**

The BROM only grants EL3 if the TOC0 signing key matches the fused ROTPK. Since the KT1016 has ROTPK burned (a production device), self-signed TOC0 payloads receive Secure EL1. From Secure EL1:

- `SCR_EL3` (Secure Configuration Register) reads succeed, confirming Secure state
- SPC register writes silently fail (requires EL3 or specific SPC master permissions)
- RMR (Reset Management Register) writes fail (requires EL3 to trigger AArch32->AArch64 switch)
- CPSR reads confirmed: `0x600001D3` = Secure SVC, EL1

### What Was Learned

- `CPSR = 0x600001D3` means Secure SVC (EL1), not EL3
- The BROM's security model is more nuanced than "TOC0 = full access"
- RMR-based AArch32->AArch64 switch requires EL3 on ARMv8
- Having Secure access is necessary but not sufficient -- the specific EL matters for SPC/RMR operations

### Time Invested

~1 session building TOC0 images and testing various diagnostic payloads.

## 3. AVB Bypass via U-Boot Binary Patching (Session 7)

### The Idea

Disassemble the stock U-Boot binary (ARM32 Thumb-2 at load address 0x4A000000), find the AVB verification function, patch it to always return success, recalculate the TOC1 checksum, and flash back. This would allow booting modified images without needing to unlock the bootloader.

### What Worked

- Successfully disassembled the full 1.2 MB U-Boot binary (~282K instructions)
- Located the AVB verify function at 0x4A007944
- Created a minimal patch: `CMP R5,#0` -> `MOVS R5,#0` (force verify result to success)
- Recalculated the TOC1 item checksum

### Why It Failed

**TOC1 has per-item RSA certificates that reject any binary modification.**

The TOC1/FIT image does not just have a single checksum -- each item (BL31, OP-TEE, U-Boot) has an individual RSA certificate. Any byte change to the U-Boot binary invalidates its RSA signature, causing the BROM to reject the entire TOC1 during verified boot. Even a single-byte patch triggers signature verification failure.

The RSA keys used for signing are the same ones burned into OTP fuses. Without the private key, creating a valid signature for a modified U-Boot is not possible.

### What Was Learned

- Allwinner's TOC1 security model uses per-item RSA, not just a single image hash
- The BROM verifies signatures before loading any TOC1 item
- Binary patching approaches are completely blocked by cryptographic verification on production devices
- The TOC1 item names are deliberately mislabeled: "optee" is actually BL31, "scp" is actually U-Boot

### Time Invested

~0.5 sessions for disassembly, patch creation, and testing.

## 4. Mali GPU CVE-2024-4610 Kernel Exploit (Research Phase)

### The Idea

The Mali GPU driver (r40p0) is confirmed vulnerable to CVE-2024-4610 (use-after-free in GPU page allocation). Exploit this from user-space ADB to gain kernel code execution, disable SELinux, and achieve root.

### What Worked

- Confirmed the Mali driver version (r40p0) is in the vulnerable range
- Found existing PoCs for related Mali CVEs (0x36's CVE-2022-38181 Pixel exploit)
- The pipe_buffer spray technique used in existing exploits bypasses kCFI and SCS

### Why It Was Abandoned

**Estimated 3-6 days of adaptation work with uncertain outcome.**

While the vulnerability is confirmed present, adapting an existing PoC requires:

1. Writing a new trigger for CVE-2024-4610 (different from CVE-2022-38181)
2. Adapting the heap spray to this specific kernel version (5.15.144)
3. Handling KASAN_HW_TAGS (though A55 lacks MTE, the config flag is set)
4. Surviving SELinux enforcing mode after gaining kernel code execution
5. Extensive testing with no kernel crash debugging (no UART/serial console)

The FEL hardware approach was estimated to be faster and more reliable.

### What Was Learned

- Software exploit paths exist but require significant development work on hardened GKI kernels
- kCFI and SCS are bypassable (existing PoCs demonstrate this) but add complexity
- Mali driver vulnerabilities are a viable fallback if hardware approaches fail
- The lack of kernel debug output (no UART) makes exploit development extremely painful

### Time Invested

~2 hours of research, no code written.

## 5. `fastboot flashing unlock` via Fastbootd (Various Sessions)

### The Idea

Use the standard Android bootloader unlock mechanism via fastboot commands.

### What Was Tried

- `adb reboot fastboot` (over WiFi ADB -- USB must be disconnected during reboot or Allwinner hijacks to efex mode)
- `fastboot flashing unlock`
- `fastboot oem unlock`
- `fastboot oem device-info`
- Various `fastboot` commands to understand capabilities

### Why It Failed

**The Allwinner bootloader ignores standard Android unlock mechanisms.**

On this device, fastbootd has severe limitations:

- `fastboot flashing unlock`: no-op (OEM Unlocking toggle is a no-op, the flag it sets is ignored)
- `fastboot oem *`: "no HAL" (no OEM command handler implemented)
- `fastboot fetch`: blocked on user builds
- `fastboot reboot`: "no HAL" (must hold power button to exit fastbootd)
- Bootloader unlock state is stored in Allwinner's proprietary Secure Storage format, not in the standard misc/frp partition

The "OEM Unlocking" toggle in Developer Settings does nothing useful -- it sets a flag that permits the `fastboot flashing unlock` command, but the bootloader does not act on that command.

### What Was Learned

- Allwinner's bootloader unlock mechanism is entirely non-standard
- The unlock state is in Secure Storage on the eMMC (sector 12288), requiring direct eMMC access to modify
- USB cable must be disconnected during reboot to fastbootd, otherwise the Allwinner bootloader hijacks the USB connection into efex mode (VID 0x1f3a:0x1010)
- Fastbootd on this device is nearly useless for anything beyond basic partition info

### Time Invested

~1 hour across multiple sessions, mostly spent discovering the USB cable timing issue.

## The Key Insight That Led to Success

After exhausting all the above approaches, the breakthrough came from inverting the problem:

> Instead of trying to initialize DRAM and write to it (blocked by TrustZone), or bypass the signed boot chain (blocked by RSA), or exploit the kernel (too much development time), **what if we never touch DRAM at all?**

The A523 BROM maps 40 KB of SRAM at 0x20000-0x58000. The SMHC2 eMMC controller supports PIO/FIFO mode, which transfers data through a 512-byte FIFO register -- no DMA buffer needed. If the entire driver (code + stack + command protocol + data buffer) fits in 40 KB of SRAM, you can read and write the eMMC directly. No DRAM. No TrustZone. No signed boot chain in the way.

This is how `fel-emmc.c` was born. See the main README for the full technical deep dive.
