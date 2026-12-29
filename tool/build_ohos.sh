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

if [[ "$skip_core" == 1 ]]; then
  for lib in "ohos/core/libs/arm64-v8a/libconcord.so" "ohos/entry/libs/arm64-v8a/libconcord.so"; do
    if [[ ! -s "$lib" ]]; then
      echo "missing ${lib}; build libconcord.so first or drop --skip-core" >&2
      exit 1
    fi
  done
else
  bash tool/build_ohos_core.sh --arch arm64
fi

printf '{"APP_ENV":"%s"}\n' "$env_name" > env.json

args=(build hap --no-codesign --dart-define-from-file=env.json)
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
python3 "$root/tool/check_ohos_resources.py" "$target"
echo "Built ${target}"
