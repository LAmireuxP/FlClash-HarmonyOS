#!/usr/bin/env python3
"""Point Flutter's OHOS code-asset target at the OHOS package fork in Pub."""

import os
import sys
from pathlib import Path

targets = (
    Path(os.environ["FLUTTER_ROOT"])
    / "packages/flutter_tools/lib/src/isolated/native_assets/targets.dart"
)
if not targets.is_file():
    sys.exit(f"{targets} is missing; check FLUTTER_ROOT")

source = targets.read_text(encoding="utf-8")
start = source.find("final class OhosAssetTarget")
if start < 0:
    sys.exit("OhosAssetTarget is missing from targets.dart; update this patch")

end = source.find("final class", start + 1)
if end < 0:
    sys.exit("OhosAssetTarget has no following class; update this patch")

block = source[start:end]
old = """        // TODO(ohos): Revert to OS.ohos once hosted package:code_assets
        // recognizes OHOS.
        targetOS: OS.linux,"""
changed = False
if "targetOS: OS.ohos," in block:
    print("targets.dart already targets OS.ohos")
elif old in block:
    targets.write_text(
        source[:start] + block.replace(old, "        targetOS: OS.ohos,") + source[end:],
        encoding="utf-8",
    )
    changed = True
    print("targeted OS.ohos in targets.dart")
else:
    sys.exit("targetOS: OS.linux is missing from OhosAssetTarget; update this patch")

if changed:
    for name in ("flutter_tools.snapshot", "flutter_tools.stamp"):
        stamp = Path(os.environ["FLUTTER_ROOT"]) / "bin/cache" / name
        if stamp.exists():
            stamp.unlink()
            print(f"removed bin/cache/{name}")
