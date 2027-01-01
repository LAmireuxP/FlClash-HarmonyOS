<div align="center">

<img src="assets/images/icon.png" alt="FlClash" width="88">

# FlClash-HarmonyOS

FlClash 的鸿蒙 NEXT 版本，基于 Concord 内核的多平台代理客户端，简单易用，开源无广告。

[English](README.md) · **简体中文**

[![Release](https://img.shields.io/github/v/release/LAmireuxP/FlClash-HarmonyOS?style=flat-square&label=release)](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/LAmireuxP/FlClash-HarmonyOS/total?style=flat-square&logo=github)](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases)
[![License](https://img.shields.io/github/license/LAmireuxP/FlClash-HarmonyOS?style=flat-square)](LICENSE)

[下载](#下载) · [更新日志](CHANGELOG.md) · [上游 FlClash](https://github.com/concord-net/FlClash)

</div>

## FlClash-HarmonyOS 鸿蒙版

FlClash-HarmonyOS 是 [FlClash](https://github.com/concord-net/FlClash) 的鸿蒙 NEXT 版，基于 FlClash 与 Rust [Concord](https://github.com/concord-net/concord) 内核，采用液态光感双模式 UI（浅色/深色，可选液态玻璃），以原生 HarmonyOS NEXT HAP 形式支持手机与平板。请从 [GitHub Releases](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases/latest) 下载最新的 `FlClash-*-ohos-arm64.hap`。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="snapshots/preview-dark.png">
    <img alt="FlClash 在 MacBook 与手机上的仪表盘" src="snapshots/preview.png" width="92%">
  </picture>
</p>

## 功能

- **HarmonyOS NEXT 原生 HAP**，面向 arm64 手机与平板，Concord 内核运行在 VPN 扩展中以单一 VPN 会话工作。
- **鸿蒙平台特性**：MITM 证书安装与核验、ScanKit 扫码、ShareKit 系统分享与碰一碰、桌面长按快捷方式、通知栏快捷断开、线性马达触感、状态栏反色，以及 VPN 与电池设置直达。
- **Concord 内核**：规则分流、代理组、延迟测试、系统代理与 TUN 模式。
- **配置管理**：通过订阅链接或文件导入配置，内置编辑器，支持覆写脚本以及自定义规则、代理和代理组。
- **实时查看**连接、请求、DNS 查询和日志。
- **液态光感设计，融合 Apple 式交互**：支持动态取色、浅色与深色主题，连续曲率圆角，弹出面板可在几档高度间吸附，布局随屏幕从手机到桌面自适应；界面组件来自 [prism_ui](https://github.com/chen08209/prism_ui)。
- **备份与恢复**：通过 WebDAV 或本地文件。
- **开源无广告**，以 GPL-3.0 协议发布。

## 下载

### HarmonyOS NEXT

请从 [GitHub Releases](https://github.com/LAmireuxP/FlClash-HarmonyOS/releases/latest) 获取最新版本，每个发布都附带 `FlClash-<版本>-ohos-arm64.hap`。

| 平台 | 安装包 | 说明 |
| --- | --- | --- |
| HarmonyOS NEXT | `FlClash-<版本>-ohos-arm64.hap`（arm64） | 以未签名方式构建（`flutter build hap --no-codesign`），安装前需为你的设备签名。 |

### 上游 FlClash 安装包

下方的 Android 与桌面端安装包由上游 [FlClash](https://github.com/concord-net/FlClash) 项目发布。请从它的 [GitHub Releases](https://github.com/concord-net/FlClash/releases/latest) 或[官网](https://concord-net.github.io/FlClash/zh#download)获取，官网会自动为你的设备选好安装包。

| 平台 | 安装包 | 说明 |
| --- | --- | --- |
| Android | `arm64`（arm64-v8a）、`armv7`（armeabi-v7a）、`amd64`（x86_64）三种 APK | 绝大多数手机选 `arm64`。也可以通过下方的上游 F-Droid 仓库安装。 |
| Windows 10 及以上 | 安装版（`.exe`）或便携版（`.zip`），分 x64 与 ARM64 | 骁龙等 ARM 架构笔记本选 ARM64。 |
| macOS 12 及以上 | Apple Silicon 与 Intel 两种 DMG | 也可以通过 Homebrew 安装。 |
| Linux | `.deb`、`.rpm` 和 AppImage，分 x64 与 ARM64 | 托盘依赖见下方说明。 |

<p>
  <a href="https://chen08209.github.io/FlClash-fdroid-repo/repo?fingerprint=789D6D32668712EF7672F9E58DEEB15FBD6DCEEC5AE7A4371EA72F2AAE8A12FD"><img alt="Get it on F-Droid" src="snapshots/get-it-on-fdroid.svg" height="56"></a>
  <a href="https://github.com/concord-net/FlClash/releases/latest"><img alt="Get it on GitHub" src="snapshots/get-it-on-github.svg" height="56"></a>
</p>

**Homebrew**（上游）

```bash
brew tap chen08209/tap
brew install --cask flclash
```

**macOS 首次打开**（上游）

应用未经 Apple 公证，macOS 第一次会拒绝打开。拖进“应用程序”后运行
`xattr -dr com.apple.quarantine /Applications/FlClash*.app`，或在“系统设置 > 隐私与安全性”里点“仍要打开”。之后的更新在应用内直接安装。

**Linux 托盘图标**（上游）

托盘图标是 StatusNotifierItem。KDE Plasma、XFCE 和多数面板直接显示；GNOME 需要安装 AppIndicator and KStatusNotifierItem Support 扩展。

**无人值守的桌面环境**（上游）

FlClash 要在免责声明被接受后才会启动核心。在容器等无人点击的环境里，可在应用的环境变量中设置
`FLCLASH_ACCEPT_DISCLAIMER=1`，首次启动时即视为接受。

## 使用

**通过链接导入配置。** 打开下面格式的链接，即可把订阅导入 FlClash。`clashmeta://` 和 `flclash://` 开头的链接同样可用。

```text
clash://install-config?url=<经过 URL 编码的订阅链接>
```

**Android 自动化。** Tasker、MacroDroid 等应用可以用下面的 Action 启动 Activity，从而启动、停止或切换代理：

```text
com.follow.clash.action.START
com.follow.clash.action.STOP
com.follow.clash.action.TOGGLE
```

在电脑上也可以通过 adb 触发：

```bash
adb shell am start -a com.follow.clash.action.TOGGLE
```

**HarmonyOS NEXT 桌面快捷方式** 使用相同的原生快捷方式，长按应用图标即可启动、停止或切换 VPN，以及切换出站模式。

## 支持

给仓库点一个 Star 是支持项目最简单的方式。鸿蒙版的问题与功能建议请提交到
[GitHub Issues](https://github.com/LAmireuxP/FlClash-HarmonyOS/issues)；上游 FlClash 的
[Telegram 频道](https://t.me/FlClash)与 [Issues](https://github.com/concord-net/FlClash/issues)对应上游项目。

<a href="https://star-history.com/#LAmireuxP/FlClash-HarmonyOS&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=LAmireuxP/FlClash-HarmonyOS&type=Date&theme=dark">
    <img alt="Star history" src="https://api.star-history.com/svg?repos=LAmireuxP/FlClash-HarmonyOS&type=Date" width="640">
  </picture>
</a>

## 致谢

FlClash-HarmonyOS 基于 concord-net 的 [FlClash](https://github.com/concord-net/FlClash) 与
[Concord](https://github.com/concord-net/concord) 内核构建，界面组件来自
[prism_ui](https://github.com/chen08209/prism_ui)。感谢上游作者与贡献者。

## 许可证

FlClash-HarmonyOS 与上游 FlClash 一样以 [GPL-3.0 协议](LICENSE)发布。
