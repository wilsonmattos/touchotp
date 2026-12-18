#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
d="${1:?Specify a scratch directory with swift-crypto 3.6.1 unpacked as swift-crypto/}"
mkdir -p "$d/Sources/CSupport" "$d/Sources/Check"
cp Tests/Package.swift "$d/"
cp Sources/{Model,Cipher,Picker,QRCodec,Suffixes,Sync}.swift Tests/main.swift "$d/Sources/Check/"
cp Sources/Terminal.{c,h} Tests/Linux.c "$d/Sources/CSupport/"
cd "$d"
swift build -j 6
.build/debug/Check
