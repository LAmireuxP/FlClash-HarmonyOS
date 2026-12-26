#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

env_name="stable"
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
    -v|--verbose)
      verbose=1
      shift
      ;;
    *)
      echo "usage: $0 [--env dev|pre|stable] [-v]" >&2
      exit 2
      ;;
  esac
done

bash tool/build_ohos_core.sh --arch arm64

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
