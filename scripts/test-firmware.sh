#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT

python3 scripts/build-avatars.py --check

for source in firmware/test/*.cpp; do
  name=$(basename "$source" .cpp)
  printf 'Running %s\n' "$name"
  "${CXX:-clang++}" -std=c++11 -Wall -Wextra -Werror -Ifirmware/src \
    "$source" -o "$build_dir/$name"
  "$build_dir/$name"
done
