#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ "${1:-}" == "--git-sha" ]]; then
  SHA="$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
  if [[ "$SHA" != "unknown" ]] && ! git -C "$REPO_ROOT" diff --quiet --ignore-submodules HEAD -- 2>/dev/null; then
    SHA="${SHA}-dirty"
  fi
  echo "$SHA"
  exit 0
fi

if [[ -n "${ACIDSCOPE_BUILD_VERSION:-}" ]]; then
  echo "$ACIDSCOPE_BUILD_VERSION"
  exit 0
fi

read -r YMD H M S <<< "$(date -u '+%Y%m%d %H %M %S')"
SECS=$(( 10#$H * 3600 + 10#$M * 60 + 10#$S ))
echo "${YMD}.${SECS}"
