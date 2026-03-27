/*
 * fel-i2c-scan.c -- Scan R_TWI (I2C) bus for all devices on Allwinner A523/T527
 *
 * Copyright (c) 2026 Contributors
 * SPDX-License-Identifier: MIT
 *
 * Scans the R_TWI bus (used for PMIC communication) and reports which
 * 7-bit addresses respond with ACK. Useful for discovering PMIC addresses
 * and other I2C peripherals on the board.
 *
 * On the KT1016 (863C board), this discovers:
 *   - AXP717 at 0x34 (primary PMIC)
 *   - AXP323 at 0x36 (secondary PMIC)
 *
 * Results in RTC_GP registers:
 *   GP0 = 0xAA (scan complete) or 0xEE (TWI init failed)
 *   GP1 = bitmap of addresses 0x30-0x37 (bit 0=0x30, bit 7=0x37)
 *   GP2 = bitmap of addresses 0x38-0x3F
 *   GP3 = bitmap of addresses 0x20-0x27
 *   GP4 = bitmap of addresses 0x48-0x4F
 *   GP5 = total devices found
 *   GP6 = first responding address
 *
 * Build:
 *   arm-none-eabi-gcc -nostdlib -nostartfiles -ffreestanding -O2 \
 *     -march=armv7-a -Wl,-Ttext=0x20000 -o fel-i2c-scan.elf fel-i2c-scan.c
 *   arm-none-eabi-objcopy -O binary fel-i2c-scan.elf fel-i2c-scan.bin
 *
 * Usage:
 *   xfel write 0x20000 fel-i2c-scan.bin && xfel exec 0x20000
 *   # Read results from RTC_GP registers:
 *   xfel read32 0x07090100   # GP0 = status
 *   xfel read32 0x07090114   # GP5 = device count
 *   xfel read32 0x07090118   # GP6 = first address
 */

#define writel(v, a)     (*(volatile unsigned int *)(a) = (v))
#define readl(a)         (*(volatile unsigned int *)(a))
#define setbits(a, v)    writel(readl(a) | (v), (a))
#define clrbits(a, v)    writel(readl(a) & ~(v), (a))
#define BIT(x)           (1u << (x))
#define RTC_GP(n)        (0x07090100 + (n)*4)

/* R_TWI (I2C) controller */
#define TWI_BASE    0x07081400
#define TWI_ADDR    (TWI_BASE + 0x00)
#define TWI_XADDR   (TWI_BASE + 0x04)
#define TWI_DATA    (TWI_BASE + 0x08)
#define TWI_CTRL    (TWI_BASE + 0x0C)
#define TWI_STAT    (TWI_BASE + 0x10)
#define TWI_BAUD    (TWI_BASE + 0x14)
#define TWI_SRST    (TWI_BASE + 0x18)

/* PRCM clock/reset control */
#define PRCM_BASE   0x07010000
#define PRCM_TWI_BGR (PRCM_BASE + 0x19C)

/* R_PIO (PL bank pinctrl) */
#define PIO_BASE    0x07022000

/* TWI control bits */
#define TWI_CTL_ACK     BIT(2)
#define TWI_CTL_IFLG    BIT(3)
#define TWI_CTL_STP     BIT(4)
#define TWI_CTL_STA     BIT(5)
#define TWI_CTL_ENAB    BIT(6)

/* TWI status codes */
#define TWI_STAT_START      0x08
#define TWI_STAT_RSTART     0x10
#define TWI_STAT_ADDR_W_ACK 0x18
#define TWI_STAT_ADDR_W_NAK 0x20
#define TWI_STAT_ADDR_R_ACK 0x40
#define TWI_STAT_ADDR_R_NAK 0x48

static void delay(volatile unsigned int n) {
    while (n--) __asm__ volatile("");
}

static int twi_wait_flag(int timeout) {
    while (timeout-- > 0) {
        if (readl(TWI_CTRL) & TWI_CTL_IFLG)
            return 1;
        delay(10);
    }
    return 0;
}

