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

EXEC_SEC_RE = re.compile(
    r"^\s*\[\s*\d+\]\s+(\S+)\s+PROGBITS\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s+[0-9a-fA-F]+\s+([A-Za-z]+)\b"
)
ALLOWED_AES_RE = re.compile(r"^(aes_hw_|aes_gcm_)")
ALLOWED_CRC_RE = re.compile(r"^(Cr_z_armv8_crc32|crc32_armv8)")


def is_aes_insn(insn: int) -> bool:
    return (insn & 0xFFFFCC00) == 0x4E284800


def is_crc32_insn(insn: int) -> bool:
    return (insn & 0x7FE0E000) == 0x1AC04000


def find_exec_sections(path: Path) -> list[tuple[str, int, int, int]]:
    sec_out = subprocess.check_output(["readelf", "-SW", str(path)], text=True)
    sections: list[tuple[str, int, int, int]] = []
    for line in sec_out.splitlines():
        m = EXEC_SEC_RE.match(line)
        if not m or "X" not in m.group(5):
            continue
        size = int(m.group(4), 16)
        if size > 0:
            sections.append((m.group(1), int(m.group(2), 16), int(m.group(3), 16), size))
    if not sections:
        raise RuntimeError(f"Could not locate any executable PROGBITS section in {path}")
    return sections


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
    exec_sections = find_exec_sections(path)
    data = path.read_bytes()
    syms = load_func_symbols(path)
    starts = [s[0] for s in syms]

    def find_sym(pc: int) -> str:
        idx = bisect.bisect_right(starts, pc) - 1
        if idx >= 0 and syms[idx][0] <= pc < syms[idx][1]:
            return syms[idx][2]
        return f"unknown@{hex(pc)}"

    aes_count = 0
    crc_count = 0
    aes_funcs: set[str] = set()
    crc_funcs: set[str] = set()
    sec_names: list[str] = []

    for sec_name, vaddr, offset, size in exec_sections:
        sec_names.append(sec_name)
        sec_bytes = data[offset : offset + size]
        if len(sec_bytes) != size:
            print(f"ERROR: truncated executable section {sec_name} in {path}", file=sys.stderr)
            return 1
        scan_len = size - (size % 4)
        for idx, (insn,) in enumerate(struct.iter_unpack("<I", sec_bytes[:scan_len])):
            if is_aes_insn(insn):
                aes_count += 1
                if syms:
                    aes_funcs.add(find_sym(vaddr + idx * 4))
            elif is_crc32_insn(insn):
                crc_count += 1
                if syms:
                    crc_funcs.add(find_sym(vaddr + idx * 4))

    if not syms:
        if aes_count > 0 or crc_count > 0:
            print(
                f"FAIL: {path} is stripped (0 FUNC symbols) and contains ARMv8 extension "
                f"instructions (aes={aes_count}, crc32={crc_count}) across sections "
                f"{', '.join(sec_names)}; runtime HWCAP dispatch cannot be verified",
                file=sys.stderr,
            )
            return 1
        print(
            f"PASS: {path} (stripped, {len(exec_sections)} executable sections scanned, "
            "aes=0, crc32=0)"
        )
        return 0

    bad_aes = sorted(name for name in aes_funcs if not ALLOWED_AES_RE.match(name))
    bad_crc = sorted(name for name in crc_funcs if not ALLOWED_CRC_RE.match(name))
    if bad_aes or bad_crc:
        print(
            f"FAIL: disallowed unconditional ARMv8 extension instructions in {path}:",
            file=sys.stderr,
        )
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
        f"PASS: {path} ({len(exec_sections)} executable sections, "
        f"allowed runtime-dispatched funcs: aes={len(aes_funcs)}, crc32={len(crc_funcs)})"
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
    try:
        return check_binary(target)
    except (RuntimeError, subprocess.CalledProcessError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
