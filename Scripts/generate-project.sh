#!/usr/bin/env bash
set -euo pipefail

if ! xcode-select -p >/dev/null 2>&1 && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "ERROR: xcodegen not found. Install via: brew install xcodegen" >&2
  exit 1
fi

echo "==> Generating AcidScope.xcodeproj from project.yml..."
xcodegen generate --spec "$REPO_ROOT/project.yml" --project "$REPO_ROOT"

echo "==> Verifying SwiftPM package resolution..."
SWIFT_CACHE_ARGS=()
if [ -n "${SWIFTPM_CACHE_PATH:-}" ]; then
  SWIFT_CACHE_ARGS=(--cache-path "$SWIFTPM_CACHE_PATH")
fi
swift package --package-path "$REPO_ROOT/Packages/AcidScopeProtocol" ${SWIFT_CACHE_ARGS[@]+"${SWIFT_CACHE_ARGS[@]}"} resolve
swift package --package-path "$REPO_ROOT/Packages/AcidScopeCore" ${SWIFT_CACHE_ARGS[@]+"${SWIFT_CACHE_ARGS[@]}"} resolve
swift package --package-path "$REPO_ROOT/Apps/AcidScopeCLI" ${SWIFT_CACHE_ARGS[@]+"${SWIFT_CACHE_ARGS[@]}"} resolve

echo "==> Done! Generated $REPO_ROOT/AcidScope.xcodeproj"
