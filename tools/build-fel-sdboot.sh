#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Build a temporary FEL recovery image from the upstream sunxi-tools payload.
# This script does not write to physical disks.
set -euo pipefail
umask 077
if [ "$#" != 2 ]; then
    echo "Usage: bash $0 /path/to/sunxi-tools /path/to/new-output-directory" >&2
    exit 2
fi
src=$(realpath "$1")
out=$(realpath -m "$2")
[ -f "$src/fel-sdboot.S" ] || { echo "Missing $src/fel-sdboot.S" >&2; exit 1; }
for cmd in arm-none-eabi-as arm-none-eabi-ld arm-none-eabi-objcopy openssl mkimage dd truncate cmp; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd" >&2; exit 1; }
done
# Refuse to reuse an existing directory or overwrite a signing key.
mkdir "$out"
cd "$out"
arm-none-eabi-as -march=armv7-a -o fel-sdboot.o "$src/fel-sdboot.S"
arm-none-eabi-ld -Ttext=0x44000 --entry=0x44000 -o fel-sdboot.elf fel-sdboot.o
arm-none-eabi-objcopy -O binary fel-sdboot.elf fel-sdboot.bin
openssl genrsa -out root_key.pem 2048
mkimage -A arm -T sunxi_toc0 -a 0x44000 -d fel-sdboot.bin fel-sdboot-a523.toc0
mkimage -l fel-sdboot-a523.toc0
size=$(stat -c%s fel-sdboot-a523.toc0)
(( size > 0 && size % 512 == 0 && size <= 16*1024*1024-8192 ))
truncate -s 16M fel-recovery-sd.img
dd if=fel-sdboot-a523.toc0 of=fel-recovery-sd.img bs=512 seek=16 conv=notrunc status=none
dd if=fel-recovery-sd.img bs=512 skip=16 count=$((size/512)) status=none | cmp - fel-sdboot-a523.toc0
sha256sum fel-sdboot.bin fel-sdboot-a523.toc0 fel-recovery-sd.img > SHA256SUMS.txt
git -C "$src" rev-parse HEAD > sunxi-tools-commit.txt 2>/dev/null || echo unknown > sunxi-tools-commit.txt
echo "Built $out/fel-recovery-sd.img. Use a raw image writer on a spare microSD card."
echo "The generated private key stays local; do not publish it."
