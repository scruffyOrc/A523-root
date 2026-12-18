#!/usr/bin/env python3
"""Build an offline GSI-ready vendor_boot image for the tested A10 Pro.
Includes the tested Fastbootd patch and three first-stage fstab changes.
Reduced system AVB enforcement; standalone product no longer mounted.
Requires the original verified vendor_boot and AOSP mkbootimg tools plus lz4.
Requires AOSP avbtool as well. No ADB, USB or partition writes.
Rebuilds only the local unsigned AVB footer, not the signed top-level vbmeta.
"""
from pathlib import Path
import argparse
import hashlib
import subprocess
import struct
import sys

VENDOR_HASH = "b8d0b1893507821f64f7ee5a1f08bf56302bf534361ef9aae89dd562a1ea8f6c"
FASTBOOT_HASH = "b882a0b596cd5c5c2ff7d4422bc332a0eafc7618cb9f800c4281bf3f4248a4c1"
PART_SIZE = 33554432
STOCK_BODY_SIZE = 22358016
STOCK_VBMETA_OFFSET = 22360064
STOCK_VBMETA_SIZE = 640
SALT = "bbf3ea5be80ca5a9e840d65692e952720a82c4e29d7c9cc46f038705c7568cd2"
STOCK_DIGEST = "590185f824845c7b9b26e088eeaf289057ba990c6a25faa9164b82b4f9b354b9"
PROP = "com.android.build.vendor_boot.fingerprint"
FINGERPRINT = "Caxilysh/A10/A10:13/TQ2A.230405.003.B2/20260320:user/release-keys"
OFFSET = 0xA4D1C
ORIGINAL = bytes.fromhex("ff0302d1fd7b06a9")
REPLACEMENT = bytes.fromhex("00008052c0035fd6")


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def aligned(n):
    return (n + 3) & ~3


def find_entry(archive, path):
    """Find a unique regular file in a newc archive without extracting it."""
    pos = 0
    matches = []
    while pos + 110 <= len(archive):
        header = archive[pos:pos + 110]
        require(header[:6] == b"070701",
                f"Unexpected CPIO magic at {pos:#x}; only plain newc is supported")
        fields = [int(header[6 + i * 8:14 + i * 8], 16) for i in range(13)]
        mode, size, namesize = fields[1], fields[6], fields[11]
        require(namesize > 0, "Invalid CPIO entry name length")
        endname = pos + 110 + namesize
        require(endname <= len(archive), "Truncated CPIO name")
        rawname = archive[pos + 110:endname]
        require(rawname.endswith(b"\0"), "Invalid CPIO name terminator")
        name = rawname[:-1]
        start = aligned(endname)
        end = start + size
        require(end <= len(archive), "Truncated CPIO entry")
        if name == b"TRAILER!!!":
            require(len(matches) == 1, f"Expected one regular file: {path!r}")
            require(not any(archive[aligned(end):]), "Nonzero data after CPIO trailer")
            return matches[0]
        if name in (path, b"./" + path):
            require(mode & 0o170000 == 0o100000, f"{path!r} is not a regular file")
            matches.append((start, end))
        pos = aligned(end)
    raise RuntimeError("CPIO trailer not found")


