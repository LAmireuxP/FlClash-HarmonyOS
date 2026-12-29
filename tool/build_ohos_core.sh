#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

ensure_ca_bundle() {
  local bundle="$root/concord/assets/ca-certificates.crt"
  if [[ -s "$bundle" ]] && grep -q 'BEGIN CERTIFICATE' "$bundle"; then
    return
  fi
  echo "Fetching the Mozilla CA bundle into concord/assets/ca-certificates.crt" >&2
  mkdir -p "$(dirname "$bundle")"
  local tmp="${bundle}.tmp"
  if ! curl -fsSL --retry 3 -o "$tmp" "https://curl.se/ca/cacert.pem"; then
    rm -f "$tmp"
    echo "unable to download the CA bundle" >&2
    exit 1
  fi
  if [[ ! -s "$tmp" ]] || ! grep -q 'BEGIN CERTIFICATE' "$tmp"; then
    rm -f "$tmp"
    echo "the downloaded CA bundle is empty or invalid" >&2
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

target_dir="${CARGO_TARGET_DIR:-${root}/concord/target}"
(
  cd concord
  cargo build --release --locked --target "$triple" -p concord-ohos
)

built="${target_dir}/${triple}/release/libconcord_ohos.so"
if [[ ! -f "$built" ]]; then
  echo "missing ${built}" >&2
  exit 1
fi
for dir in "${root}/ohos/core/libs/${abi}" "${root}/ohos/entry/libs/${abi}"; do
  mkdir -p "$dir"
  cp "$built" "$dir/libconcord.so"
done
echo "libconcord.so -> ohos/core/libs/${abi}/libconcord.so"
