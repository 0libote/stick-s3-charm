#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT

swiftc ios/CharmLink/StickSettings.swift ios/CharmLink/CharmAvatar.swift \
  ios/CharmLink/CharmHistory.swift ios/CharmLink/StickAudio.swift ios/test/main.swift -o "$build_dir/charm-ios-test"
"$build_dir/charm-ios-test"
