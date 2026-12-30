#!/usr/bin/env python3
"""Ensure an AArch64 NaiveProxy binary contains no unconditional AES/CRC32 instructions.

ZTE ZX279133 Cortex-A53 cores lack ARMv8 FEAT_AES and CRC32 extensions.
Clang -mcpu=cortex-a53 defines __ARM_FEATURE_AES/__ARM_FEATURE_CRC32 and emits
unconditional AES/CRC32C instructions in Abseil, BoringSSL callers, and Protobuf,
causing SIGILL (exit 132) at startup.
"""

import bisect
import re
import struct
import subprocess
import sys
from pathlib import Path

TEXT_SEC_RE = re.compile(
    r"^\s*\[\s*\d+\]\s+\.text\s+\S+\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\b"
)
ALLOWED_AES_RE = re.compile(r"^(aes_hw_|aes_gcm_)")
ALLOWED_CRC_RE = re.compile(r"^(Cr_z_armv8_crc32|crc32_armv8)")


def find_text_section(path: Path) -> tuple[int, int, int]:
    sec_out = subprocess.check_output(["readelf", "-SW", str(path)], text=True)
    for line in sec_out.splitlines():
        m = TEXT_SEC_RE.match(line)
        if m:
            return int(m.group(1), 16), int(m.group(2), 16), int(m.group(3), 16)
    raise RuntimeError(f"Could not locate .text section in {path}")


def load_func_symbols(path: Path) -> list[tuple[int, int, str]]:
    sym_out = subprocess.check_output(["readelf", "-sW", str(path)], text=True)
    syms: list[tuple[int, int, str]] = []
    for line in sym_out.splitlines():
        parts = line.split()
        if len(parts) < 8 or parts[3] != "FUNC" or parts[6] == "UND":
            continue
        addr = int(parts[1], 16)
        size = int(parts[2], 0)
        if addr and size:
            syms.append((addr, addr + size, parts[7]))
    syms.sort()
    return syms


def check_binary(path: Path) -> int:
    vaddr, offset, size = find_text_section(path)
    data = path.read_bytes()
    text = data[offset : offset + size]
    if len(text) != size:
        print(f"ERROR: truncated .text section in {path}", file=sys.stderr)
        return 1
    scan_len = size - (size % 4)
    syms = load_func_symbols(path)

    if not syms:
        crc32c_count = sum(
            1
            for (insn,) in struct.iter_unpack("<I", text[:scan_len])
            if (insn & 0x7FE0F000) == 0x1AC05000
        )
        if crc32c_count:
            print(
                f"FAIL: {path} is stripped and contains {crc32c_count} CRC32C instruction(s) "
                "(likely built with -mcpu=cortex-a53)",
                file=sys.stderr,
            )
            return 1
        print(
            f"WARNING: {path} is stripped (0 FUNC symbols); symbol-level AES check skipped",
            file=sys.stderr,
        )
        print(f"PASS: {path} (0 CRC32C instructions found)")
        return 0

    starts = [s[0] for s in syms]

    def find_sym(pc: int) -> str:
        idx = bisect.bisect_right(starts, pc) - 1
        if idx >= 0 and syms[idx][0] <= pc < syms[idx][1]:
            return syms[idx][2]
        return f"unknown@{hex(pc)}"

    aes_funcs: set[str] = set()
    crc_funcs: set[str] = set()
    for idx, (insn,) in enumerate(struct.iter_unpack("<I", text[:scan_len])):
        pc = vaddr + idx * 4
        if (insn & 0xFFFFCC00) == 0x4E284800:
            aes_funcs.add(find_sym(pc))
        elif (insn & 0x7FE0E000) == 0x1AC04000:
            crc_funcs.add(find_sym(pc))

    bad_aes = sorted(name for name in aes_funcs if not ALLOWED_AES_RE.match(name))
    bad_crc = sorted(name for name in crc_funcs if not ALLOWED_CRC_RE.match(name))
    if bad_aes or bad_crc:
        print(f"FAIL: disallowed unconditional ARMv8 extension instructions in {path}:", file=sys.stderr)
        if bad_aes:
            print(f"  Disallowed AES functions ({len(bad_aes)}):", file=sys.stderr)
            for name in bad_aes:
                print(f"    - {name}", file=sys.stderr)
        if bad_crc:
            print(f"  Disallowed CRC32 functions ({len(bad_crc)}):", file=sys.stderr)
            for name in bad_crc:
                print(f"    - {name}", file=sys.stderr)
        return 1

    print(
        f"PASS: {path} (allowed runtime-dispatched funcs: aes={len(aes_funcs)}, crc32={len(crc_funcs)})"
    )
    return 0


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <aarch64-naive-binary>", file=sys.stderr)
        return 1
    target = Path(sys.argv[1])
    if not target.is_file():
        print(f"ERROR: file not found: {target}", file=sys.stderr)
        return 1
    return check_binary(target)


if __name__ == "__main__":
    raise SystemExit(main())
