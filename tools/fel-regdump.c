/*
 * fel-regdump.c -- Dump DRAM CTL + PHY registers to SRAM for xfel readout
 *
 * Copyright (c) 2026 Contributors
 * SPDX-License-Identifier: MIT
 *
 * Runs via FEL after DRAM initialization (either xfel ddr or custom init).
 * Reads key DRAM controller and PHY registers and stores them in SRAM
 * for retrieval by the host.
 *
 * This tool is useful for:
 *   - Comparing DRAM register values between devices
 *   - Verifying DRAM training results
 *   - Extracting timing parameters for U-Boot SPL development
 *
 * Layout at 0x28000 (between code and stack):
 *   [0x000]: magic 0xDDDD0001
 *   [0x004]: count of register entries
 *   [0x008+]: pairs of (address, value) -- 4 bytes each
 *
 * Build:
 *   arm-none-eabi-gcc -nostdlib -nostartfiles -ffreestanding -O2 \
 *     -march=armv7-a -Wl,-Ttext=0x20000 -o fel-regdump.elf fel-regdump.c
 *   arm-none-eabi-objcopy -O binary fel-regdump.elf fel-regdump.bin
 *
 * Usage:
 *   xfel ddr                                    # init DRAM first
 *   xfel write 0x20000 fel-regdump.bin && xfel exec 0x20000
 *   xfel read 0x28000 4096 regdump.bin          # retrieve results
 *   # Parse: first 4 bytes = magic, next 4 = count, then (addr,val) pairs
 */
#define writel(v, a)  (*(volatile unsigned int *)(a) = (v))
#define readl(a)      (*(volatile unsigned int *)(a))
#define RTC_GP(n)     (0x07090100 + (n)*4)
#define DUMP_BASE     0x00028000

void __attribute__((noinline)) work(void);
void __attribute__((naked)) main(void) {
    __asm__ volatile("ldr sp, =0x00058000\n" "push {lr}\n" "bl work\n" "pop {lr}\n" "bx lr\n");
}

void __attribute__((noinline)) work(void) {
    volatile unsigned int *out = (volatile unsigned int *)DUMP_BASE;
    unsigned int count = 0;
    int i;

    *out++ = 0xDDDD0001;  /* magic */
    out++;  /* skip count slot, fill later */

    /* DRAM Controller registers (0x03130000) */
    static const unsigned int ctl_offsets[] = {
        /* Core config */
        0x000, 0x004, 0x00C, 0x010, 0x014, 0x030, 0x038, 0x060, 0x064,
        /* DRAMTMG 0-14 (timing) */
        0x100, 0x104, 0x108, 0x10C, 0x110, 0x114, 0x118, 0x120,
        0x124, 0x128, 0x12C, 0x130, 0x134, 0x138,
        /* INIT */
        0x0D0, 0x0D4, 0x0D8, 0x0DC, 0x0E0, 0x0EC, 0x0F0,
        /* Rank, DFI */
        0x0F4, 0x180, 0x190, 0x194, 0x1A0, 0x1B0, 0x1BC, 0x1C0,
        /* Address map */
        0x200, 0x204, 0x208, 0x20C, 0x210, 0x214, 0x218, 0x21C, 0x220,
        /* ODT */
        0x240, 0x244,
        /* Scheduler */
        0x250, 0x254, 0x264, 0x270,
        /* Ports */
        0x490, 0x4F0, 0x4F4, 0x540,
    };
    for (i = 0; i < (int)(sizeof(ctl_offsets)/sizeof(ctl_offsets[0])); i++) {
        *out++ = 0x03130000 + ctl_offsets[i];
        *out++ = readl(0x03130000 + ctl_offsets[i]);
        count++;
    }

    /* DRAM PHY registers (0x03140000) */
    static const unsigned int phy_offsets[] = {
        /* General config */
        0x000, 0x004, 0x008, 0x00C, 0x010, 0x014,
        /* DQ remap */
        0x054, 0x058, 0x05C, 0x060, 0x064, 0x068, 0x06C, 0x070,
        /* Training/control */
        0x038, 0x044, 0x048, 0x084, 0x094, 0x0A0, 0x0A8, 0x0AC,
        0x0C0, 0x0D0, 0x0F4,
        /* Byte lane 0 */
        0x300, 0x304, 0x308,
        /* Byte lane 1 */
        0x480, 0x484, 0x488,
        /* Byte lane 2 */
        0x600, 0x604, 0x608,
        /* Byte lane 3 */
        0x780, 0x784, 0x788,
        /* Cal/training status */
        0x20C,
        /* Write training regs */
        0x134, 0x138, 0x190, 0x198, 0x19C, 0x1A0,
        0x8E0, 0xAE0,
    };
    for (i = 0; i < (int)(sizeof(phy_offsets)/sizeof(phy_offsets[0])); i++) {
        *out++ = 0x03140000 + phy_offsets[i];
        *out++ = readl(0x03140000 + phy_offsets[i]);
        count++;
    }

    /* COM registers (DRAM common) */
    *out++ = 0x03120008; *out++ = readl(0x03120008); count++;
    *out++ = 0x03120020; *out++ = readl(0x03120020); count++;

    /* Write count */
    *(volatile unsigned int *)(DUMP_BASE + 4) = count;

    writel(count, RTC_GP(0));
    writel(0xDD, RTC_GP(6));  /* done marker */
}
