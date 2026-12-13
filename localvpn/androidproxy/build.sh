#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
command -v go >/dev/null 2>&1 || { echo "需要 Go 1.26+" >&2; exit 1; }
if ! command -v gomobile >/dev/null 2>&1; then
  echo "先安装 gomobile/gobind 与 Android NDK，再运行本脚本" >&2
  exit 1
fi
if [ -z "${ANDROID_NDK_HOME:-}" ] && [ -z "${ANDROID_NDK_ROOT:-}" ]; then
  echo "请设置 ANDROID_NDK_HOME" >&2
  exit 1
fi
go mod tidy
mkdir -p ../../android/app/libs
gomobile bind -v -target=android/arm64 -androidapi=26 \
  -o ../../android/app/libs/zju-connect.aar .
