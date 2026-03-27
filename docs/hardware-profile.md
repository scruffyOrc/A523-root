# KT1016 Hardware Profile

Hardware specifications for the Jeazans KT1016 tablet (863C board), extracted via root access after Magisk installation.

## SoC

| Property | Value |
|----------|-------|
| Compatible | `allwinner,a523`, `arm,sun55iw3p1` |
| Model | `sun55iw3` |
| Board | `A523 A523-PRO2-AXP717C` |
| Hardware | `sun55iw3p1` |
| Platform | `saturn` |
| CPU | 8x Cortex-A55 (part 0xd05, implementer 0x41, variant 0x2) |
| CPU max freq | 1416 MHz |
| CPU freq table | 408, 672, 792, 936, 1008, 1104, 1224, 1320, 1416 MHz |
| GPU | Mali-G68 (Valhall) at 0x01800000, driver r40p0 |
| NPU | Present (has thermal zone) |
| Features | fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid asimdrdm lrcpc dcpop asimddp |

## Memory

| Property | Value |
|----------|-------|
| Total RAM | 3 GB |
| Memory base | 0x40000000 |
| Memory size | 0xC0000000 (3221225472 bytes) |
| DRAM type | LPDDR4 (type 7) |
| DRAM clock | 696 MHz |
| CMA | 8 MB |

## DRAM Parameters (from /proc/device-tree/dram/)

96 parameters extracted from device tree. These are populated by boot0 during DRAM initialization and represent the actual trained values for this specific board.

| Index | Hex Value | Description |
|-------|-----------|-------------|
| 00 | 0x000002B8 | dram_clk = 696 MHz |
| 01 | 0x00000007 | dram_type = 7 (LPDDR4) |
| 02 | 0x07070707 | per-channel/rank config |
| 03 | 0x18181818 | timing param |
| 04 | 0x00001818 | timing param |
| 05 | 0x68686868 | drive strength (0x68 per byte lane) |
| 06 | 0x000030FA | dram_zq |
| 07 | 0x0C007000 | dram_odt/impedance config |
| 08 | 0x00000000 | (zero) |
| 09 | 0x00000083 | dram_para1 (ranks/banks) |
| 10 | 0x0000001C | dram_para2 |
| 11 | 0x00000001 | (flag) |
| 12-21 | 0x00000000 | (zeros) |
| 22 | 0x80807880 | PHY training: DX0-3 read DQS delay |
| 23 | 0x80000000 | PHY training |
| 24 | 0x00000000 | PHY training |
| 25 | 0x007E0000 | PHY training |
| 26 | 0x00B40000 | PHY training |
| 27 | 0x882F777A | PHY training: write leveling results |
| 28 | 0x62686467 | PHY training: write leveling results |
| 29 | 0x2B311B2C | PHY training: gate training results |
| 30 | 0x00016421 | PHY training: gate training results |
| 31 | 0x50505050 | PHY training: read DQS |
| 32-39 | (training) | PHY read/write data eye training |
| 40-47 | (training) | PHY VREF / ZQ calibration |
| 48-95 | 0x00000000 | (zeros -- reserved/unused) |

## eMMC

| Property | Value |
|----------|-------|
| CID | df0118534341363447107fef94043b3d |
| Name | SCA64G |
| Manufacturer | 0xDF (Longsys/FORESEE) |
| Date | 03/2024 |
| Size | 64 GB |
| Life time | 0x01 0x01 (0-10% used) |
| Pre-EOL | 0x01 (Normal) |
| FW revision | 0x100090913002b000 |
| PARTITION_CONFIG | 0x00 (factory default) |

## Dual PMIC Configuration

Discovered via bare-metal I2C scan from FEL mode:

| PMIC | I2C Address | Role |
|------|-------------|------|
| AXP717 | 0x34 | Primary: CPU, GPU, DRAM, IO rails |
| AXP323 | 0x36 | Secondary: Big cores, MIPI |

Connected via R_TWI (I2C) at 0x07081400 on PL0/PL1 pins.

## Thermal Zones

| Zone | Temperature (idle) |
|------|-------------------|
| cpul_thermal_zone | 44.4 C |
| cpub_thermal_zone | 44.9 C |
| gpu_thermal_zone | 42.7 C |
| npu_thermal_zone | 42.9 C |
| ddr_thermal_zone | 46.5 C |
| axp2202-battery | 29.5 C |
| axp2202-usb | 43.9 C |

## U-Boot

| Property | Value |
|----------|-------|
| Version | 2018.07 (Allwinner fork, ARM32 Thumb-2) |
| Build date | 2024-08-07 06:23:13 |
| MBR offset | 1032192 bytes (sector 2016) |
| Boot type | 2 (eMMC) |

## Android

| Property | Value |
|----------|-------|
| Build ID | 863C_V28_C10_EEA_20240807 |
| Android version | 14 |
| Security patch | 2024-06-05 |
| Kernel | 5.15.144-android13-8 |

## TOC1 Item Table (Mislabeled)

The TOC1/FIT image has deliberately misleading item names:

| TOC1 Name | Actual Content | Load Address |
|-----------|---------------|--------------|
| "optee" | BL31 / ARM Trusted Firmware | 0x48000000 |
| "u-boot" | OP-TEE (66 KB) | 0x48600000 |
| "scp" | U-Boot proper (1.2 MB, ARM32 Thumb-2) | 0x4A000000 |

## Memory Map (/proc/iomem)

```
01800000-0180ffff : GPU
02000000-020007ff : pio (pinctrl)
04020000-04020fff : sdmmc0 (SD)
04021000-04021fff : sdmmc1 (WiFi SDIO)
04022000-04022fff : sdmmc2 (eMMC)
07010000-0701022f : r_ccu (PRCM clock control)
07090000-0709031f : rtc
40000000-ffffffff : System RAM (3 GB)
  40090000-4288ffff : Kernel code
  42b00000-42dfffff : Kernel data
  b1f13000-b22fafff : Display reserved
  b6000000-bfffffff : Reserved (160 MB)
```

## Board Identification

```
Board PCB:       863C_MB_V2.8
Manufacturer:    EFERCRO (Shenzhen Yihengke Electronic Technology Co., Ltd.)
Sold as:         Jeazans KT1016, Pritom B8/M10, Teclast P85T
```

The 863C board design is shared across multiple tablet brands. Devices using this board should have compatible hardware and may be rootable with the same procedure.
