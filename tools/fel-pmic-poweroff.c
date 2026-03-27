/*
 * fel-pmic-poweroff.c -- Full PMIC power-off for Allwinner A523/T527 + AXP717
 *
 * Copyright (c) 2026 Contributors
 * SPDX-License-Identifier: MIT
 *
 * Purpose: Force a COMPLETE power-off (all rails cut) via the AXP717 PMIC
 * to clear TrustZone TEE state stored in Secure SRAM that survives normal
 * power-button resets. Equivalent to battery disconnect.
 *
 * Architecture:
 *   - A523 SoC connects to AXP717 PMIC via R_TWI (I2C) on PL0/PL1
 *   - R_TWI base address: 0x07081400
 *   - AXP717 I2C address: 0x34 (7-bit, confirmed by I2C scan)
 *   - Power-off register: 0x27, bit 0 = soft power-off
 *   - PRCM I2C gate/reset: 0x07010000 + 0x19C
 *
 * Shutdown sequence (from AXP717/AXP2202 datasheet):
 *   1. Mask all PMIC interrupts (regs 0x40-0x44 = 0x00)
 *   2. Clear all interrupt status (regs 0x48-0x4C = 0xFF)
 *   3. Configure shutdown sources (reg 0x22 = 0x0A)
 *   4. Trigger soft power-off (reg 0x27 = 0x01)
 *
 * After execution, the device should be completely dead (all rails off).
 * Press power button to cold-boot (TEE state cleared from Secure SRAM).
 *
 * Memory map:
 *   0x20000 (SRAM_A2)  Code (loaded by xfel)
 *   0x58000            Stack (grows down)
 *
 * Status via RTC_GP registers (0x07090100 + n*4):
 *   GP0  state     0x01=init, 0x02=twi_ok, 0x03=pmic_found,
 *                  0x04=irq_masked, 0x05=poweroff_sent, 0xEE=error
 *   GP1  error     I2C status register value on error, or PMIC chip ID
 *   GP2  diag      Last TWI status, or phase that failed
 *   GP3  diag2     Extra debug info
 *
 * Build:
 *   arm-none-eabi-gcc -nostdlib -nostartfiles -ffreestanding -O2 \
 *     -march=armv7-a -Wl,-Ttext=0x20000 -o fel-pmic-poweroff.elf fel-pmic-poweroff.c
 *   arm-none-eabi-objcopy -O binary fel-pmic-poweroff.elf fel-pmic-poweroff.bin
 *
 * Usage:
 *   1. Enter FEL mode (Vol Down + Power, or SD card method)
 *   2. xfel write 0x20000 fel-pmic-poweroff.bin && xfel exec 0x20000
 *   3. Device powers off completely (all LEDs off, no charging LED)
 *   4. Wait 10 seconds, then press power button for cold boot
 *
 * Probe mode (read-only, no power off):
 *   printf '\xFF\x00\x00\x00' > /tmp/probe.bin
 *   xfel write 0x07090100 /tmp/probe.bin
 *   xfel write 0x20000 fel-pmic-poweroff.bin && xfel exec 0x20000
 *   # Read GP0-GP3 for PMIC status without triggering shutdown.
 */

/* --- Register helpers --- */
#define dmb()           __asm__ volatile("dmb" ::: "memory")
#define dsb()           __asm__ volatile("dsb" ::: "memory")
#define writel(v, a)    do { dsb(); (*(volatile unsigned int *)(a) = (v)); dsb(); } while(0)
#define readl(a)        ({ dsb(); unsigned int __v = (*(volatile unsigned int *)(a)); dsb(); __v; })
#define setbits(a, v)   writel(readl(a) | (v), (a))
#define clrbits(a, v)   writel(readl(a) & ~(v), (a))
#define BIT(x)          (1u << (x))

/* --- Status output via RTC General Purpose registers --- */
#define RTC_GP(n)       (0x07090100 + (n)*4)

/* --- Base addresses --- */
#define PRCM            0x07010000
#define R_PIO           0x07022000      /* R_PINCTRL for PL bank */
#define R_TWI           0x07081400      /* R_I2C0 (MVTWSI) */

/* --- PRCM clock gate/reset for R_TWI --- */
#define PRCM_TWI_BGR    (PRCM + 0x19C)  /* I2C bus gate + reset */
#define PRCM_TWI_GATE   BIT(0)          /* Bus clock gating */
#define PRCM_TWI_RESET  BIT(16)         /* Bus reset de-assert */

/* --- R_PIO: PL0 and PL1 pin function (R_TWI SCL/SDA) --- */
#define PL_CFG0         (R_PIO + 0x00)
#define PL_PULL0        (R_PIO + 0x24)

/* --- MVTWSI (I2C controller) register offsets --- */
#define TWI_ADDR        (R_TWI + 0x00)
#define TWI_XADDR       (R_TWI + 0x04)
#define TWI_DATA        (R_TWI + 0x08)
#define TWI_CTRL        (R_TWI + 0x0C)
#define TWI_STAT        (R_TWI + 0x10)
#define TWI_BAUD        (R_TWI + 0x14)
#define TWI_SRST        (R_TWI + 0x18)

