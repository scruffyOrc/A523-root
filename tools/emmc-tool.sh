#!/bin/bash
#
# emmc-tool.sh -- Orchestrate eMMC read/write via FEL for Allwinner A523/T527
#
# Copyright (c) 2026 Contributors
# SPDX-License-Identifier: MIT
#
# Requires: xfel (in PATH), Docker (for build only), python3
#
# Usage:
#   ./emmc-tool.sh build                          Compile fel-emmc.c
#   ./emmc-tool.sh info                            Show eMMC CID + capacity
#   ./emmc-tool.sh read  <sector> <count> <file>   Read sectors to file
#   ./emmc-tool.sh write <sector> <file>           Write file to sectors
#   ./emmc-tool.sh gpt                             Read and display GPT table
#   ./emmc-tool.sh dump  <partition> <file>         Dump entire partition
#   ./emmc-tool.sh flash <partition> <file>         Write image to named partition
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$SCRIPT_DIR/fel-emmc.bin"
ELF="$SCRIPT_DIR/fel-emmc.elf"
SRC="$SCRIPT_DIR/fel-emmc.c"
LOAD_ADDR=0x20000
CMD_ADDR=0x2FFF0
DATA_ADDR=0x30000
MAX_SECTORS=128         # 64KB per chunk -- proven reliable at 400kHz/1-bit
SECTOR_SIZE=512
MAX_WRITE_SECTORS=64    # 32KB per write chunk -- larger chunks are slower at 400kHz
CHUNK_SIZE=$((MAX_SECTORS * SECTOR_SIZE))   # 131072

# RTC_GP register addresses for status readback
RTC_GP0=0x07090100
RTC_GP1=0x07090104
RTC_GP2=0x07090108
RTC_GP3=0x0709010C

# --- Helpers ---

die() { echo "ERROR: $*" >&2; exit 1; }

check_xfel() {
    command -v xfel >/dev/null 2>&1 || die "xfel not found in PATH"
}

check_bin() {
    [ -f "$BIN" ] || die "fel-emmc.bin not found. Run: $0 build"
}

# Write 16-byte command block to SRAM and execute
# Args: cmd sector count
run_emmc_cmd() {
    local cmd=$1 sector=$2 count=$3
    local tmpfile
    tmpfile=$(mktemp /tmp/emmc-cmd.XXXXXX)

    # Build 16-byte command block (little-endian uint32 x4)
    python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<IIII', $cmd, $sector, $count, 0))" > "$tmpfile"

    xfel write "$CMD_ADDR" "$tmpfile" >/dev/null 2>&1
    rm -f "$tmpfile"

    # Clear RTC_GP0 before exec so poll doesn't see stale 0xAA
    local clr
    clr=$(mktemp /tmp/emmc-clr.XXXXXX)
    python3 -c "import sys; sys.stdout.buffer.write(b'\x01\x00\x00\x00')" > "$clr"
    xfel write "$RTC_GP0" "$clr" >/dev/null 2>&1
    rm -f "$clr"

    xfel exec "$LOAD_ADDR" >/dev/null 2>&1
}

# Write a 32-bit value as a 4-byte little-endian file and xfel-write it
write_u32() {
    local addr=$1 val=$2 tmpfile
    tmpfile=$(mktemp /tmp/emmc-u32.XXXXXX)
    python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<I', $val))" > "$tmpfile"
    xfel write "$addr" "$tmpfile" >/dev/null 2>&1
    rm -f "$tmpfile"
}

# Read a 32-bit value from an address via xfel
read_u32() {
    local addr=$1 tmpfile val
    tmpfile=$(mktemp /tmp/emmc-r32.XXXXXX)
    xfel read "$addr" 4 "$tmpfile" >/dev/null 2>&1
    val=$(xxd -e -l 4 "$tmpfile" | awk '{print $2}')
    rm -f "$tmpfile"
    echo "0x$val"
}

# Check RTC_GP0 status, return state value
check_status() {
    read_u32 "$RTC_GP0"
}

# Upload binary (only if not already loaded)
upload_bin() {
    echo "  Uploading fel-emmc.bin..."
    xfel write "$LOAD_ADDR" "$BIN" >/dev/null 2>&1
}

