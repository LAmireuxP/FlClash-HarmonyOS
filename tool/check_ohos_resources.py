#!/usr/bin/env python3
"""Fail when an OHOS resource value is empty, in source or in a built HAP.

Some HAP parsers (and the debug helper used on device) raise RangeError -1 on a
zero-length value in resources.index, so an empty string must never ship.
"""

import io
import json
import struct
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def check_source() -> int:
    checked = 0
    for path in sorted((ROOT / "ohos").rglob("*.json")):
        parts = path.parts
        if "build" in parts or "element" not in parts:
            continue
        with io.open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        if not isinstance(data, dict):
            continue
        for entries in data.values():
            if not isinstance(entries, list):
                continue
            for entry in entries:
                if not isinstance(entry, dict):
                    continue
                value = entry.get("value")
                if isinstance(value, str):
                    checked += 1
                    if value == "":
                        print(
                            f"empty value for {entry.get('name')!r} in {path.relative_to(ROOT)}",
                            file=sys.stderr,
                        )
                        return 1
    print(f"source resources: {checked} values, none empty")
    return 0


def read_index(hap: Path) -> bytes:
    if hap.is_dir():
        return (hap / "resources.index").read_bytes()
    if zipfile.is_zipfile(hap):
        with zipfile.ZipFile(hap) as archive:
            names = archive.namelist()
            for name in ("resources.index", "entry/resources.index"):
                if name in names:
                    return archive.read(name)
            raise SystemExit(f"resources.index is missing from {hap}")
    return hap.read_bytes()


def check_index(hap: Path) -> int:
    data = read_index(hap)
    if not data.startswith(b"RestoolV2"):
        print(f"{hap}: not a RestoolV2 resources.index", file=sys.stderr)
        return 1
    if len(data) < 0x8C:
        print(f"{hap}: resources.index is too short", file=sys.stderr)
        return 1
    total = struct.unpack_from("<I", data, 0x80)[0]
    data_offset = struct.unpack_from("<I", data, 0x88)[0]
    if total != len(data):
        print(
            f"{hap}: resources.index size {len(data)} differs from header {total}",
            file=sys.stderr,
        )
        return 1
    if data_offset + 8 > total or data[data_offset : data_offset + 4] != b"DATA":
        print(f"{hap}: DATA chunk is missing at {data_offset:#x}", file=sys.stderr)
        return 1
    data_size = struct.unpack_from("<I", data, data_offset + 4)[0]
    cursor = data_offset + data_size
    if cursor > total:
        print(f"{hap}: DATA chunk overruns resources.index", file=sys.stderr)
        return 1
    count = 0
    while cursor < total:
        if cursor + 2 > total:
            print(f"{hap}: truncated string length at {cursor:#x}", file=sys.stderr)
            return 1
        length = struct.unpack_from("<H", data, cursor)[0]
        cursor += 2
        if length == 0:
            print(f"{hap}: zero-length resource value at {cursor - 2:#x}", file=sys.stderr)
            return 1
        if cursor + length > total:
            print(f"{hap}: truncated resource value at {cursor:#x}", file=sys.stderr)
            return 1
        try:
            text = data[cursor : cursor + length].decode("utf-8")
        except UnicodeDecodeError:
            print(f"{hap}: non-UTF-8 resource value at {cursor:#x}", file=sys.stderr)
            return 1
        if text == "":
            print(f"{hap}: empty resource value at {cursor:#x}", file=sys.stderr)
            return 1
        cursor += length
        count += 1
    if count == 0:
        print(f"{hap}: resources.index has no values", file=sys.stderr)
        return 1
    print(f"{hap}: resources.index {count} values, none empty")
    return 0


def main() -> int:
    targets = sys.argv[1:] or [
        str(ROOT / "ohos/entry/build/default/outputs/default/entry-default-unsigned.hap")
    ]
    if check_source() != 0:
        return 1
    for target in targets:
        if check_index(Path(target)) != 0:
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
