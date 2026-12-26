# FlClash for HarmonyOS NEXT

The `ohos/` project hosts Flutter's UI on HarmonyOS NEXT. The Concord core runs
inside the VPN extension process, behind `core/src/main/cpp/core.cpp`, a NAPI
wrapper over Concord's `libconcord.so` C ABI. `VpnExtAbility` owns the service
state machine, the JSON-RPC session, the VPN tunnel and the usage spool; the
Flutter process talks to it over IPC.

## Patches

The `concord` and `plugins/prism_ui` submodules are pinned to upstream commits.
The HarmonyOS build needs two small source changes that upstream does not carry:

- `patches/concord.patch` adds the HarmonyOS Rust target to `concord/rust-toolchain.toml`.
- `patches/prism_ui.patch` teaches `prism_ui` about `TargetPlatform.ohos`.

The patches live outside the submodules so their pointers stay clean and
reproducible. `tool/build_ohos.sh` and `tool/build_ohos_core.sh` apply them
automatically before building. To run `flutter analyze` or `flutter test`
against a fresh checkout, apply them explicitly:

```bash
git submodule update --init --recursive
bash tool/apply_ohos_patches.sh
```

The script is idempotent and only touches the two submodule working trees.

## Build

Build from a Linux or macOS host with the OpenHarmony SDK (`OHOS_NDK_HOME`) and
the Flutter OpenHarmony SDK on `PATH`:

```bash
bash tool/build_ohos.sh --env pre
```

The script builds `libconcord.so` for `aarch64-unknown-linux-ohos`, runs
`flutter build hap --no-codesign`, and copies the unsigned HAP into `dist/` as
`FlClash-<version>-ohos-arm64.hap`. The build also needs `cargo` with the
HarmonyOS target from `concord/rust-toolchain.toml`, and the Flutter OHOS SDK's
`OS.ohos` native-assets support.

The build artifacts (`dist/`, `ohos/build/`, `ohos/**/oh_modules/`, shared
libraries under `ohos/**/libs/`) are ignored by git; only the source tree is
committed.
