#!/usr/bin/env bash
set -euo pipefail

if ! xcode-select -p >/dev/null 2>&1 && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
NDI_OUT_DIR="$REPO_ROOT/ThirdParty/NDI"
NDI_INCLUDE_OUT="$NDI_OUT_DIR/include"
NDI_DYLIB_OUT="$NDI_OUT_DIR/libndi.dylib"

mkdir -p "$NDI_OUT_DIR" "$NDI_INCLUDE_OUT"

CANDIDATES=()
if [ -n "${NDI_SDK_DIR:-}" ]; then
  CANDIDATES+=("${NDI_SDK_DIR}/lib/macOS/libndi.dylib")
fi
CANDIDATES+=(
  "/Library/NDI SDK for Apple/lib/macOS/libndi.dylib"
  "/Applications/NDI Scan Converter.app/Contents/Frameworks/libndi.dylib"
  "/Applications/NDI Virtual Input.app/Contents/Frameworks/libndi.dylib"
)

SRC_DYLIB=""
for path in "${CANDIDATES[@]}"; do
  if [ -f "$path" ]; then
    SRC_DYLIB="$path"
    break
  fi
done

if [ -z "$SRC_DYLIB" ]; then
  echo "ERROR: Could not locate libndi.dylib. Checked:" >&2
  for path in "${CANDIDATES[@]}"; do
    echo "  - $path" >&2
  done
  echo "Install NDI SDK for Apple (or NDI Tools) or set NDI_SDK_DIR." >&2
  exit 1
fi

echo "==> Staging libndi.dylib from: $SRC_DYLIB"
rm -f "$NDI_DYLIB_OUT"
cp "$SRC_DYLIB" "$NDI_DYLIB_OUT"
chmod u+w "$NDI_DYLIB_OUT"
install_name_tool -id "@rpath/libndi.dylib" "$NDI_DYLIB_OUT"
codesign --force --sign - "$NDI_DYLIB_OUT"

# Copy official SDK headers if present
HEADER_SRC=""
if [ -n "${NDI_SDK_DIR:-}" ] && [ -d "${NDI_SDK_DIR}/include" ]; then
  HEADER_SRC="${NDI_SDK_DIR}/include"
elif [ -d "/Library/NDI SDK for Apple/include" ]; then
  HEADER_SRC="/Library/NDI SDK for Apple/include"
fi

if [ -n "$HEADER_SRC" ]; then
  echo "==> Staging NDI SDK headers from: $HEADER_SRC"
  cp "$HEADER_SRC"/Processing.NDI.*.h "$NDI_INCLUDE_OUT/"
else
  echo "INFO: Official NDI SDK headers not found (NDI Tools runtime dylib staged)."
  echo "      CNDIBridge will use its built-in NDI v6 dynamic-load ABI shim."
fi

echo "==> Verifying staged libndi.dylib..."
lipo -info "$NDI_DYLIB_OUT" | grep -q "arm64" || { echo "ERROR: staged libndi.dylib missing arm64 slice" >&2; exit 1; }
lipo -info "$NDI_DYLIB_OUT"
otool -D "$NDI_DYLIB_OUT"
if ! nm -gU "$NDI_DYLIB_OUT" | grep -q "_NDIlib_initialize"; then
  echo "ERROR: _NDIlib_initialize symbol not found in $NDI_DYLIB_OUT" >&2
  exit 1
fi
echo "==> Done! Verified arm64, @rpath/libndi.dylib, and _NDIlib_initialize."
