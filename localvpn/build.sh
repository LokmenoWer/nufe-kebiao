#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
command -v go >/dev/null 2>&1 || { echo "构建本机连接器需要 Go 1.22+" >&2; exit 1; }
./fetch_connectors.sh
for target in windows-amd64 macos-arm64 macos-amd64 linux-amd64 linux-arm64; do
  os=${target%-*}
  arch=${target##*-}
  goos=$os
  [ "$os" = macos ] && goos=darwin
  output="../vendor/localvpn/$target/localvpn"
  [ "$os" = windows ] && output="$output.exe"
  echo "building $target"
  CGO_ENABLED=0 GOOS=$goos GOARCH=$arch go build -trimpath -ldflags='-s -w' -o "$output" .
done