# Wait for execution to complete, checking RTC_GP0
# Returns 0 if success (0xAA), 1 if error
wait_for_done() {
    local max_wait=${1:-10}
    local delay=${2:-0.5}    # initial delay before first check
    local attempt=0
    local status

    # Calibrated delay -- let eMMC operation complete before polling
    sleep "$delay"

    while [ $attempt -lt $((max_wait * 3)) ]; do
        status=$(check_status)
        case "$status" in
            0x000000aa|0x000000AA) return 0 ;;
            0x000000ee|0x000000EE) return 1 ;;
        esac
        sleep 0.1
        attempt=$((attempt + 1))
    done
    echo "  TIMEOUT waiting for completion (last status: $status)" >&2
    return 2
}

# Print error details from RTC_GP registers
print_error() {
    local gp0 gp1 gp2 gp3
    gp0=$(read_u32 "$RTC_GP0")
    gp1=$(read_u32 "$RTC_GP1")
    gp2=$(read_u32 "$RTC_GP2")
    gp3=$(read_u32 "$RTC_GP3")
    echo "  FAILED -- state=$gp0 error=$gp1 diag0=$gp2 diag1=$gp3" >&2
}

# --- Commands ---

cmd_build() {
    echo "Building fel-emmc.bin with Docker..."
    docker run --rm -v "$SCRIPT_DIR:/work" -w /work debian:bookworm bash -c '
        apt-get update -qq >/dev/null 2>&1
        apt-get install -y -qq gcc-arm-none-eabi >/dev/null 2>&1
        echo "  Compiling..."
        arm-none-eabi-gcc -nostdlib -nostartfiles -ffreestanding -O2 \
            -DSPEED_1BIT_FAST \
            -march=armv7-a -Wl,-Ttext=0x20000 \
            -o fel-emmc.elf fel-emmc.c
        arm-none-eabi-objcopy -O binary fel-emmc.elf fel-emmc.bin
        echo "  Size: $(stat -c%s fel-emmc.bin 2>/dev/null || stat -f%z fel-emmc.bin) bytes"
    '
    echo "Build complete: $BIN"
}

cmd_info() {
    check_xfel; check_bin; upload_bin

    echo "Reading eMMC card info..."
    run_emmc_cmd 3 0 0          # CMD_INFO

    if ! wait_for_done 5 0.3; then
        print_error; exit 1
    fi

    local tmpfile
    tmpfile=$(mktemp /tmp/emmc-info.XXXXXX)
    # Read CID (16 bytes) + EXT_CSD (512 bytes) = 528 bytes
    xfel read "$DATA_ADDR" 528 "$tmpfile" >/dev/null 2>&1

    echo ""
    echo "=== eMMC Card Identification (CID) ==="
    xxd -l 16 "$tmpfile"

    # Parse EXT_CSD for capacity
    # SEC_COUNT is at EXT_CSD[212:215] (4 bytes, little-endian)
    # EXT_CSD starts at offset 0x10 in our buffer
    local sec_count capacity_mb
    sec_count=$(xxd -s $((0x10 + 212)) -l 4 -e "$tmpfile" | awk '{print $2}')
    capacity_mb=$(( 0x$sec_count * 512 / 1024 / 1024 ))

    echo ""
    echo "=== Capacity ==="
    echo "  Sectors:  0x$sec_count ($((0x$sec_count)))"
    echo "  Size:     ${capacity_mb} MB ($((capacity_mb / 1024)) GB)"

    rm -f "$tmpfile"
    echo ""
    echo "Status: OK"
}

