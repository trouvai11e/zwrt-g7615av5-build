#!/usr/bin/env bash
# Test scripts/check-naive-isa.py against synthetic AArch64 ELF64 binaries.
set -euo pipefail

repo_root=$(pwd)
CHECKER="$repo_root/scripts/check-naive-isa.py"

PYTHONDONTWRITEBYTECODE=1 python3 - "$CHECKER" <<'PY'
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

checker = Path(sys.argv[1])

SHT_NULL = 0
SHT_PROGBITS = 1
SHT_SYMTAB = 2
SHT_STRTAB = 3
SHF_ALLOC = 0x2
SHF_EXECINSTR = 0x4
STB_GLOBAL = 1
STT_FUNC = 2

AESE = 0x4E284800     # aese v0.16b, v0.16b
CRC32W = 0x1AC04800   # crc32w w0, w0, w0
CRC32CW = 0x1AC05800  # crc32cw w0, w0, w0
NOP = 0xD503201F      # nop


def build_elf64(
    exec_sections: list[tuple[str, int, bytes]],
    symbols: list[tuple[str, int, int, int]] | None = None,
) -> bytes:
    """Build a minimal valid little-endian AArch64 ELF64 file.

    symbols entries: (name, section_index_1based, vaddr, size)
    """
    sections: list[tuple[str, int, int, int, int, int, int, int, bytes]] = [
        ("", SHT_NULL, 0, 0, 0, 0, 0, 0, b"")
    ]
    for name, vaddr, payload in exec_sections:
        sections.append((name, SHT_PROGBITS, SHF_ALLOC | SHF_EXECINSTR, vaddr, 0, 0, 4, 0, payload))

    if symbols is not None:
        strtab = bytearray(b"\x00")
        symtab = bytearray(struct.pack("<IBBHQQ", 0, 0, 0, 0, 0, 0))
        for sym_name, shndx, vaddr, size in symbols:
            name_off = len(strtab)
            strtab.extend(sym_name.encode("ascii") + b"\x00")
            info = (STB_GLOBAL << 4) | STT_FUNC
            symtab.extend(struct.pack("<IBBHQQ", name_off, info, 0, shndx, vaddr, size))
        strtab_idx = len(sections)
        sections.append((".strtab", SHT_STRTAB, 0, 0, 0, 0, 1, 0, bytes(strtab)))
        sections.append((".symtab", SHT_SYMTAB, 0, 0, strtab_idx, 1, 8, 24, bytes(symtab)))

    shstrtab = bytearray(b"\x00")
    sh_name_offs: list[int] = []
    for name, *_ in sections:
        if name == "":
            sh_name_offs.append(0)
        else:
            sh_name_offs.append(len(shstrtab))
            shstrtab.extend(name.encode("ascii") + b"\x00")
    shstr_name_off = len(shstrtab)
    shstrtab.extend(b".shstrtab\x00")
    shstr_idx = len(sections)
    sh_name_offs.append(shstr_name_off)
    sections.append((".shstrtab", SHT_STRTAB, 0, 0, 0, 0, 1, 0, bytes(shstrtab)))

    body = bytearray(b"\x00" * 64)
    shdrs = bytearray()
    for i, (name, stype, flags, vaddr, link, info, align, entsize, payload) in enumerate(sections):
        if stype == SHT_NULL:
            off = 0
            sz = 0
        else:
            if align > 1:
                pad = (-len(body)) % align
                body.extend(b"\x00" * pad)
            off = len(body)
            sz = len(payload)
            body.extend(payload)
        shdrs.extend(
            struct.pack(
                "<IIQQQQIIQQ",
                sh_name_offs[i],
                stype,
                flags,
                vaddr,
                off,
                sz,
                link,
                info,
                align,
                entsize,
            )
        )

    pad = (-len(body)) % 8
    body.extend(b"\x00" * pad)
    shoff = len(body)
    body.extend(shdrs)

    e_ident = b"\x7fELF\x02\x01\x01" + b"\x00" * 9
    ehdr = struct.pack(
        "<16sHHIQQQIHHHHHH",
        e_ident,
        2,         # ET_EXEC
        183,       # EM_AARCH64
        1,         # EV_CURRENT
        0x400000,  # e_entry
        0,         # e_phoff
        shoff,     # e_shoff
        0,         # e_flags
        64,        # e_ehsize
        0,         # e_phentsize
        0,         # e_phnum
        64,        # e_shentsize
        len(sections),
        shstr_idx,
    )
    body[0:64] = ehdr
    return bytes(body)


