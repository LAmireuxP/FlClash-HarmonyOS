# HarmonyOS NEXT

HarmonyOS NEXT (`ohos`) runs the Flutter UI from `ohos/`, with Concord inside the
VPN extension's process. The details live here because the Dart code only sees
the same mobile service protocol Android uses.

## Processes

- `EntryAbility` hosts the Flutter engine and the platform plugins: `ServicePlugin`
  (`com.follow.clash/service`, `com.follow.clash/service/observation` and
  `com.follow.clash/service/frames`), `AppPlugin` (`com.follow.clash/app`),
  `LinkPlugin` (`com.follow.clash/link`) and `WifiSsidPlugin`
  (`com.follow.clash/wifi_ssid`).
- `VpnExtAbility` hosts the Core. Its `core/src/main/cpp/core.cpp` is a NAPI module over
  `libconcord.so`'s C ABI (`concord_start`, `concord_set_platform_host`,
  `concord_open_callback`, `concord_send`, `concord_close`, `concord_adopt_fd`). The
  extension's `ServiceMachine` runs the same service observation/command protocol as
  Android's `ServiceStateMachine`, with a `CoreClient` over its own Core session.
- The Flutter process has no Core. `OhosFrameChannel` forwards JSON-RPC frames over IPC to the
  extension, which feeds them to a Core session opened with `openSession`; answers and events
  come back as base64 callback frames. `ExtensionBridge` carries commands, observations and
  frames over `@ohos.rpc` and reconnects on demand.

## VPN

`VpnExtAbility` creates the VPN connection with `vpnExtension.createVpnConnection`. The
tunnel takes its addresses, routes and DNS from `VpnOptions` (`service/TunConfig.ets` mirrors
Android's `configureTun`), hands the descriptor to Concord with `concord_adopt_fd`, and
registers the `protect` callback, which calls `vpnConnection.protect` and resolves into the
NAPI bridge. Android's TUN ownership is the same (`HostProfile::ohos` is `android()` with the
HarmonyOS platform name).

## Build

`bash tool/build_ohos_core.sh` builds `concord-ohos` for
`aarch64-unknown-linux-ohos` with the OpenHarmony NDK, including the Tailscale node
library `libconcord_tsnet.so` from `concord/crates/tsnet/go`. The Go library is built with
`DreamistW/go-ohos-port`'s Go 1.27.3 toolchain (`GOOS=openharmony`, `GOARCH=arm64`) and a
target clang from the NDK; `CONCORD_TSNET_REQUIRED=1` makes a missing toolchain or a failed
Go build fail the build instead of shipping a Core without Tailscale. The script looks for the
toolchain in `OHOS_GO_ROOT` (its `go` directory), `/opt/go-ohos-port/go`,
`~/.cache/go-ohos-port/go`, or a `go` on `PATH` whose `go tool dist list` includes
`openharmony/arm64`; a new host unpacks release v0.1.0's
`go-ohos-linux-amd64.tar.gz` (SHA-256
`ab9a6ea86293cf23b2ec478589cd15a32e6e5c18d0b8dac0ca49eb5b939712e6`) into one of those
directories. `python3 tool/ohos_tsnet.py stage` reads Cargo's JSON messages, checks both
libraries are AArch64 OHOS ELF objects with no `libc++_shared.so` dependency, checks
`libconcord.so` embeds the SHA-256 of `libconcord_tsnet.so` and that its SONAME is
`libconcord_tsnet.so`, and copies both libraries into `ohos/core/libs/arm64-v8a/` and
`ohos/entry/libs/arm64-v8a/`.

`bash tool/build_ohos.sh` builds that, checks both libraries are staged, runs
`flutter build hap --no-codesign`, verifies the HAP with
`python3 tool/ohos_tsnet.py verify` (exactly one `libs/arm64-v8a/libconcord.so` and
`libs/arm64-v8a/libconcord_tsnet.so`, embedded pin and SONAME, no `libc++_shared.so`
dependency) and copies the HAP to `dist/`. The build needs the Flutter OpenHarmony SDK
(`OS.ohos` code assets support, `flutter_ohos` engine), the OpenHarmony SDK
(`OHOS_NDK_HOME`), `cargo` with `aarch64-unknown-linux-ohos` (listed in
`concord/rust-toolchain.toml`) and the go-ohos-port Go toolchain above.

At run time the Core finds `libconcord_tsnet.so` beside the mapped `libconcord.so` under the
installed bundle's `libs/<abi>/` directory, verifies the SHA-256 pinned in the Core and
loads it directly, because OpenHarmony's bundle is read-only and rejects `/proc/self/fd`
staging.

`plugins/native` Rust builds for HarmonyOS through Native Assets; desktop-only modules
(hotkey, IPC, tray, window, Linux network/proxy/wifi, Linux app icon) fall back to their
unsupported branches through `target_env = "ohos"`. `plugins/dynamic_color` has its own
`ohos/` HAR that answers the optional channel with the defaults. `setup_hooks` maps
`OS.ohos` to the OHOS Rust triple for the hook's environment.

The service's saved state is also written by Dart to `ohos_service_state.json` in the home
directory (the shared state plus the controller secret and host credential) because HarmonyOS
extensions have no Flutter engine when they start on their own.

## Limits

- HarmonyOS exposes no public installed-app list to a normal app, so per-app access control
  and the package manager rows keep Android-only UI; package icons and the China package
  list come back empty.
- Dynamic color answers `null` and the UI falls back to the app accent, since HarmonyOS does
  not expose the Material tonal palettes.
- Update downloads and APK install use Android's system APIs; HarmonyOS builds update from
  the release page through `url_launcher`.
- MITM CA trust checks return false until a HarmonyOS certificate-store check is added; the
  Core still reads the system CA store for outbound TLS.
