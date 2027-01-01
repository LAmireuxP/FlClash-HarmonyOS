#!/usr/bin/env python3
"""Stage the HarmonyOS Concord libraries from Cargo's output and verify a built HAP.

The Core embeds the SHA-256 of `libconcord_tsnet.so` (built by the `concord-tsnet` build
script) and loads it at run time. Both libraries must be AArch64 OHOS ELF shared objects
that depend on no `libc++_shared.so`, and the Tailscale library must carry its SONAME.
"""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
from zipfile import ZipFile

CORE = "libconcord.so"
CORE_ARTIFACT = "libconcord_ohos.so"
TSNET = "libconcord_tsnet.so"
ABI = "arm64-v8a"
EM_AARCH64 = 183
PT_LOAD = 1
PT_DYNAMIC = 2
SHT_RELA = 4
DT_NULL = 0
DT_NEEDED = 1
DT_STRTAB = 5
DT_STRSZ = 10
DT_SONAME = 14
DT_FLAGS = 30
DT_FLAGS_1 = 0x6FFFFFFB
DF_STATIC_TLS = 0x10
R_AARCH64_TLS_TPREL = 1030
R_AARCH64_TLSDESC = 1031


def check_header(library: bytes, name: str) -> None:
    if len(library) < 64 or library[:4] != b"\x7fELF" or library[4] != 2 or library[5] != 1:
        raise SystemExit(f"{name} is not a 64-bit little-endian ELF")
    e_machine = struct.unpack_from("<H", library, 18)[0]
    if e_machine != EM_AARCH64:
        raise SystemExit(f"{name} has unexpected e_machine={e_machine}, expected {EM_AARCH64}")


def dynamic_entries(library: bytes) -> tuple[list[str], str | None, int, int]:
    phoff = struct.unpack_from("<Q", library, 32)[0]
    phentsize, phnum = struct.unpack_from("<HH", library, 54)
    loads: list[tuple[int, int, int]] = []
    dynamic: tuple[int, int] | None = None
    for index in range(phnum):
        base = phoff + index * phentsize
        p_type, _flags, p_offset, p_vaddr, _paddr, p_filesz = struct.unpack_from(
            "<IIQQQQ", library, base
        )
        if p_type == PT_LOAD:
            loads.append((p_vaddr, p_filesz, p_offset))
        elif p_type == PT_DYNAMIC:
            dynamic = (p_offset, p_filesz)
    if dynamic is None:
        raise SystemExit("ELF has no PT_DYNAMIC segment")

    def offset_of(address: int) -> int:
        for vaddr, filesz, offset in loads:
            if vaddr <= address < vaddr + filesz:
                return offset + (address - vaddr)
        raise SystemExit(f"ELF address {address:#x} is outside every PT_LOAD segment")

    entries = []
    offset, size = dynamic
    for pos in range(offset, offset + size, 16):
        tag, value = struct.unpack_from("<qQ", library, pos)
        if tag == DT_NULL:
            break
        entries.append((tag, value))

    raw: dict[int, list[int]] = {}
    for tag, value in entries:
        raw.setdefault(tag, []).append(value)
    strtab_values = raw.get(DT_STRTAB)
    if not strtab_values:
        raise SystemExit("ELF dynamic section has no DT_STRTAB")
    strtab_offset = offset_of(strtab_values[0])
    strsz_values = raw.get(DT_STRSZ)
    strtab_bytes = library[
        strtab_offset : strtab_offset + (strsz_values[0] if strsz_values else len(library))
    ]

    def string_at(index: int) -> str:
        end = strtab_bytes.find(b"\x00", index)
        if end < 0:
            raise SystemExit("unterminated dynamic string table entry")
        return strtab_bytes[index:end].decode("utf-8", "replace")

    needed = [string_at(value) for value in raw.get(DT_NEEDED, [])]
    soname_values = raw.get(DT_SONAME, [])
    soname = string_at(soname_values[0]) if soname_values else None
    dt_flags = raw.get(DT_FLAGS, [0])[0]
    dt_flags_1 = raw.get(DT_FLAGS_1, [0])[0]
    return needed, soname, dt_flags, dt_flags_1


def tls_relocations(library: bytes) -> tuple[int, int]:
    e_shoff = struct.unpack_from("<Q", library, 40)[0]
    e_shentsize, e_shnum = struct.unpack_from("<HH", library, 58)
    tls_tprel = 0
    tlsdesc = 0
    for index in range(e_shnum):
        base = e_shoff + index * e_shentsize
        section = struct.unpack_from("<IIQQQQIIQQ", library, base)
        sh_type, sh_offset, sh_size, sh_entsize = section[1], section[4], section[5], section[9]
        if sh_type != SHT_RELA:
            continue
        for pos in range(sh_offset, sh_offset + sh_size, sh_entsize or 24):
            _offset, r_info, _addend = struct.unpack_from("<QQq", library, pos)
            r_type = r_info & 0xFFFFFFFF
            if r_type == R_AARCH64_TLS_TPREL:
                tls_tprel += 1
            elif r_type == R_AARCH64_TLSDESC:
                tlsdesc += 1
    return tls_tprel, tlsdesc


