#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_VERSION_SCRIPT="$SCRIPT_DIR/build-version.sh"

if [[ "${1:-}" == "--prepare" ]]; then
  STAMP_FILE="${2:-}"
  if [[ -z "$STAMP_FILE" ]]; then
    echo "ERROR: --prepare requires a stamp file path" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$STAMP_FILE")"
  "$BUILD_VERSION_SCRIPT" > "$STAMP_FILE"
  exit 0
fi

if [[ -z "${TARGET_BUILD_DIR:-}" || -z "${INFOPLIST_PATH:-}" ]]; then
  echo "note: TARGET_BUILD_DIR or INFOPLIST_PATH unset; skipping Info.plist stamp"
  exit 0
fi

INFO_PLIST="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
if [[ ! -f "$INFO_PLIST" ]]; then
  echo "note: ${INFO_PLIST} not found; skipping Info.plist stamp"
  exit 0
fi

STAMP_FILE="${OBJROOT:-}/acidscope-build-version.txt"
TODAY_UTC="$(date -u '+%Y%m%d')"
EMBEDDED_WIDGET_PLIST="${TARGET_BUILD_DIR}/${PLUGINS_FOLDER_PATH:-PlugIns}/AcidScopeMacWidget.appex/Contents/Info.plist"

if [[ -n "${ACIDSCOPE_BUILD_VERSION:-}" ]]; then
  BUILD_VERSION="$ACIDSCOPE_BUILD_VERSION"
elif [[ -n "${CURRENT_PROJECT_VERSION:-}" && "${CURRENT_PROJECT_VERSION}" != "1" ]]; then
  BUILD_VERSION="$CURRENT_PROJECT_VERSION"
elif [[ -n "${OBJROOT:-}" && -s "$STAMP_FILE" ]]; then
  BUILD_VERSION="$(tr -d '[:space:]' < "$STAMP_FILE")"
elif [[ -f "$EMBEDDED_WIDGET_PLIST" ]]; then
  WIDGET_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$EMBEDDED_WIDGET_PLIST" 2>/dev/null || true)"
  if [[ "$WIDGET_VERSION" =~ ^${TODAY_UTC}\.[0-9]+$ ]]; then
    BUILD_VERSION="$WIDGET_VERSION"
  else
    BUILD_VERSION="$("$BUILD_VERSION_SCRIPT")"
  fi
else
  BUILD_VERSION="$("$BUILD_VERSION_SCRIPT")"
fi

GIT_SHA="$("$BUILD_VERSION_SCRIPT" --git-sha)"

if /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_VERSION}" "$INFO_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string ${BUILD_VERSION}" "$INFO_PLIST"
fi

if /usr/libexec/PlistBuddy -c "Print :GitCommitSHA" "$INFO_PLIST" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :GitCommitSHA ${GIT_SHA}" "$INFO_PLIST"
else
  /usr/libexec/PlistBuddy -c "Add :GitCommitSHA string ${GIT_SHA}" "$INFO_PLIST"
fi

echo "Stamped ${INFOPLIST_PATH}: CFBundleVersion=${BUILD_VERSION}, GitCommitSHA=${GIT_SHA}"
