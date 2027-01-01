<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash-HarmonyOS

The HarmonyOS NEXT edition of FlClash, a multi-platform proxy client based on the Concord core. Simple to use, open source and ad-free.

**English** · [简体中文](README_zh_CN.md)

[![Release](https://img.shields.io/github/v/release/LAmireuxP/FlClash-HarmonyOS?style=flat-square&label=release)](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/LAmireuxP/FlClash-HarmonyOS/total?style=flat-square&logo=github)](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases)
[![License](https://img.shields.io/github/license/LAmireuxP/FlClash-HarmonyOS?style=flat-square)](LICENSE)

[Download](#download) · [Changelog](CHANGELOG.md) · [Upstream FlClash](https://github.com/concord-net/FlClash)

</div>

## FlClash-HarmonyOS

FlClash-HarmonyOS is the HarmonyOS NEXT edition of [FlClash](https://github.com/concord-net/FlClash). It is built on FlClash and the Rust [Concord](https://github.com/concord-net/concord) core, uses the Liquid Aura dual-mode UI (light and dark) with optional Liquid Glass, and ships as a native HarmonyOS NEXT HAP for phones and tablets. Download the latest `FlClash-*-ohos-arm64.hap` from [GitHub Releases](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases/latest).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="snapshots/preview-dark.png">
    <img alt="FlClash dashboard on a MacBook and a phone" src="snapshots/preview.png" width="92%">
  </picture>
</p>

## Features

- **HarmonyOS NEXT native HAP** for phones and tablets on arm64, with the Concord core running in the VPN extension in a single VPN session.
- **HarmonyOS platform integrations**: MITM certificate installation and verification, ScanKit QR scanning, ShareKit system sharing and knock-share, launcher shortcuts, a notification disconnect action, linear haptics, system bar styling, and links to VPN and battery settings.
- **Concord core** with rule routing, proxy groups, latency tests, system proxy and TUN mode.
- **Profiles** from a subscription link or a file, with a built-in editor, override scripts, and custom rules, proxies and proxy groups.
- **Live views** of connections, requests, DNS queries and logs.
- **Liquid Aura design with Apple-style interaction**: dynamic color, light and dark themes, continuous corners, sheets that snap between heights, and layouts that adapt from phones to desktops, built on the [prism_ui](https://github.com/chen08209/prism_ui) component library.
- **Backup and restore** through WebDAV or a local file.
- **Open source and ad-free**, licensed under GPL-3.0.

## Download

### HarmonyOS NEXT

Get the latest build from [GitHub Releases](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases/latest), where each release carries `FlClash-<version>-ohos-arm64.hap`.

| Platform | Packages | Notes |
| --- | --- | --- |
| HarmonyOS NEXT | `FlClash-<version>-ohos-arm64.hap` (arm64) | Built unsigned (`flutter build hap --no-codesign`); sign the HAP for your device before installing. |

### Upstream FlClash packages

The Android and desktop packages below are published by the upstream [FlClash](https://github.com/concord-net/FlClash) project. Get them from its [GitHub Releases](https://github.com/concord-net/FlClash/releases/latest) or its [website](https://concord-net.github.io/FlClash#download), which picks the right file for your device.

| Platform | Packages | Notes |
| --- | --- | --- |
| Android | APK for `arm64` (arm64-v8a), `armv7` (armeabi-v7a) and `amd64` (x86_64) | Most phones use `arm64`. Also on the upstream F-Droid repository below. |
| Windows 10 and later | Installer (`.exe`) or portable `.zip`, for x64 and ARM64 | Pick ARM64 on Snapdragon and other ARM laptops. |
| macOS 12 and later | DMG for Apple Silicon and Intel | Also on Homebrew. |
| Linux | `.deb`, `.rpm` and AppImage, for x64 and ARM64 | See the tray note below. |

<p>
  <a href="https://chen08209.github.io/FlClash-fdroid-repo/repo?fingerprint=789D6D32668712EF7672F9E58DEEB15FBD6DCEEC5AE7A4371EA72F2AAE8A12FD"><img alt="Get it on F-Droid" src="snapshots/get-it-on-fdroid.svg" height="56"></a>
  <a href="https://github.com/concord-net/FlClash/releases/latest"><img alt="Get it on GitHub" src="snapshots/get-it-on-github.svg" height="56"></a>
</p>

**Homebrew** (upstream)

```bash
brew tap chen08209/tap
brew install --cask flclash
```

**macOS first launch** (upstream)

The app is not notarized, so macOS refuses to open it the first time. After dragging it to Applications, run
`xattr -dr com.apple.quarantine /Applications/FlClash*.app`, or choose Open Anyway under System Settings > Privacy &
Security. Later updates install from inside the app.

**Linux tray icon** (upstream)

The tray icon is a StatusNotifierItem. KDE Plasma, XFCE and most panels show it as is; GNOME needs the
AppIndicator and KStatusNotifierItem Support extension.

**Unattended desktop** (upstream)

FlClash starts the core only after the disclaimer is accepted. Where nobody can click it, such as a container, set
`FLCLASH_ACCEPT_DISCLAIMER=1` in the app's environment to accept it on first launch.

## Usage

**Import a profile from a link.** Opening a link in this form imports the subscription into FlClash. The `clashmeta://`
and `flclash://` schemes work the same way.

```text
clash://install-config?url=<URL-encoded subscription link>
```

**Automate on Android.** Tasker, MacroDroid and similar apps can start, stop or toggle the proxy by starting an
activity with one of these actions:

```text
com.follow.clash.action.START
com.follow.clash.action.STOP
com.follow.clash.action.TOGGLE
```

From a computer, the same works over adb:

```bash
adb shell am start -a com.follow.clash.action.TOGGLE
```

**HarmonyOS NEXT launcher shortcuts** use the same native shortcuts for starting, stopping or toggling the VPN and
switching the outbound mode from a long press on the app icon.

## Support

Starring the repository is the easiest way to support the project. Bugs and feature requests for the HarmonyOS edition
go to [GitHub Issues](https://github.com/LAmireuxP/FlClash-HarmonyOS/issues). Upstream FlClash's
[Telegram channel](https://t.me/FlClash) and [issues](https://github.com/concord-net/FlClash/issues) cover the upstream
project.

<a href="https://star-history.com/#LAmireuxP/FlClash-HarmonyOS&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=LAmireuxP/FlClash-HarmonyOS&type=Date&theme=dark">
    <img alt="Star history" src="https://api.star-history.com/svg?repos=LAmireuxP/FlClash-HarmonyOS&type=Date" width="640">
  </picture>
</a>

## Acknowledgements

FlClash-HarmonyOS is built on [FlClash](https://github.com/concord-net/FlClash) by concord-net and on the
[Concord](https://github.com/concord-net/concord) core, with components from
[prism_ui](https://github.com/chen08209/prism_ui). Thanks to the upstream authors and contributors.

## License

FlClash-HarmonyOS is released under the [GPL-3.0 license](LICENSE), as is upstream FlClash.
