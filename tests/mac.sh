#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp tools/clash/openai.pac "$tmp/"
swiftc -swift-version 6 app/{Settings,Check,Voice}.swift tests/Mac.swift -o "$tmp/check"
"$tmp/check" "$@"
