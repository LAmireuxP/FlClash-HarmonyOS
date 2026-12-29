#!/usr/bin/env python3
"""Fail when an OHOS resource value is empty or nests a $string: reference, in source or in a built HAP.

Some HAP parsers (and the debug helper used on device) raise RangeError -1 on a
zero-length value in resources.index, so an empty string must never ship.
A string.json value such as "$string:app_name" becomes a numeric resource id
that single-layer parsers show as "$string:50331648", so ability labels must be
literals and the compiled table must hold no "$string:" value.
"""

import io
import json
import re
import struct
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def check_versions() -> int:
    pubspec = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([^\s+]+)\+(\d+)\s*$", pubspec, re.MULTILINE)
    if match is None:
        print("pubspec.yaml has no version: <name>+<code>", file=sys.stderr)
        return 1
    version, code = match.group(1), match.group(2)
    app = (ROOT / "ohos/AppScope/app.json5").read_text(encoding="utf-8")
    name_match = re.search(r'"versionName"\s*:\s*"([^"]*)"', app)
    code_match = re.search(r'"versionCode"\s*:\s*(\d+)', app)
    if name_match is None or code_match is None:
        print("ohos/AppScope/app.json5 has no versionName/versionCode", file=sys.stderr)
        return 1
    app_version = name_match.group(1)
    app_code = code_match.group(1)
    if app_version != version or app_code != code:
        print(
            f"version mismatch: pubspec.yaml {version}+{code} "
            f"vs ohos/AppScope/app.json5 {app_version}+{app_code}",
            file=sys.stderr,
        )
        return 1
    print(f"versions: {version}+{code} matches ohos/AppScope/app.json5")
    return 0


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
                    name = entry.get("name")
                    if isinstance(name, str) and name.endswith("_label") and value.startswith("$string:"):
                        print(
                            f"nested reference {value!r} for label {name!r} in {path.relative_to(ROOT)}",
                            file=sys.stderr,
                        )
                        return 1
    print(f"source resources: {checked} values, none empty, no nested $string: labels")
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
        if text.startswith("$string:"):
            print(f"{hap}: nested $string: reference {text!r} at {cursor:#x}", file=sys.stderr)
            return 1
        cursor += length
        count += 1
    if count == 0:
        print(f"{hap}: resources.index has no values", file=sys.stderr)
        return 1
    print(f"{hap}: resources.index {count} values, none empty, no nested $string: references")
    return 0


def main() -> int:
    targets = sys.argv[1:] or [
        str(ROOT / "ohos/entry/build/default/outputs/default/entry-default-unsigned.hap")
    ]
    if check_versions() != 0:
        return 1
    if check_source() != 0:
        return 1
    for target in targets:
        if check_index(Path(target)) != 0:
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
