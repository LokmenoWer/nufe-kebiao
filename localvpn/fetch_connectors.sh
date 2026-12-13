#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
CACHE=vendor/connector-cache
mkdir -p "$CACHE"
while read -r version platform expected binary; do
  [ -n "$version" ] || continue
  asset_platform=$platform
  [ "$platform" = android ] && asset_platform=android-aar
  [[ "$platform" == macos-* ]] && asset_platform="darwin-${platform#macos-}"
  asset="zju-connect-${asset_platform}.zip"
  archive="$CACHE/$asset"
  if [ ! -f "$archive" ]; then
    curl -fsSL --max-time 180 -o "$archive.tmp" \
      "https://github.com/Mythologyli/zju-connect/releases/download/$version/$asset"
    mv "$archive.tmp" "$archive"
  fi
  if command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 "$archive" | cut -d' ' -f1)
  else
    actual=$(sha256sum "$archive" | cut -d' ' -f1)
  fi
  [ "$actual" = "$expected" ] || { echo "$asset SHA-256 校验失败" >&2; exit 1; }
  destination="vendor/localvpn/$platform"
  mkdir -p "$destination"
  python3 - "$archive" "$binary" "$destination" <<'PY'
import pathlib, sys, zipfile
archive, binary, destination = sys.argv[1:]
with zipfile.ZipFile(archive) as z:
    z.extract(binary, destination)
PY
  chmod 755 "$destination/$binary" 2>/dev/null || true
  echo "$platform: $version verified"
done < localvpn/connectors.lock
