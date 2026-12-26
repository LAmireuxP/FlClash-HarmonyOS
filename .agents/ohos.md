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
`aarch64-unknown-linux-ohos` with the OpenHarmony NDK and copies `libconcord.so` into
`ohos/core/libs/arm64-v8a/` and `ohos/entry/libs/arm64-v8a/`. `bash tool/build_ohos.sh`
runs that, then `flutter build hap --no-codesign`, and copies the HAP to `dist/`. The build
needs the Flutter OpenHarmony SDK (`OS.ohos` code assets support, `flutter_ohos` engine),
the OpenHarmony SDK (`OHOS_NDK_HOME`), `cargo` with `aarch64-unknown-linux-ohos` (listed in
`concord/rust-toolchain.toml`) and the Go toolchain only for the Tailscale library, which is
not built for HarmonyOS.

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