static void twi_init(void) {
    /* Enable R_TWI clock and deassert reset */
    writel(BIT(16) | BIT(0), PRCM_TWI_BGR);
    delay(100);

    /* Configure PL0=SCL, PL1=SDA (function 2) */
    unsigned int cfg = readl(PIO_BASE + 0x00);
    cfg &= ~0xFF;
    cfg |= 0x22;
    writel(cfg, PIO_BASE + 0x00);

    /* Set pull-up on PL0, PL1 */
    unsigned int pull = readl(PIO_BASE + 0x1C);
    pull &= ~0x0F;
    pull |= 0x05;
    writel(pull, PIO_BASE + 0x1C);

    /* Soft reset TWI */
    writel(1, TWI_SRST);
    delay(100);

    /* Set baud rate ~100kHz */
    writel((2 << 3) | 5, TWI_BAUD);

    /* Enable TWI */
    writel(TWI_CTL_ENAB, TWI_CTRL);
    delay(100);
}

/* Try to address a device at 7-bit addr. Returns 1=ACK, 0=NACK/timeout */
static int twi_probe(unsigned int addr7) {
    /* Send START */
    writel(TWI_CTL_ENAB | TWI_CTL_STA | TWI_CTL_IFLG, TWI_CTRL);
    if (!twi_wait_flag(1000))
        return 0;

    unsigned int stat = readl(TWI_STAT);
    if (stat != TWI_STAT_START && stat != TWI_STAT_RSTART) {
        writel(TWI_CTL_ENAB | TWI_CTL_STP | TWI_CTL_IFLG, TWI_CTRL);
        delay(100);
        return 0;
    }

    /* Send address byte (write mode) */
    writel((addr7 << 1), TWI_DATA);
    writel(TWI_CTL_ENAB | TWI_CTL_IFLG, TWI_CTRL);
    if (!twi_wait_flag(1000)) {
        writel(TWI_CTL_ENAB | TWI_CTL_STP | TWI_CTL_IFLG, TWI_CTRL);
        delay(100);
        return 0;
    }

    stat = readl(TWI_STAT);

    /* Send STOP regardless */
    writel(TWI_CTL_ENAB | TWI_CTL_STP | TWI_CTL_IFLG, TWI_CTRL);
    delay(200);

    return (stat == TWI_STAT_ADDR_W_ACK) ? 1 : 0;
}

void __attribute__((noinline)) work(void);

void __attribute__((naked)) main(void) {
    __asm__ volatile(
        "ldr sp, =0x00058000\n"
        "push {lr}\n"
        "bl work\n"
        "pop {lr}\n"
        "bx lr\n"
    );
}

void __attribute__((noinline)) work(void) {
    /* Clear GP registers */
    for (int i = 0; i < 8; i++)
        writel(0, RTC_GP(i));

    writel(0x01, RTC_GP(0));  /* Init started */

    twi_init();

    writel(0x02, RTC_GP(0));  /* TWI initialized */

    unsigned int found = 0;
    unsigned int first_addr = 0;
    unsigned int bitmap_30_37 = 0;
    unsigned int bitmap_38_3f = 0;
    unsigned int bitmap_20_27 = 0;
    unsigned int bitmap_48_4f = 0;

    /* Scan all standard 7-bit addresses (0x03-0x77) */
    for (unsigned int addr = 0x03; addr <= 0x77; addr++) {
        if (twi_probe(addr)) {
            found++;
            if (first_addr == 0) first_addr = addr;

            if (addr >= 0x30 && addr <= 0x37)
                bitmap_30_37 |= BIT(addr - 0x30);
            else if (addr >= 0x38 && addr <= 0x3F)
                bitmap_38_3f |= BIT(addr - 0x38);
            else if (addr >= 0x20 && addr <= 0x27)
                bitmap_20_27 |= BIT(addr - 0x20);
            else if (addr >= 0x48 && addr <= 0x4F)
                bitmap_48_4f |= BIT(addr - 0x48);
        }
    }

    writel(0xAA, RTC_GP(0));         /* Scan complete */
    writel(bitmap_30_37, RTC_GP(1)); /* AXP PMICs likely here (0x34, 0x36) */
    writel(bitmap_38_3f, RTC_GP(2));
    writel(bitmap_20_27, RTC_GP(3));
    writel(bitmap_48_4f, RTC_GP(4));
    writel(found, RTC_GP(5));
    writel(first_addr, RTC_GP(6));
}