def patch_fstab(original):
    """Modify three confirmed lines in-place, preserving CPIO length and metadata."""
    system_prefix = b"wait,first_stage_mount,logical,slotselect"
    avb_suffix = b",avb=vbmeta,avb_keys=/avb"
    expected_system = {
        b"erofs": b"ro",
        b"ext4": b"ro,barrier=1",
    }
    lines = original.splitlines(keepends=True)
    result = []
    seen = set()
    for line in lines:
        fields = line.split()
        if not fields or line.lstrip().startswith(b"#"):
            result.append(line)
            continue
        if fields[0] == b"system" or (len(fields) > 1 and fields[1] == b"/system"):
            require(len(fields) == 5 and fields[0:2] == [b"system", b"/system"],
                    "Unexpected system fstab line")
            fs = fields[2]
            require(fs in expected_system and fs not in seen,
                    "Unexpected or duplicate system fs type")
            require(fields[3:] == [expected_system[fs], system_prefix + avb_suffix],
                    "System fstab mount options mismatch")
            require(line.count(avb_suffix) == 1, "Ambiguous AVB suffix")
            # Replace only the trailing AVB arguments with whitespace so the
            # newc archive header, size, alignment and all other bytes survive.
            patched = line.replace(avb_suffix, b" " * len(avb_suffix), 1)
            require(patched.split() == fields[:4] + [system_prefix],
                    "System fstab patch verification failed")
            result.append(patched)
            seen.add(fs)
        elif fields[0] == b"product" or (len(fields) > 1 and fields[1] == b"/product"):
            require(fields == [b"product", b"/product", b"erofs", b"ro", system_prefix],
                    "Unexpected product fstab line")
            require(b"product" not in seen and line.startswith(b"product  "),
                    "Unexpected duplicate or product indentation")
            # Convert to a comment without changing the entry's byte count.
            patched = b"# product" + line[len(b"product  "):]
            require(len(patched) == len(line), "Product line length changed")
            require(patched.lstrip().startswith(b"#"), "Product not commented")
            result.append(patched)
            seen.add(b"product")
        else:
            result.append(line)
    require(seen == {b"erofs", b"ext4", b"product"}, "Expected exactly three fstab edits")
    output = b"".join(result)
    require(len(output) == len(original), "Fstab size changed")
    return output


def run(*args, capture=False):
    return subprocess.run([str(x) for x in args], check=True,
                          stdout=subprocess.PIPE if capture else None)