/* --- TWI Control register bits --- */
#define TWI_CTL_ACK     BIT(2)
#define TWI_CTL_IFLG    BIT(3)    /* write-1-to-clear on sun6i+ */
#define TWI_CTL_STOP    BIT(4)
#define TWI_CTL_START   BIT(5)
#define TWI_CTL_EN      BIT(6)
#define TWI_CTL_INTEN   BIT(7)

#define TWI_CTL_CLR_IFLG  TWI_CTL_IFLG

/* --- TWI Status register values --- */
#define TWI_STAT_START      0x08
#define TWI_STAT_RSTART     0x10
#define TWI_STAT_ADDR_W_ACK 0x18
#define TWI_STAT_DATA_W_ACK 0x28
#define TWI_STAT_ADDR_R_ACK 0x40
#define TWI_STAT_DATA_R_ACK 0x50
#define TWI_STAT_DATA_R_NAK 0x58
#define TWI_STAT_IDLE       0xF8

/* --- AXP717 PMIC --- */
#define AXP717_I2C_ADDR     0x34    /* 7-bit I2C address */
#define AXP717_ADDR_W       (AXP717_I2C_ADDR << 1)
#define AXP717_ADDR_R       ((AXP717_I2C_ADDR << 1) | 1)

/* Key AXP717 registers */
#define AXP717_CHIP_ID      0x03
#define AXP717_PWROFF_EN    0x22
#define AXP717_SOFT_PWROFF  0x27
#define AXP717_IRQ0_EN      0x40
#define AXP717_IRQ1_EN      0x41
#define AXP717_IRQ2_EN      0x42
#define AXP717_IRQ3_EN      0x43
#define AXP717_IRQ4_EN      0x44
#define AXP717_IRQ0_STATE   0x48
#define AXP717_IRQ1_STATE   0x49
#define AXP717_IRQ2_STATE   0x4A
#define AXP717_IRQ3_STATE   0x4B
#define AXP717_IRQ4_STATE   0x4C


/* === Timing helpers === */
static void delay(volatile unsigned int n) { while(n--) __asm__ volatile("nop"); }
static void udelay(unsigned int us) { delay(us * 24); }  /* ~24 cycles/us at 24MHz */

/* === TWI (I2C) low-level functions === */

static unsigned int twi_wait(void)
{
    int timeout = 100000;
    while (timeout-- > 0) {
        unsigned int ctrl = readl(TWI_CTRL);
        if (ctrl & TWI_CTL_IFLG) {
            delay(10);
            return readl(TWI_STAT);
        }
        delay(1);
    }
    return 0;
}

static int twi_start(unsigned int expected)
{
    writel(TWI_CTL_EN | TWI_CTL_START | TWI_CTL_CLR_IFLG, TWI_CTRL);
    unsigned int stat = twi_wait();
    if (stat != expected) {
        writel(stat, RTC_GP(2));
        return -1;
    }
    return 0;
}

static int twi_send(unsigned char byte, unsigned int expected)
{
    writel(byte, TWI_DATA);
    writel(TWI_CTL_EN | TWI_CTL_CLR_IFLG, TWI_CTRL);
    unsigned int stat = twi_wait();
    if (stat != expected) {
        writel(stat, RTC_GP(2));
        return -1;
    }
    return 0;
}

static int twi_recv_nak(void)
{
    writel(TWI_CTL_EN | TWI_CTL_CLR_IFLG, TWI_CTRL);
    unsigned int stat = twi_wait();
    if (stat != TWI_STAT_DATA_R_NAK) {
        writel(stat, RTC_GP(2));
        return -1;
    }
    return readl(TWI_DATA) & 0xFF;
}

static void twi_stop(void)
{
    writel(TWI_CTL_EN | TWI_CTL_STOP | TWI_CTL_CLR_IFLG, TWI_CTRL);
    int timeout = 10000;
    while (timeout-- > 0) {
        if (readl(TWI_STAT) == TWI_STAT_IDLE)
            break;
        delay(1);
    }
}

static int axp717_write(unsigned char reg, unsigned char val)
{
    if (twi_start(TWI_STAT_START) < 0) return -1;
    if (twi_send(AXP717_ADDR_W, TWI_STAT_ADDR_W_ACK) < 0) { twi_stop(); return -1; }
    if (twi_send(reg, TWI_STAT_DATA_W_ACK) < 0) { twi_stop(); return -1; }
    if (twi_send(val, TWI_STAT_DATA_W_ACK) < 0) { twi_stop(); return -1; }
    twi_stop();
    return 0;
}

