#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
command -v go >/dev/null 2>&1 || { echo "构建助手需要 Go 1.22+；最终用户运行助手不需要 Go。" >&2; exit 1; }
mkdir -p dist
export CGO_ENABLED=0
for target in windows-amd64 macos-arm64 macos-amd64 linux-amd64 linux-arm64; do
  os=${target%-*}
  arch=${target##*-}
  goos=$os
  [ "$os" = macos ] && goos=darwin
  output="dist/selection-helper-$target"
  [ "$os" = windows ] && output="$output.exe"
  echo "building $target"
  GOOS=$goos GOARCH=$arch go build -trimpath -ldflags='-s -w' -o "$output" .
done
if command -v shasum >/dev/null 2>&1; then
  (cd dist && shasum -a 256 selection-helper-* > SHA256SUMS)
else
  (cd dist && sha256sum selection-helper-* > SHA256SUMS)
fi