def check_footer(data, body, avbtool, image, *, stock=False):
    require(len(data) == PART_SIZE, "Unexpected physical AVB partition size")
    require(data[:len(body)] == body, "AVB tool changed the vendor boot body")
    magic, major, minor, size, offset, vbsize = struct.unpack(
        ">4sIIQQQ28x", data[-64:])
    require((magic, major, minor) == (b"AVBf", 1, 0),
            "Unexpected AVB footer version or magic")
    require(size == len(body), "AVB footer original image size mismatch")
    require(offset >= size and offset + vbsize <= len(data) - 64,
            "AVB metadata lies outside expected bounds")
    require(offset % 4096 == 0 and vbsize >= 256,
            "Invalid AVB metadata alignment or size")
    if stock:
        require((size, offset, vbsize) ==
                (STOCK_BODY_SIZE, STOCK_VBMETA_OFFSET, STOCK_VBMETA_SIZE),
                "Stock AVB footer geometry mismatch")
    require(not any(data[size:offset]) and
            not any(data[offset + vbsize:-64]), "Unexpected nonzero AVB padding")
    meta = data[offset:offset + vbsize]
    require(meta[:4] == b"AVB0", "AVB metadata magic missing")
    require(struct.unpack_from(">I", meta, 28)[0] == 0,
            "Expected unsigned embedded AVB metadata")
    digest = sha(bytes.fromhex(SALT) + body)
    if stock:
        require(digest == STOCK_DIGEST, "Original salted AVB digest mismatch")
    info = run(sys.executable, avbtool, "info_image", "--image", image,
               capture=True).stdout.decode()
    # Exact fields rather than a substring match on other descriptors.
    required = {
        "Algorithm": "NONE",
        "Authentication Block": "0 bytes",
        "Rollback Index": "0",
        "Flags": "0",
        "Rollback Index Location": "0",
        "Hash Algorithm": "sha256",
        "Partition Name": "vendor_boot",
        "Salt": SALT,
        "Digest": digest,
        "Original image size": f"{size} bytes",
        "Image size": f"{PART_SIZE} bytes",
        "Image Size": f"{size} bytes",
        "VBMeta offset": f"{offset}",
        "VBMeta size": f"{vbsize} bytes",
    }
    lines = [line.strip() for line in info.splitlines()]
    for key, expected in required.items():
        require(any(line.startswith(key + ":") and
                    line.split(":", 1)[1].strip() == expected for line in lines),
                f"AVB info mismatch: {key} expected {expected}")
    require(f"Prop: {PROP} -> '{FINGERPRINT}'" in lines,
            "AVB fingerprint property mismatch")
    require(sum(line == "Hash descriptor:" for line in lines) == 1,
            "Unexpected AVB hash descriptor count")
    require(all(line.split(":", 1)[1].strip() == "0"
                for line in lines if line.startswith("Flags:")),
            "Unexpected AVB flags")
    print(info.rstrip())
    return digest


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--image", default="vendor_boot_a_current.img")
    p.add_argument("--tools", default="mkbootimg")
    p.add_argument("--avb", default="avb", help="AOSP avb checkout directory")
    p.add_argument("--work", default="gsi-ready-build-v3")
    a = p.parse_args()
    source = Path(a.image).resolve()
    tools = Path(a.tools).resolve()
    work = Path(a.work).resolve()
    avbtool = Path(a.avb).resolve() / "avbtool.py"
    require(avbtool.is_file(), "AOSP avbtool checkout missing")
    unpacker = tools / "unpack_bootimg.py"
    builder = tools / "mkbootimg.py"
    require(unpacker.is_file() and builder.is_file(), "AOSP mkbootimg checkout missing")
    orig = source.read_bytes()
    require(len(orig) == PART_SIZE and sha(orig) == VENDOR_HASH,
            "Original vendor_boot size or SHA256 does not match this exact A10 firmware")
    # No overwriting a previous work directory or the source backup.
    work.mkdir()
    out = work / "unpacked"
    args_raw = run(sys.executable, unpacker, "--boot_img", source,
                   "--out", out, "--format", "mkbootimg", "-0",
                   capture=True).stdout
    require(args_raw.endswith(b"\0"), "Expected NUL-separated mkbootimg arguments")
    args = [x.decode() for x in args_raw[:-1].split(b"\0")]
    fragment = out / "vendor_ramdisk00"
    require(fragment.is_file(), "Expected vendor_ramdisk00")
    require(args.count("--vendor_ramdisk_fragment") == 1,
            "Expected exactly one vendor ramdisk fragment")

    # Baseline rebuild before changing anything. Verify the exact original body
    # and the now-identified embedded AVB metadata plus partition padding.
    baseline = work / "baseline_repack.img"
    run(sys.executable, builder, *args, "--vendor_boot", baseline)
    base = baseline.read_bytes()
    require(len(base) <= PART_SIZE, "Baseline rebuild exceeds partition size")
    require(orig[:len(base)] == base,
            "Unmodified round-trip differs from original; stop for analysis")
    check_footer(orig, base, avbtool, source, stock=True)
    print("PASS: unmodified round-trip and original embedded AVB digest match")

    cpio = work / "original.cpio"
    run("lz4", "-d", fragment, cpio)
    archive = cpio.read_bytes()
    start, end = find_entry(archive, b"system/bin/fastbootd")
    elf = archive[start:end]
    require(sha(elf) == FASTBOOT_HASH, "Fastbootd SHA256 mismatch")
    require(elf[OFFSET:OFFSET + 8] == ORIGINAL, "Unexpected bytes at patch site")
    require(elf[0x122BE:0x122BE + 26] == b"ro.boot.verifiedbootstate\0",
            "Verified-boot string mismatch")
    require(elf[0x13CB4:0x13CB4 + 7] == b"orange\0", "Orange string mismatch")

    absolute = start + OFFSET
    modified = archive[:absolute] + REPLACEMENT + archive[absolute + 8:]
    require(len(modified) == len(archive), "Archive length changed")
    require(modified[:absolute] == archive[:absolute] and
            modified[absolute + 8:] == archive[absolute + 8:],
            "Unexpected archive modification")
    print(f"Patched exact Fastbootd file offset {OFFSET:#x}, CPIO offset {absolute:#x}")
    print(f"Original Fastbootd SHA256: {sha(elf)}")
    fastboot_patched = sha(modified[start:end])
    require(fastboot_patched == "506fee97e929693cc5107fa9256e8e41cc024adf587deea1e507afbeca6bb9b2",
            "Fastbootd patched hash differs from known-working v2")
    print(f"Patched Fastbootd SHA256:  {fastboot_patched}")
    fstart, fend = find_entry(archive, b"first_stage_ramdisk/fstab.sun55iw3p1")
    require(fend <= start or fstart >= end, "Overlapping CPIO entries")
    stock_fstab = archive[fstart:fend]
    updated_fstab = patch_fstab(stock_fstab)
    (work / "fstab.original").write_bytes(stock_fstab)
    (work / "fstab.patched").write_bytes(updated_fstab)
    only_fastboot = modified
    modified = modified[:fstart] + updated_fstab + modified[fend:]
    require(len(modified) == len(archive), "Archive length changed")
    require(modified[:fstart] == only_fastboot[:fstart] and
            modified[fend:] == only_fastboot[fend:], "Unexpected bytes outside fstab")
    require(sha(modified[start:end]) == fastboot_patched, "Fastbootd patch changed")
    print("PASS: exactly three fstab entries changed; all other bytes preserved")
    print("Patched first-stage fstab:")
    print(updated_fstab.decode("ascii"))
    changed = work / "patched.cpio"
    changed.write_bytes(modified)

    # Preserve all cpio metadata and files, recompress in legacy LZ4 format.
    run("lz4", "-l", "-f", changed, fragment)
    candidate = work / "candidate_unpadded.img"
    run(sys.executable, builder, *args, "--vendor_boot", candidate)
    body = candidate.read_bytes()
    require(len(body) <= PART_SIZE, "Candidate exceeds partition size")

    # Independently unpack the candidate to prove what is actually inside it.
    verify = work / "verify"
    verify_raw = run(sys.executable, unpacker, "--boot_img", candidate,
                     "--out", verify, "--format", "mkbootimg", "-0",
                     capture=True).stdout
    expected_args = [x.replace(str(out), str(verify)) for x in args]
    require(verify_raw == b"\0".join(x.encode() for x in expected_args) + b"\0",
            "Candidate mkbootimg parameters differ")
    for name in ("dtb", "bootconfig"):
        require((out / name).read_bytes() == (verify / name).read_bytes(),
                f"Candidate {name} changed")
    verified_cpio = work / "verified.cpio"
    run("lz4", "-d", verify / "vendor_ramdisk00", verified_cpio)
    require(verified_cpio.read_bytes() == modified,
            "Re-unpacked candidate CPIO differs from expected exact modification")
    final = work / "vendor_boot_a_gsi_ready.img"
    final.write_bytes(body)
    run(sys.executable, avbtool, "add_hash_footer",
        "--image", final, "--partition_size", PART_SIZE,
        "--partition_name", "vendor_boot", "--hash_algorithm", "sha256",
        "--salt", SALT, "--algorithm", "NONE", "--rollback_index", "0",
        "--internal_release_string", "avbtool 1.2.0",
        "--prop", f"{PROP}:{FINGERPRINT}")
    new_digest = check_footer(final.read_bytes(), body, avbtool, final)
    require(new_digest != STOCK_DIGEST, "Patched body still has original digest")
    # Verify the complete embedded AVB payload with avbtool, using the partition
    # name it expects to resolve from the hash descriptor.
    local_verify = work / "avb-verify"
    local_verify.mkdir()
    verify_image = local_verify / "vendor_boot.img"
    verify_image.hardlink_to(final)
    run(sys.executable, avbtool, "verify_image", "--image", verify_image)
    print(f"PASS: candidate {final}")
    print(f"Size: {final.stat().st_size} bytes")
    print(f"SHA256: {sha(final.read_bytes())}")
    print("Fastbootd and three first-stage fstab entries changed.")
    print("DTB, bootconfig, CPIO metadata and all other ramdisk bytes unchanged.")
    print("WARNING: system AVB enforcement reduced; standalone product will not mount.")
    print("This is for GSI migration only; do not normal-boot stock Android with this image.")
    print(f"Stock signed vbmeta vendor_boot digest: {STOCK_DIGEST}")
    print(f"New embedded vendor_boot digest:       {new_digest}")
    print("WARNING: Stock signed top-level vbmeta is UNCHANGED and its digest")
    print("does NOT match this candidate. Embedded AVB verification is not")
    print("proof that the bootloader will accept the modified image.")
    print("No flashing performed. Preserve the original backup.")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"STOP: {exc}")

