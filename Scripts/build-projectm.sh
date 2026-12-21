#!/usr/bin/env bash
set -euo pipefail

if ! xcode-select -p >/dev/null 2>&1 && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

PM_ROOT="$REPO_ROOT/ThirdParty/projectM"
SRC_DIR="$PM_ROOT/src"
BUILD_DIR="$PM_ROOT/build"
DIST_DIR="$PM_ROOT/dist"
LIB_DIR="$PM_ROOT/lib"
INC_DIR="$PM_ROOT/include"
XCFRAMEWORK_OUT="$PM_ROOT/libprojectM.xcframework"

PROJECTM_REPO="https://github.com/projectM-visualizer/projectm.git"
# Pinned master commit (4.2.0 dev) providing native projectm_opengl_render_frame_fbo().
PROJECTM_REF="${PROJECTM_REF:-569b46e305eeb7c4c23ba09cd24a471c1e940d90}"
PROJECTM_ARCHS="${PROJECTM_ARCHS:-arm64}"
PROJECTM_SKIP_FETCH="${PROJECTM_SKIP_FETCH:-0}"
PROJECTM_FETCH_ONLY="${PROJECTM_FETCH_ONLY:-0}"
DEPLOYMENT_TARGET="15.0"

echo "==> AcidScope: building libprojectM v4 (requested ref: $PROJECTM_REF, archs: $PROJECTM_ARCHS)"

if [ ! -d "$SRC_DIR/.git" ]; then
  if [ "$PROJECTM_SKIP_FETCH" = "1" ]; then
    echo "ERROR: $SRC_DIR does not exist and PROJECTM_SKIP_FETCH=1" >&2
    exit 1
  fi
  mkdir -p "$PM_ROOT"
  echo "==> Cloning $PROJECTM_REPO at ref $PROJECTM_REF..."
  if [[ "$PROJECTM_REF" =~ ^[0-9a-fA-F]{7,40}$ ]]; then
    git init "$SRC_DIR"
    git -C "$SRC_DIR" remote add origin "$PROJECTM_REPO"
    git -C "$SRC_DIR" fetch --depth 1 origin "$PROJECTM_REF"
    git -C "$SRC_DIR" checkout --force FETCH_HEAD
    git -C "$SRC_DIR" submodule update --init --recursive --depth 1
  else
    git clone --depth 1 --branch "$PROJECTM_REF" --recurse-submodules --shallow-submodules "$PROJECTM_REPO" "$SRC_DIR"
  fi
fi

if [ "$PROJECTM_FETCH_ONLY" = "1" ]; then
  echo "==> Fetch complete at $SRC_DIR"
  exit 0
fi

# Verify submodules (e.g., projectm-eval) are populated
if [ -d "$SRC_DIR/.git" ]; then
  echo "==> Ensuring source tree submodules exist..."
  if [ -z "$(ls -A "$SRC_DIR/vendor/projectm-eval" 2>/dev/null || true)" ] && [ -d "$SRC_DIR/vendor/projectm-eval" ]; then
    git -C "$SRC_DIR" submodule update --init --recursive --depth 1
  fi
fi

mkdir -p "$BUILD_DIR" "$DIST_DIR" "$LIB_DIR" "$INC_DIR"

# Derive clean short version string (prefer CMakeLists/version.h, fallback to 4.2.0)
SHORT_VER=""
if [ -f "$SRC_DIR/CMakeLists.txt" ]; then
  SHORT_VER="$(sed -nE 's/.*PROJECTM_VERSION[[:space:]]+"?([0-9]+\.[0-9]+\.[0-9]+)"?.*/\1/p' "$SRC_DIR/CMakeLists.txt" | head -n 1 || true)"
fi
if [ -z "$SHORT_VER" ]; then
  RAW_TAG="$(git -C "$SRC_DIR" describe --tags --abbrev=0 2>/dev/null || echo "")"
  SHORT_VER="${RAW_TAG#v}"
fi
case "$SHORT_VER" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) SHORT_VER="4.2.0" ;;
esac

echo "==> Configuring CMake (Ninja) for macOS $DEPLOYMENT_TARGET ($PROJECTM_ARCHS)..."
cmake -S "$SRC_DIR" -B "$BUILD_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=ON \
  -DENABLE_GLES=OFF \
  -DBUILD_TESTING=OFF \
  -DENABLE_PLAYLIST=OFF \
  -DENABLE_SDL_UI=OFF \
  -DENABLE_CXX_INTERFACE=OFF \
  -DCMAKE_OSX_ARCHITECTURES="$PROJECTM_ARCHS" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DCMAKE_INSTALL_PREFIX="$DIST_DIR" \
  -DCMAKE_INSTALL_NAME_DIR="@rpath"

