#!/usr/bin/env python3
"""Fail when an OHOS resource value is empty or nests a $string: reference, in source or in a built HAP.

Some HAP parsers (and the debug helper used on device) raise RangeError -1 on a
zero-length value in resources.index, so an empty string must never ship.
A string.json value such as "$string:app_name" becomes a numeric resource id
that single-layer parsers show as "$string:50331648", so no string value may
nest a reference and the compiled table must hold no "$string:" value.
The bundled Mozilla CA root store must also be non-empty, and the HAP must not
reintroduce a blocked VPN/background, camera, or clipboard permission.
"""

import io
import json
import re
import struct
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CA_BUNDLE = Path("concord/assets/ca-certificates.crt")
CA_ENTRY_SUFFIX = "resources/rawfile/flutter_assets/concord/assets/ca-certificates.crt"
CA_MIN_BYTES = 50 * 1024
BLOCKED_PERMISSIONS = {
    "ohos.permission.MANAGE_VPN",
    "ohos.permission.KEEP_BACKGROUND_RUNNING",
    "ohos.permission.KEEP_BACKGROUND_RUNNING_ON_BACKGROUND",
    "ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM",
    "ohos.permission.TASK_KEEPING",
    "ohos.permission.CAMERA",
    "ohos.permission.READ_PASTEBOARD",
    "ohos.permission.READ_MEDIA",
    "ohos.permission.WRITE_MEDIA",
}
ALLOWED_PERMISSIONS = {
    "ohos.permission.INTERNET",
    "ohos.permission.GET_WIFI_INFO",
    "ohos.permission.GET_NETWORK_INFO",
    "ohos.permission.ACCESS_CERT_MANAGER",
    "ohos.permission.VIBRATE",
    "ohos.permission.USE_FRAUD_APP_PICKER",
}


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
                    if value.startswith("$string:"):
                        print(
                            f"nested reference {value!r} for {entry.get('name')!r} in {path.relative_to(ROOT)}",
                            file=sys.stderr,
                        )
                        return 1
    print(f"source resources: {checked} values, none empty, no nested $string: references")
    return 0


def check_source_permissions() -> int:
    path = ROOT / "ohos/entry/src/main/module.json5"
    text = path.read_text(encoding="utf-8")
    match = re.search(r'"requestPermissions"\s*:\s*\[(.*?)\n\s*\]', text, re.DOTALL)
    if match is None:
        print("module.json5 has no requestPermissions block", file=sys.stderr)
        return 1
    names = re.findall(r'"name"\s*:\s*"([^"]+)"', match.group(1))
    for name in names:
        if name in BLOCKED_PERMISSIONS:
            print(f"module.json5 requests blocked permission {name}", file=sys.stderr)
            return 1
    unexpected = [name for name in names if name not in ALLOWED_PERMISSIONS]
    if unexpected:
        print(f"module.json5 requests unexpected permissions: {unexpected}", file=sys.stderr)
        return 1
    missing = sorted(ALLOWED_PERMISSIONS.difference(names))
    if missing:
        print(f"module.json5 is missing permissions: {missing}", file=sys.stderr)
        return 1
    print(f"source permissions: {len(names)} allowed, none blocked")
    return 0


def check_source_ca() -> int:
    path = ROOT / CA_BUNDLE
    if not path.is_file():
        print(f"missing CA bundle: {CA_BUNDLE}", file=sys.stderr)
        return 1
    size = path.stat().st_size
    if size < CA_MIN_BYTES:
        print(f"CA bundle {CA_BUNDLE} is {size} B, expected at least {CA_MIN_BYTES} B", file=sys.stderr)
        return 1
    if b"BEGIN CERTIFICATE" not in path.read_bytes():
        print(f"CA bundle {CA_BUNDLE} holds no certificate", file=sys.stderr)
        return 1
    print(f"CA bundle: {size} bytes")
    return 0


def module_entries(hap: Path) -> list[tuple[str, bytes]]:
    if hap.is_dir():
        entries = []
        for path in sorted(hap.rglob("module.json")):
            entries.append((str(path.relative_to(hap)), path.read_bytes()))
        return entries
    if zipfile.is_zipfile(hap):
        with zipfile.ZipFile(hap) as archive:
            return [
                (name, archive.read(name))
                for name in archive.namelist()
                if name == "module.json" or name.endswith("/module.json")
            ]
    return []


def check_permissions(hap: Path) -> int:
    entries = module_entries(hap)
    if not entries:
        print(f"{hap}: module.json is missing", file=sys.stderr)
        return 1
    found = 0
    for name, payload in entries:
        try:
            data = json.loads(payload.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            print(f"{hap}: unreadable {name}: {error}", file=sys.stderr)
            return 1
        module = data.get("module")
        if not isinstance(module, dict):
            continue
        permissions = module.get("requestPermissions")
        if not isinstance(permissions, list):
            continue
        for permission in permissions:
            if not isinstance(permission, dict):
                continue
            permission_name = permission.get("name")
            if not isinstance(permission_name, str):
                continue
            found += 1
            if permission_name in BLOCKED_PERMISSIONS:
                print(f"{hap}: blocked permission {permission_name} in {name}", file=sys.stderr)
                return 1
    print(f"{hap}: {found} requested permissions, none blocked")
    return 0


def check_hap_ca(hap: Path) -> int:
    if hap.is_dir():
        candidates = [path for path in hap.rglob("ca-certificates.crt") if "flutter_assets" in path.parts]
    elif zipfile.is_zipfile(hap):
        with zipfile.ZipFile(hap) as archive:
            candidates = [
                name for name in archive.namelist()
                if name.endswith(CA_ENTRY_SUFFIX) or (
                    name.endswith("concord/assets/ca-certificates.crt") and "flutter_assets" in name
                )
            ]
            if not candidates:
                print(f"{hap}: bundled CA certificate is missing", file=sys.stderr)
                return 1
            size = archive.getinfo(candidates[0]).file_size
            if size < CA_MIN_BYTES:
                print(f"{hap}: bundled CA certificate is {size} B", file=sys.stderr)
                return 1
            payload = archive.read(candidates[0])
            if b"BEGIN CERTIFICATE" not in payload:
                print(f"{hap}: bundled CA certificate holds no certificate", file=sys.stderr)
                return 1
            print(f"{hap}: CA bundle {size} bytes")
            return 0
    else:
        print(f"{hap}: unreadable HAP", file=sys.stderr)
        return 1
    if not candidates:
        print(f"{hap}: bundled CA certificate is missing", file=sys.stderr)
        return 1
    path = candidates[0]
    size = path.stat().st_size
    if size < CA_MIN_BYTES or b"BEGIN CERTIFICATE" not in path.read_bytes():
        print(f"{hap}: bundled CA certificate is invalid ({size} B)", file=sys.stderr)
        return 1
    print(f"{hap}: CA bundle {size} bytes")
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
    source_only = "--source-only" in sys.argv[1:]
    targets = [arg for arg in sys.argv[1:] if not arg.startswith("--")]
    if not targets and not source_only:
        targets = [
            str(ROOT / "ohos/entry/build/default/outputs/default/entry-default-unsigned.hap")
        ]
    if check_versions() != 0:
        return 1
    if check_source() != 0:
        return 1
    if check_source_permissions() != 0:
        return 1
    if check_source_ca() != 0:
        return 1
    for target in targets:
        hap = Path(target)
        if check_index(hap) != 0:
            return 1
        if check_hap_ca(hap) != 0:
            return 1
        if check_permissions(hap) != 0:
            return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
