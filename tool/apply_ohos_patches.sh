#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

apply_patch() {
  local dir="$1"
  local patch="$2"
  local path="$root/$dir"
  if ! git -C "$path" rev-parse --git-dir >/dev/null 2>&1; then
    echo "$dir is not an initialized submodule; run: git submodule update --init --recursive" >&2
    exit 1
  fi
  local file="$root/$patch"
  if git -C "$path" apply --reverse --check "$file" >/dev/null 2>&1; then
    echo "$patch already applied to $dir"
    return
  fi
  if ! git -C "$path" apply --check "$file" >/dev/null 2>&1; then
    echo "unable to apply $patch to $dir; clean the submodule working tree and retry" >&2
    exit 1
  fi
  git -C "$path" apply "$file"
  echo "applied $patch to $dir"
}

if [[ $# -eq 0 ]]; then
  set -- concord plugins/prism_ui
fi

for target in "$@"; do
  case "$target" in
    concord)
      apply_patch concord patches/concord.patch
      ;;
    prism_ui|plugins/prism_ui)
      apply_patch plugins/prism_ui patches/prism_ui.patch
      ;;
    *)
      echo "unknown submodule: $target" >&2
      exit 2
      ;;
  esac
done