echo "==> Building libprojectM..."
cmake --build "$BUILD_DIR" --parallel

echo "==> Installing to $DIST_DIR..."
cmake --install "$BUILD_DIR"

# Locate the built dynamic library (resolving symlinks)
CANDIDATE_DYLIB=""
for pattern in \
  "$DIST_DIR/lib/libprojectM-4.dylib" \
  "$DIST_DIR/lib/libprojectM-4."*.dylib \
  "$DIST_DIR/lib/libprojectM.dylib" \
  "$DIST_DIR/lib/libprojectM."*.dylib; do
  if [ -e "$pattern" ]; then
    CANDIDATE_DYLIB="$pattern"
    break
  fi
done

if [ -z "$CANDIDATE_DYLIB" ]; then
  echo "ERROR: Could not locate built libprojectM dylib in $DIST_DIR/lib" >&2
  ls -la "$DIST_DIR/lib" >&2
  exit 1
fi

# Resolve symlink using python3 (portable on macOS)
REAL_DYLIB="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$CANDIDATE_DYLIB")"
echo "==> Real dylib: $REAL_DYLIB"

# Check installed headers
if [ ! -d "$DIST_DIR/include/projectM-4" ]; then
  echo "ERROR: Missing headers at $DIST_DIR/include/projectM-4" >&2
  ls -la "$DIST_DIR/include" >&2
  exit 1
fi

echo "==> Staging direct dylib + headers..."
rm -f "$LIB_DIR/libprojectM.dylib"
cp "$REAL_DYLIB" "$LIB_DIR/libprojectM.dylib"
chmod u+w "$LIB_DIR/libprojectM.dylib"
install_name_tool -id "@rpath/libprojectM.dylib" "$LIB_DIR/libprojectM.dylib"
codesign --force --sign - "$LIB_DIR/libprojectM.dylib"

rm -rf "$INC_DIR/projectM-4"
mkdir -p "$INC_DIR"
cp -R "$DIST_DIR/include/projectM-4" "$INC_DIR/projectM-4"

# Copy license notice for LGPL-2.1 compliance
for lic in LICENSE.txt LICENSE COPYING COPYING.LESSER; do
  if [ -f "$SRC_DIR/$lic" ]; then
    cp "$SRC_DIR/$lic" "$PM_ROOT/LICENSE.txt"
    break
  fi
done

echo "==> Installed headers:"
ls -1 "$INC_DIR/projectM-4"

# Build versioned macOS dynamic framework
FW_ROOT="$BUILD_DIR/fw/libprojectM.framework"
VER_DIR="$FW_ROOT/Versions/A"
rm -rf "$FW_ROOT"
mkdir -p "$VER_DIR/Headers" "$VER_DIR/Modules" "$VER_DIR/Resources"

cp "$REAL_DYLIB" "$VER_DIR/libprojectM"
chmod u+w "$VER_DIR/libprojectM"
install_name_tool -id "@rpath/libprojectM.framework/Versions/A/libprojectM" "$VER_DIR/libprojectM"
cp -R "$DIST_DIR/include/projectM-4/"* "$VER_DIR/Headers/"
# Rewrite internal #include "projectM-4/foo.h" -> "foo.h" so Clang framework module
# resolution works in SwiftPM and Xcode explicit modules without extra search paths.
for hdr in "$VER_DIR/Headers/"*.h; do
  sed -i '' 's|#include "projectM-4/|#include "|g' "$hdr"
done

cat > "$VER_DIR/Modules/module.modulemap" <<'MOD'
framework module libprojectM {
    umbrella header "projectM.h"
    export *
    module * { export * }
}
MOD

cat > "$VER_DIR/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>libprojectM</string>
    <key>CFBundleIdentifier</key>
    <string>com.acidscope.libprojectM</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>libprojectM</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>${SHORT_VER}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>${DEPLOYMENT_TARGET}</string>
</dict>
</plist>
PLIST

ln -s A "$FW_ROOT/Versions/Current"
ln -s Versions/Current/libprojectM "$FW_ROOT/libprojectM"
ln -s Versions/Current/Headers "$FW_ROOT/Headers"
ln -s Versions/Current/Modules "$FW_ROOT/Modules"
ln -s Versions/Current/Resources "$FW_ROOT/Resources"

codesign --force --sign - "$FW_ROOT"

echo "==> Creating XCFramework at $XCFRAMEWORK_OUT..."
rm -rf "$XCFRAMEWORK_OUT"
xcodebuild -create-xcframework \
  -framework "$FW_ROOT" \
  -output "$XCFRAMEWORK_OUT"

echo "==> Verification:"
otool -L "$LIB_DIR/libprojectM.dylib"
lipo -info "$LIB_DIR/libprojectM.dylib"
echo "==> Done! Built libprojectM $SHORT_VER."
