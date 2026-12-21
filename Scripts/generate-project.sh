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

echo "==> Done! Generated $REPO_ROOT/AcidScope.xcodeproj"
