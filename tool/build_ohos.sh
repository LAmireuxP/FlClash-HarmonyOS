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

ensure_geo_gz() {
  local source="$1"
  local target="${source}.gz"
  if [[ ! -f "$source" ]]; then
    return
  fi
  if [[ ! -f "$target" || "$source" -nt "$target" ]]; then
    gzip -9 -k -f "$source"
  fi
}

apply_dependency_patches() {
  local pkg_root
  pkg_root="$(python3 - <<'PY'
import json
import urllib.parse
from pathlib import Path

config = Path('.dart_tool/package_config.json')
data = json.loads(config.read_text(encoding='utf-8'))
for package in data['packages']:
    if package['name'] != 'mobile_scanner':
        continue
    uri = package['rootUri']
    if uri.startswith('file://'):
        print(urllib.parse.unquote(uri[7:]))
    else:
        print((config.parent / uri).resolve())
    break
PY
)"
  if [[ -z "$pkg_root" || ! -d "$pkg_root" ]]; then
    echo "mobile_scanner is not resolved; run flutter pub get first" >&2
    exit 1
  fi
  local patch="$root/patches/mobile_scanner_ohos.patch"
  if git -C "$pkg_root" apply --reverse --check "$patch" >/dev/null 2>&1; then
    echo "patches/mobile_scanner_ohos.patch already applied"
    return
  fi
  if ! git -C "$pkg_root" apply --check "$patch" >/dev/null 2>&1; then
    echo "unable to apply patches/mobile_scanner_ohos.patch to mobile_scanner" >&2
    exit 1
  fi
  git -C "$pkg_root" apply "$patch"
  echo "applied patches/mobile_scanner_ohos.patch to mobile_scanner"
}

env_name="stable"
skip_core=0
verbose=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      env_name="$2"
      shift 2
      ;;
    --env=*)
      env_name="${1#*=}"
      shift
      ;;
    --skip-core)
      skip_core=1
      shift
      ;;
    -v|--verbose)
      verbose=1
      shift
      ;;
    *)
      echo "usage: $0 [--env dev|pre|stable] [--skip-core] [-v]" >&2
      exit 2
      ;;
  esac
done

ensure_ca_bundle
ensure_geo_gz assets/data/GEOIP.metadb
ensure_geo_gz assets/data/GEOSITE.dat

if [[ "$skip_core" != 1 ]]; then
  bash tool/build_ohos_core.sh --arch arm64
fi

for lib in \
  "ohos/core/libs/arm64-v8a/libconcord.so" \
  "ohos/entry/libs/arm64-v8a/libconcord.so" \
  "ohos/core/libs/arm64-v8a/libconcord_tsnet.so" \
  "ohos/entry/libs/arm64-v8a/libconcord_tsnet.so"; do
  if [[ ! -s "$lib" ]]; then
    echo "missing ${lib}; build the Concord libraries first or drop --skip-core" >&2
    exit 1
  fi
done

printf '{"APP_ENV":"%s"}\n' "$env_name" > env.json

flutter pub get
apply_dependency_patches
args=(build hap --no-codesign --no-pub --dart-define-from-file=env.json)
if [[ "$verbose" == 1 ]]; then
  args+=(--verbose)
fi
bash "$root/tool/apply_ohos_patches.sh" plugins/prism_ui
flutter "${args[@]}"

version="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml | head -n 1)"
mkdir -p dist
built="ohos/entry/build/default/outputs/default/entry-default-unsigned.hap"
if [[ ! -f "$built" ]]; then
  echo "missing ${built}" >&2
  exit 1
fi
target="dist/FlClash-${version}-ohos-arm64.hap"
cp "$built" "$target"
python3 "$root/tool/ohos_tsnet.py" verify "$target"
python3 "$root/tool/check_ohos_resources.py" "$target"
echo "Built ${target}"