def check_elf(library: bytes, name: str, expected_soname: str | None, require_tlsdesc: bool) -> None:
    check_header(library, name)
    needed, soname, dt_flags, dt_flags_1 = dynamic_entries(library)
    tls_tprel, tlsdesc = tls_relocations(library)
    print(
        f"{name} ELF: AArch64 soname={soname!r} needed={needed} "
        f"tlsdesc={tlsdesc} tls_tprel={tls_tprel} "
        f"dt_flags={dt_flags:#x} dt_flags_1={dt_flags_1:#x} bytes={len(library)}"
    )
    if "libc++_shared.so" in needed:
        raise SystemExit(f"{name} depends on libc++_shared.so")
    if expected_soname is not None and soname != expected_soname:
        raise SystemExit(f"{name} DT_SONAME is {soname!r}, expected {expected_soname!r}")
    if require_tlsdesc:
        if tls_tprel != 0 or (dt_flags & DF_STATIC_TLS):
            raise SystemExit(f"{name} uses static TLS (tls_tprel={tls_tprel}, dt_flags={dt_flags:#x})")
        if tlsdesc == 0:
            raise SystemExit(f"{name} has no R_AARCH64_TLSDESC relocations")


def check_pair(core: bytes, library: bytes, expected: str | None = None) -> None:
    digest = hashlib.sha256(library).hexdigest()
    if not library or digest.encode("ascii") not in core:
        raise SystemExit(f"{CORE} does not pin {TSNET} SHA-256 {digest}")
    if expected is not None and digest != expected:
        raise SystemExit(f"Cargo reported {expected} for {TSNET}, got {digest}")
    print(f"Verified {TSNET} SHA-256 {digest} in {CORE}")
    check_elf(core, CORE, None, False)
    check_elf(library, TSNET, TSNET, True)


def build_env(message: dict) -> dict[str, str]:
    env = message.get("env") or []
    if isinstance(env, dict):
        return {str(k): str(v) for k, v in env.items()}
    result = {}
    for item in env:
        if isinstance(item, str) and "=" in item:
            key, value = item.split("=", 1)
            result[key] = value
        elif isinstance(item, (list, tuple)) and len(item) == 2:
            result[str(item[0])] = str(item[1])
    return result


def stage(messages: Path, destinations: list[Path]) -> None:
    cores: list[Path] = []
    runtimes: list[tuple[Path, str]] = []
    with messages.open(encoding="utf-8") as stream:
        for line in stream:
            line = line.strip()
            if not line:
                continue
            try:
                message = json.loads(line)
            except json.JSONDecodeError:
                continue
            reason = message.get("reason")
            if reason == "compiler-artifact":
                package = message.get("package_id", "")
                for filename in message.get("filenames", []):
                    path = Path(filename)
                    if path.name in (CORE, CORE_ARTIFACT) and "concord-ohos" in package:
                        cores.append(path)
            elif reason == "build-script-executed" and "concord-tsnet" in message.get(
                "package_id", ""
            ):
                env = build_env(message)
                if env.get("CONCORD_TSNET_LIBRARY") != TSNET:
                    raise SystemExit(f"Cargo did not build {TSNET}")
                pin = env.get("CONCORD_TSNET_SHA256", "")
                if not pin:
                    raise SystemExit(f"Cargo did not pin {TSNET}; build with CONCORD_TSNET_REQUIRED=1")
                runtimes.append((Path(message["out_dir"]) / TSNET, pin))
    unique_cores = list(dict.fromkeys(cores))
    unique_runtimes = list(dict.fromkeys(runtimes))
    if len(unique_cores) != 1 or len(unique_runtimes) != 1:
        raise SystemExit(
            f"Expected one concord-ohos library and one {TSNET} build, "
            f"got {len(unique_cores)} core(s) and {len(unique_runtimes)} runtime(s)"
        )
    core_path = unique_cores[0]
    runtime_path, pin = unique_runtimes[0]
    core = core_path.read_bytes()
    library = runtime_path.read_bytes()
    check_pair(core, library, pin)
    for destination in destinations:
        destination.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(core_path, destination / CORE)
        shutil.copyfile(runtime_path, destination / TSNET)
        print(f"Staged {CORE} and {TSNET} -> {destination}")


def verify(hap: Path) -> None:
    with ZipFile(hap) as archive:
        names = archive.namelist()
        required = [f"libs/{ABI}/{CORE}", f"libs/{ABI}/{TSNET}"]
        for path in required:
            if names.count(path) != 1:
                raise SystemExit(f"Expected exactly one {path} in {hap}")
        for name in (CORE, TSNET):
            stray = [
                entry
                for entry in names
                if Path(entry).name == name and entry != f"libs/{ABI}/{name}"
            ]
            if stray:
                raise SystemExit(f"Unexpected {name} entries in {hap}: {stray}")
        bundled = [entry for entry in names if Path(entry).name == "libc++_shared.so"]
        if bundled:
            raise SystemExit(f"{hap} bundles libc++_shared.so: {bundled}")
        core = archive.read(required[0])
        library = archive.read(required[1])
        check_pair(core, library)
        print(f"Verified {hap}: {TSNET} is present once and pinned")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("stage")
    build.add_argument("messages", type=Path)
    build.add_argument("destinations", type=Path, nargs="+")
    commands.add_parser("verify").add_argument("hap", type=Path)
    args = parser.parse_args()
    if args.command == "stage":
        stage(args.messages, args.destinations)
    else:
        verify(args.hap)