static int axp717_read(unsigned char reg)
{
    if (twi_start(TWI_STAT_START) < 0) return -1;
    if (twi_send(AXP717_ADDR_W, TWI_STAT_ADDR_W_ACK) < 0) { twi_stop(); return -1; }
    if (twi_send(reg, TWI_STAT_DATA_W_ACK) < 0) { twi_stop(); return -1; }
    writel(TWI_CTL_EN | TWI_CTL_START | TWI_CTL_CLR_IFLG, TWI_CTRL);
    if (twi_wait() != TWI_STAT_RSTART) { twi_stop(); return -1; }
    if (twi_send(AXP717_ADDR_R, TWI_STAT_ADDR_R_ACK) < 0) { twi_stop(); return -1; }
    int val = twi_recv_nak();
    twi_stop();
    return val;
}

static int twi_init(void)
{
    /* Enable R_TWI clock gate and de-assert reset */
    setbits(PRCM_TWI_BGR, PRCM_TWI_GATE | PRCM_TWI_RESET);
    udelay(100);

    /* Configure PL0=SCL, PL1=SDA (function 2 = R_TWI) */
    unsigned int cfg = readl(PL_CFG0);
    cfg &= ~0xFF;
    cfg |= (2 << 0) | (2 << 4);
    writel(cfg, PL_CFG0);

    /* Set pull-ups on PL0/PL1 */
    unsigned int pull = readl(PL_PULL0);
    pull &= ~0x0F;
    pull |= (1 << 0) | (1 << 2);
    writel(pull, PL_PULL0);
    udelay(10);

    /* Reset TWI controller */
    writel(0, TWI_SRST);
    udelay(20000);

    /* Set baud rate ~100kHz: 24MHz / (10 * 12 * 2) = 100kHz */
    writel(0x59, TWI_BAUD);
    udelay(100);

    /* Enable TWI */
    writel(TWI_CTL_EN, TWI_CTRL);
    udelay(100);

    return 0;
}


/* === Entry point === */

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
    int val;

    /* Check if this is probe-only mode (GP0 == 0xFF means read-only) */
    int probe_only = (readl(RTC_GP(0)) == 0xFF);

    /* Phase 1: Initialize TWI */
    writel(0x01, RTC_GP(0));
    writel(0, RTC_GP(1));
    writel(0, RTC_GP(2));
    writel(0, RTC_GP(3));

    twi_init();
    writel(0x02, RTC_GP(0));  /* TWI ok */

    /* Phase 2: Probe AXP717 */
    val = axp717_read(AXP717_CHIP_ID);
    if (val < 0) {
        writel(0xEE, RTC_GP(0));
        writel(0x02, RTC_GP(3));
        return;
    }
    writel((unsigned int)val, RTC_GP(1));  /* chip ID */
    writel(0x03, RTC_GP(0));  /* PMIC found */

    val = axp717_read(AXP717_SOFT_PWROFF);
    if (val >= 0)
        writel((unsigned int)val, RTC_GP(3));

    /* Probe-only mode: read registers and return without power off */
    if (probe_only) {
        val = axp717_read(AXP717_PWROFF_EN);
        writel((unsigned int)(val >= 0 ? val : 0xFFFF), RTC_GP(2));
        writel(0xBB, RTC_GP(0));  /* probe complete */
        return;
    }

    /* Phase 3: Mask all PMIC interrupts */
    axp717_write(AXP717_IRQ0_EN, 0x00);
    axp717_write(AXP717_IRQ1_EN, 0x00);
    axp717_write(AXP717_IRQ2_EN, 0x00);
    axp717_write(AXP717_IRQ3_EN, 0x00);
    axp717_write(AXP717_IRQ4_EN, 0x00);

    /* Phase 4: Clear all interrupt status */
    axp717_write(AXP717_IRQ0_STATE, 0xFF);
    axp717_write(AXP717_IRQ1_STATE, 0xFF);
    axp717_write(AXP717_IRQ2_STATE, 0xFF);
    axp717_write(AXP717_IRQ3_STATE, 0xFF);
    axp717_write(AXP717_IRQ4_STATE, 0xFF);

    writel(0x04, RTC_GP(0));  /* IRQs masked */

    /* Phase 5: Configure shutdown sources */
    axp717_write(AXP717_PWROFF_EN, 0x0A);
    udelay(1000);

    /* Phase 6: TRIGGER FULL POWER OFF
     * This cuts ALL power rails including standby power.
     * All SRAM contents (including Secure SRAM / TEE state) are lost. */
    writel(0x05, RTC_GP(0));  /* poweroff sent */
    axp717_write(AXP717_SOFT_PWROFF, 0x01);

    /* Should never reach here -- PMIC cuts power within milliseconds */
    udelay(500000);

    writel(0xEE, RTC_GP(0));
    writel(0x06, RTC_GP(3));  /* still alive after poweroff */

    /* Fallback: read-modify-write */
    val = axp717_read(AXP717_SOFT_PWROFF);
    if (val >= 0)
        axp717_write(AXP717_SOFT_PWROFF, (unsigned char)(val | 0x01));

    /* Try older AXP off_ctrl method */
    axp717_write(0x32, 0x80);

    while(1) { __asm__ volatile("wfi"); }
}