cmd_read() {
    local start_sector=$1 count=$2 outfile=$3
    check_xfel; check_bin; upload_bin

    local total_bytes=$((count * SECTOR_SIZE))
    echo "Reading $count sectors ($((total_bytes / 1024))KB) from sector $start_sector..."

    # Truncate output file
    > "$outfile"

    local offset=0
    local remaining=$count
    local chunk_num=0
    local total_chunks=$(( (count + MAX_SECTORS - 1) / MAX_SECTORS ))

    while [ $remaining -gt 0 ]; do
        local this_count=$remaining
        [ $this_count -gt $MAX_SECTORS ] && this_count=$MAX_SECTORS
        local this_bytes=$((this_count * SECTOR_SIZE))
        local current_sector=$((start_sector + offset))

        chunk_num=$((chunk_num + 1))
        printf "  Chunk %d/%d: sectors %d-%d (%dKB)... " \
            "$chunk_num" "$total_chunks" "$current_sector" \
            "$((current_sector + this_count - 1))" "$((this_bytes / 1024))"

        run_emmc_cmd 1 "$current_sector" "$this_count"

        if ! wait_for_done 15 1.0; then
            echo "FAILED"
            print_error; exit 1
        fi

        # Read data from SRAM to file
        local tmpchunk
        tmpchunk=$(mktemp /tmp/emmc-chunk.XXXXXX)
        xfel read "$DATA_ADDR" "$this_bytes" "$tmpchunk" >/dev/null 2>&1
        cat "$tmpchunk" >> "$outfile"
        rm -f "$tmpchunk"

        echo "OK"
        offset=$((offset + this_count))
        remaining=$((remaining - this_count))
    done

    local actual_size
    actual_size=$(stat -f%z "$outfile" 2>/dev/null || stat -c%s "$outfile" 2>/dev/null)
    echo ""
    echo "Done: $outfile ($actual_size bytes)"
}

cmd_write() {
    local start_sector=$1 infile=$2
    check_xfel; check_bin; upload_bin

    [ -f "$infile" ] || die "Input file not found: $infile"

    local file_size
    file_size=$(stat -f%z "$infile" 2>/dev/null || stat -c%s "$infile" 2>/dev/null)
    local total_sectors=$(( (file_size + SECTOR_SIZE - 1) / SECTOR_SIZE ))

    echo "Writing $infile ($file_size bytes, $total_sectors sectors) to sector $start_sector..."
    echo ""
    echo "  WARNING: This will overwrite eMMC data. Ctrl+C within 3s to abort."
    sleep 3

    local offset=0
    local remaining=$total_sectors
    local chunk_num=0
    local total_chunks=$(( (total_sectors + MAX_WRITE_SECTORS - 1) / MAX_WRITE_SECTORS ))

    while [ $remaining -gt 0 ]; do
        local this_count=$remaining
        [ $this_count -gt $MAX_WRITE_SECTORS ] && this_count=$MAX_WRITE_SECTORS
        local this_bytes=$((this_count * SECTOR_SIZE))
        local current_sector=$((start_sector + offset))

        chunk_num=$((chunk_num + 1))
        printf "  Chunk %d/%d: sectors %d-%d (%dKB)... " \
            "$chunk_num" "$total_chunks" "$current_sector" \
            "$((current_sector + this_count - 1))" "$((this_bytes / 1024))"

        # Extract chunk from input file and upload to SRAM data buffer
        local tmpchunk
        tmpchunk=$(mktemp /tmp/emmc-wchunk.XXXXXX)
        dd if="$infile" bs=$SECTOR_SIZE skip=$offset count=$this_count of="$tmpchunk" >/dev/null 2>&1

        # Pad last chunk to full sector size if needed
        local chunk_actual
        chunk_actual=$(stat -f%z "$tmpchunk" 2>/dev/null || stat -c%s "$tmpchunk" 2>/dev/null)
        if [ "$chunk_actual" -lt "$this_bytes" ]; then
            dd if=/dev/zero bs=1 count=$((this_bytes - chunk_actual)) >> "$tmpchunk" >/dev/null 2>&1
        fi

        xfel write "$DATA_ADDR" "$tmpchunk" >/dev/null 2>&1
        rm -f "$tmpchunk"

        # Execute write command
        run_emmc_cmd 2 "$current_sector" "$this_count"

        if ! wait_for_done 30 1.5; then
            echo "FAILED"
            print_error; exit 1
        fi

        echo "OK"
        offset=$((offset + this_count))
        remaining=$((remaining - this_count))
    done

    echo ""
    echo "Done: wrote $total_sectors sectors to eMMC starting at sector $start_sector"
}

