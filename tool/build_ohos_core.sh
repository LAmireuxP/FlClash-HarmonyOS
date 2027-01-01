#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

# Pinned like .github/workflows/build.yaml; override CA_BUNDLE / CA_BUNDLE_SHA256 for a newer bundle.
ca_bundle="${CA_BUNDLE:-cacert-2026-09-25.pem}"
ca_bundle_sha256="${CA_BUNDLE_SHA256:-a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505}"

ensure_ca_bundle() {
  local bundle="$root/concord/assets/ca-certificates.crt"
  if [[ -s "$bundle" ]] && grep -q 'BEGIN CERTIFICATE' "$bundle"; then
    return
  fi
  echo "Fetching the Mozilla CA bundle into concord/assets/ca-certificates.crt" >&2
  mkdir -p "$(dirname "$bundle")"
  local tmp="${bundle}.tmp"
  if ! curl -fsSL --retry 3 -o "$tmp" "https://curl.se/ca/${ca_bundle}"; then
    rm -f "$tmp"
    echo "unable to download the CA bundle" >&2
    exit 1
  fi
  if [[ ! -s "$tmp" ]] || ! grep -q 'BEGIN CERTIFICATE' "$tmp"; then
    rm -f "$tmp"
    echo "the downloaded CA bundle is empty or invalid" >&2
    exit 1
  fi
  local actual
  actual="$(sha256sum "$tmp" | awk '{print $1}')"
  if [[ "${actual,,}" != "${ca_bundle_sha256,,}" ]]; then
    rm -f "$tmp"
    echo "the downloaded CA bundle sha256 ${actual} does not match ${ca_bundle_sha256}" >&2
    exit 1
  fi
  mv "$tmp" "$bundle"
}

ensure_ca_bundle

arch="arm64"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch)
      arch="$2"
      shift 2
      ;;
    --arch=*)
      arch="${1#*=}"
      shift
      ;;
    *)
      echo "usage: $0 [--arch arm64]" >&2
      exit 2
      ;;
  esac
done

case "$arch" in
  arm64)
    triple="aarch64-unknown-linux-ohos"
    abi="arm64-v8a"
    clang_prefix="aarch64-unknown-linux-ohos"
    ;;
  *)
    echo "unsupported HarmonyOS architecture: $arch" >&2
    exit 2
    ;;
esac

if [[ -z "${OHOS_NDK_HOME:-}" ]]; then
  if [[ -n "${OHOS_SDK_HOME:-}" && -d "${OHOS_SDK_HOME}/native" ]]; then
    OHOS_NDK_HOME="${OHOS_SDK_HOME}"
  else
    echo "OHOS_NDK_HOME (the HarmonyOS SDK root carrying native/) is not set" >&2
    exit 1
  fi
fi

if [[ -d "${OHOS_NDK_HOME}/native" ]]; then
  ndk="${OHOS_NDK_HOME}/native"
else
  ndk="${OHOS_NDK_HOME}"
fi

llvm_bin="${ndk}/llvm/bin"
clang="${llvm_bin}/${clang_prefix}-clang"
clangxx="${llvm_bin}/${clang_prefix}-clang++"
if [[ ! -x "$clang" ]]; then
  clang="${llvm_bin}/clang"
  clangxx="${llvm_bin}/clang++"
  export CFLAGS_${triple//-/_}="--target=${clang_prefix}"
  export CXXFLAGS_${triple//-/_}="--target=${clang_prefix}"
fi
if [[ ! -x "$clang" ]]; then
  echo "no HarmonyOS clang under ${llvm_bin}" >&2
  exit 1
fi
ar="${llvm_bin}/llvm-ar"
if [[ ! -x "$ar" ]]; then
  ar="$(command -v llvm-ar || true)"
fi
underscored="${triple//-/_}"
export "CC_${underscored}=${clang}"
export "CXX_${underscored}=${clangxx}"
export "AR_${underscored}=${ar}"
export "CARGO_TARGET_${underscored^^}_LINKER=${clang}"
export "CARGO_TARGET_${underscored^^}_AR=${ar}"
export "CARGO_TARGET_${underscored^^}_RUSTFLAGS=-Lnative=${ndk}/llvm/lib/aarch64-linux-ohos"
export BORING_BSSL_RUST_CPPLIB=c++_static
export CONCORD_PRODUCT_NAME="${CONCORD_PRODUCT_NAME:-FlClash}"
toolchain="${ndk}/build/cmake/ohos.toolchain.cmake"
if [[ -f "$toolchain" ]]; then
  export "CMAKE_TOOLCHAIN_FILE_${underscored}=${toolchain}"
  export OHOS_ARCH="${abi}"
fi
export CMAKE="${ndk}/build-tools/cmake/bin/cmake"
export "CMAKE_GENERATOR_${underscored}=Ninja"
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-8}"
export "BINDGEN_EXTRA_CLANG_ARGS_${underscored}=--sysroot=${ndk}/sysroot --target=${clang_prefix}"

bash "$root/tool/apply_ohos_patches.sh" concord

find_ohos_go() {
  local candidate
  for candidate in \
    "${OHOS_GO_ROOT:-}" \
    "${OHOS_GO_ROOT:+${OHOS_GO_ROOT}/go}" \
    "/opt/go-ohos-port/go" \
    "${XDG_CACHE_HOME:-$HOME/.cache}/go-ohos-port/go" \
    "$HOME/go-ohos-port/go"; do
    if [[ -n "$candidate" && -x "$candidate/bin/go" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  if command -v go >/dev/null 2>&1 && go tool dist list 2>/dev/null | grep -qx 'openharmony/arm64'; then
    dirname "$(dirname "$(command -v go)")"
    return 0
  fi
  return 1
}

# The Tailscale node library is built by concord-tsnet's build script with go-ohos-port.
if ! go_root="$(find_ohos_go)"; then
  echo "no OpenHarmony Go toolchain found (go-ohos-port v0.1.0, Go 1.27.3)" >&2
  echo "download go-ohos-linux-amd64.tar.gz from DreamistW/go-ohos-port v0.1.0 (sha256 ab9a6ea86293cf23b2ec478589cd15a32e6e5c18d0b8dac0ca49eb5b939712e6)," >&2
  echo "extract it under /opt/go-ohos-port or ~/.cache/go-ohos-port, or set OHOS_GO_ROOT to its go directory" >&2
  exit 1
fi
export GOROOT="$go_root"
export GO="${go_root}/bin/go"
export PATH="${go_root}/bin:${PATH}"
export CONCORD_TSNET_REQUIRED=1

messages="$(mktemp)"
trap 'rm -f "$messages"' EXIT
(
  cd concord
  cargo build --release --locked --target "$triple" -p concord-ohos \
    --message-format=json-render-diagnostics > "$messages"
)

python3 "$root/tool/ohos_tsnet.py" stage "$messages" \
  "${root}/ohos/core/libs/${abi}" "${root}/ohos/entry/libs/${abi}"
echo "libconcord.so + libconcord_tsnet.so -> ohos/core/libs/${abi}/ and ohos/entry/libs/${abi}/"