def run_case(td: Path, label: str, elf_bytes: bytes, expected_rc: int, expect_text: str = "") -> None:
    elf_path = td / f"{label}.elf"
    elf_path.write_bytes(elf_bytes)
    res = subprocess.run(
        [sys.executable, str(checker), str(elf_path)],
        text=True,
        capture_output=True,
    )
    if res.returncode != expected_rc:
        raise AssertionError(
            f"case {label}: expected rc={expected_rc}, got {res.returncode}\n"
            f"stdout={res.stdout}\nstderr={res.stderr}"
        )
    combined = res.stdout + res.stderr
    if expect_text and expect_text not in combined:
        raise AssertionError(f"case {label}: expected {expect_text!r} in output:\n{combined}")


with tempfile.TemporaryDirectory(prefix="naive-isa-test-") as raw_td:
    td = Path(raw_td)

    # Sanity-check readelf parses synthetic ELF cleanly with zero warnings.
    sample = td / "sample.elf"
    sample.write_bytes(
        build_elf64([(".text", 0x400000, struct.pack("<I", NOP))], [("_start", 1, 0x400000, 4)])
    )
    for flag in ("-SW", "-sW"):
        r = subprocess.run(["readelf", flag, str(sample)], text=True, capture_output=True, check=True)
        assert r.stderr == "", f"readelf {flag} warning: {r.stderr}"

    # 1. Exact 4x2 reviewer matrix (_start symbol vs stripped).
    matrix = [
        ("aese", AESE, 1),
        ("crc32w", CRC32W, 1),
        ("crc32cw", CRC32CW, 1),
        ("nop", NOP, 0),
    ]
    for name, insn, exp_rc in matrix:
        code = struct.pack("<I", insn)
        run_case(
            td,
            f"{name}_sym",
            build_elf64([(".text", 0x400000, code)], [("_start", 1, 0x400000, 4)]),
            exp_rc,
        )
        run_case(
            td,
            f"{name}_stripped",
            build_elf64([(".text", 0x400000, code)], None),
            exp_rc,
            "stripped" if exp_rc == 1 else "PASS",
        )

    # 2. Allowed runtime-dispatched BoringSSL / zlib helpers.
    run_case(
        td,
        "allow_aes_hw",
        build_elf64(
            [(".text", 0x400000, struct.pack("<I", AESE))],
            [("aes_hw_encrypt", 1, 0x400000, 4)],
        ),
        0,
    )
    run_case(
        td,
        "allow_crc32_zlib",
        build_elf64(
            [(".text", 0x400000, struct.pack("<I", CRC32W))],
            [("Cr_z_armv8_crc32_little", 1, 0x400000, 4)],
        ),
        0,
    )

    # 3. Known incompatible real-world symbol names from aarch64_cortex-a53-static.
    trust_sym = "_ZN3net16TrustStoreChromeC1EPKNS_19ChromeRootStoreDataEPKNS_26ChromeRootStoreMtcMetadataE"
    pb_sym = "_ZN6google8protobuf8internal10KeyMapBaseIjE6ResizeEPNS0_5ArenaEj"
    run_case(
        td,
        "deny_truststore_aese",
        build_elf64(
            [(".text", 0x400000, struct.pack("<I", AESE))],
            [(trust_sym, 1, 0x400000, 4)],
        ),
        1,
        "TrustStoreChrome",
    )
    run_case(
        td,
        "deny_protobuf_crc32c",
        build_elf64(
            [(".text", 0x400000, struct.pack("<I", CRC32CW))],
            [(pb_sym, 1, 0x400000, 4)],
        ),
        1,
        "KeyMapBase",
    )

    # 4. Instruction outside any FUNC symbol range in unstripped binary.
    run_case(
        td,
        "unknown_sym_aese",
        build_elf64(
            [(".text", 0x400000, struct.pack("<II", AESE, NOP))],
            [("_start", 1, 0x400004, 4)],
        ),
        1,
        "unknown@0x400000",
    )

    # 5. Non-.text executable PROGBITS section (.init) containing AESE.
    run_case(
        td,
        "init_exec_aese_sym",
        build_elf64(
            [
                (".text", 0x400000, struct.pack("<I", NOP)),
                (".init", 0x401000, struct.pack("<I", AESE)),
            ],
            [
                ("_start", 1, 0x400000, 4),
                ("_init", 2, 0x401000, 4),
            ],
        ),
        1,
        "_init",
    )
    run_case(
        td,
        "init_exec_aese_stripped",
        build_elf64(
            [
                (".text", 0x400000, struct.pack("<I", NOP)),
                (".init", 0x401000, struct.pack("<I", AESE)),
            ],
            None,
        ),
        1,
        ".init",
    )

print("PASS naive-isa tests")
PY