cmd_gpt() {
    check_xfel; check_bin; upload_bin

    echo "Reading GPT partition table..."

    # Read protective MBR (sector 0) + GPT header (sector 1) + entries (sectors 2-33)
    local tmpgpt
    tmpgpt=$(mktemp /tmp/emmc-gpt.XXXXXX)

    # Read 34 sectors (GPT header + entries)
    cmd_read 0 34 "$tmpgpt"

    echo ""
    echo "=== GPT Partition Table ==="
    echo ""
    printf "%-4s  %-36s  %-12s  %-12s  %-10s  %s\n" \
        "#" "Type GUID" "First LBA" "Last LBA" "Size" "Name"
    echo "----  ------------------------------------  ------------  ------------  ----------  ----"

    # Read number of partition entries from GPT header (offset 0x250 = 512+80)
    local num_entries
    num_entries=$(xxd -s $((512 + 80)) -l 4 -e "$tmpgpt" | awk '{print $2}')
    num_entries=$((0x$num_entries))
    [ "$num_entries" -gt 128 ] && num_entries=128

    # Parse partition entries starting at offset 1024 (sector 2)
    local entry_offset=1024
    local part_num=0
    local found_partitions=()
    local max_offset=$((1024 + num_entries * 128))

    local file_size
    file_size=$(stat -f%z "$tmpgpt" 2>/dev/null || stat -c%s "$tmpgpt" 2>/dev/null)
    [ "$max_offset" -gt "$file_size" ] && max_offset="$file_size"

    while [ $entry_offset -lt "$max_offset" ]; do
        # Check if entry is empty (type GUID all zeros)
        local type_guid
        type_guid=$(xxd -s "$entry_offset" -l 16 -p "$tmpgpt")
        if [ "$type_guid" = "00000000000000000000000000000000" ]; then
            entry_offset=$((entry_offset + 128))
            continue
        fi

        part_num=$((part_num + 1))

        # Parse fields
        local first_lba last_lba name_hex name_ascii
        first_lba=$(xxd -s $((entry_offset + 32)) -l 8 -e "$tmpgpt" | awk '{print $2 $3}')
        last_lba=$(xxd -s $((entry_offset + 40)) -l 8 -e "$tmpgpt" | awk '{print $2 $3}')

        # Convert to decimal
        local fl_lo fl_hi ll_lo ll_hi
        fl_lo=$(xxd -s $((entry_offset + 32)) -l 4 -e "$tmpgpt" | awk '{print $2}')
        fl_hi=$(xxd -s $((entry_offset + 36)) -l 4 -e "$tmpgpt" | awk '{print $2}')
        ll_lo=$(xxd -s $((entry_offset + 40)) -l 4 -e "$tmpgpt" | awk '{print $2}')
        ll_hi=$(xxd -s $((entry_offset + 44)) -l 4 -e "$tmpgpt" | awk '{print $2}')

        local first_dec=$((0x$fl_lo))
        local last_dec=$((0x$ll_lo))
        local size_sectors=$((last_dec - first_dec + 1))
        local size_mb=$((size_sectors * 512 / 1024 / 1024))

        # Parse UTF-16LE name (72 bytes at offset +56)
        local name=""
        local n
        for n in $(seq 0 2 70); do
            local ch
            ch=$(xxd -s $((entry_offset + 56 + n)) -l 1 -p "$tmpgpt")
            [ "$ch" = "00" ] && break
            name="${name}$(printf "\\x$ch")"
        done

        # Format type GUID
        local tg
        tg=$(xxd -s "$entry_offset" -l 16 -p "$tmpgpt")
        local type_formatted="${tg:6:2}${tg:4:2}${tg:2:2}${tg:0:2}-${tg:10:2}${tg:8:2}-${tg:14:2}${tg:12:2}-${tg:16:4}-${tg:20:12}"

        local size_str
        if [ $size_mb -ge 1024 ]; then
            size_str="$((size_mb / 1024)).$((size_mb % 1024 * 10 / 1024)) GB"
        elif [ $size_mb -gt 0 ]; then
            size_str="${size_mb} MB"
        else
            size_str="$((size_sectors * 512 / 1024)) KB"
        fi

        printf "%-4d  %-36s  %-12d  %-12d  %-10s  %s\n" \
            "$part_num" "$type_formatted" "$first_dec" "$last_dec" "$size_str" "$name"

        # Store partition info for dump/flash commands
        found_partitions+=("$name:$first_dec:$last_dec")

        entry_offset=$((entry_offset + 128))
    done

    # Save partition table to a cache file for dump/flash commands
    local cache="$SCRIPT_DIR/.gpt-cache"
    if [ ${#found_partitions[@]} -gt 0 ]; then
        printf '%s\n' "${found_partitions[@]}" > "$cache"
    else
        > "$cache"
    fi

    echo ""
    echo "Found $part_num partitions. Cache saved to .gpt-cache"
    echo ""
    echo "To dump a partition:  $0 dump <name> <output_file>"
    echo "To flash a partition: $0 flash <name> <input_file>"
}

# Find partition by name in GPT cache, output "first_lba:last_lba"
find_partition() {
    local name=$1
    local cache="$SCRIPT_DIR/.gpt-cache"
    [ -f "$cache" ] || die "GPT cache not found. Run: $0 gpt"

    local line
    line=$(grep -i "^${name}:" "$cache" | head -1)
    [ -n "$line" ] || die "Partition '$name' not found. Run: $0 gpt"

    local first last
    first=$(echo "$line" | cut -d: -f2)
    last=$(echo "$line" | cut -d: -f3)
    echo "$first:$last"
}

cmd_dump() {
    local part_name=$1 outfile=$2
    local bounds
    bounds=$(find_partition "$part_name")
    local first_lba last_lba count
    first_lba=$(echo "$bounds" | cut -d: -f1)
    last_lba=$(echo "$bounds" | cut -d: -f2)
    count=$((last_lba - first_lba + 1))

    local size_mb=$((count * 512 / 1024 / 1024))
    echo "Dumping partition '$part_name': sectors $first_lba-$last_lba ($count sectors, ${size_mb}MB)"
    echo ""

    cmd_read "$first_lba" "$count" "$outfile"
}

cmd_flash() {
    local part_name=$1 infile=$2
    local bounds
    bounds=$(find_partition "$part_name")
    local first_lba last_lba part_sectors
    first_lba=$(echo "$bounds" | cut -d: -f1)
    last_lba=$(echo "$bounds" | cut -d: -f2)
    part_sectors=$((last_lba - first_lba + 1))

    [ -f "$infile" ] || die "Input file not found: $infile"

    local file_size file_sectors
    file_size=$(stat -f%z "$infile" 2>/dev/null || stat -c%s "$infile" 2>/dev/null)
    file_sectors=$(( (file_size + 511) / 512 ))

    if [ "$file_sectors" -gt "$part_sectors" ]; then
        die "File ($file_sectors sectors) exceeds partition '$part_name' size ($part_sectors sectors)"
    fi

    echo "Flashing partition '$part_name': $file_sectors sectors to LBA $first_lba"
    echo "  Partition capacity: $part_sectors sectors ($((part_sectors * 512 / 1024 / 1024))MB)"
    echo "  File size: $file_size bytes ($file_sectors sectors)"
    echo ""

    cmd_write "$first_lba" "$infile"
}

# --- Main ---

case "${1:-}" in
    build)  cmd_build ;;
    info)   cmd_info ;;
    read)
        [ $# -ge 4 ] || die "Usage: $0 read <sector> <count> <file>"
        cmd_read "$2" "$3" "$4"
        ;;
    write)
        [ $# -ge 3 ] || die "Usage: $0 write <sector> <file>"
        cmd_write "$2" "$3"
        ;;
    gpt)    cmd_gpt ;;
    dump)
        [ $# -ge 3 ] || die "Usage: $0 dump <partition_name> <output_file>"
        cmd_dump "$2" "$3"
        ;;
    flash)
        [ $# -ge 3 ] || die "Usage: $0 flash <partition_name> <input_file>"
        cmd_flash "$2" "$3"
        ;;
    *)
        echo "emmc-tool.sh -- eMMC access via FEL for Allwinner A523/T527"
        echo ""
        echo "Usage:"
        echo "  $0 build                          Compile fel-emmc.c"
        echo "  $0 info                            Show eMMC card info"
        echo "  $0 read  <sector> <count> <file>   Read sectors to file"
        echo "  $0 write <sector> <file>           Write file to sectors"
        echo "  $0 gpt                             Read and display GPT table"
        echo "  $0 dump  <partition> <file>         Dump entire partition"
        echo "  $0 flash <partition> <file>         Write image to named partition"
        echo ""
        echo "Root workflow:"
        echo "  1. $0 build"
        echo "  2. $0 gpt"
        echo "  3. $0 dump init_boot_a init_boot_a.img"
        echo "  4. # Make verified backups; patch the active-slot init_boot with Magisk on the tablet"
        echo "  5. # Follow README: verify Secure Storage patch and readback, then verify persistence"
        echo "  6. # Flash only the patched active-slot init_boot; read back and compare"
        echo "  7. # Keep original vbmeta; remove SD card, reboot, verify root"
        ;;
esac
