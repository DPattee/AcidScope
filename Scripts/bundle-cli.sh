#!/usr/bin/env bash
set -euo pipefail

# Builds the acidscope CLI binary, embeds it into AcidScopeMac.app/Contents/MacOS/acidscope,
# signs it with Hardened Runtime when a signing identity is present, and generates
# zsh/bash/fish completion scripts in Contents/Resources/Completions/.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SRCROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
CLI_PACKAGE="${REPO_ROOT}/Apps/AcidScopeCLI"

if [[ -z "${TARGET_BUILD_DIR:-}" || -z "${EXECUTABLE_FOLDER_PATH:-}" || -z "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
  echo "error: TARGET_BUILD_DIR, EXECUTABLE_FOLDER_PATH, and UNLOCALIZED_RESOURCES_FOLDER_PATH must be set." >&2
  exit 1
fi

CONFIG_NAME="${CONFIGURATION:-Debug}"
if [[ "${CONFIG_NAME}" == "Release" ]]; then
  SWIFT_CONFIG="release"
else
  SWIFT_CONFIG="debug"
fi

SCRATCH_BASE="${OBJROOT:-${CLI_PACKAGE}/.build}/AcidScopeCLI-build"
mkdir -p "${SCRATCH_BASE}"

DEST_BIN_DIR="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}"
DEST_CLI="${DEST_BIN_DIR}/acidscope"
DEST_COMPLETIONS_DIR="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Completions"
mkdir -p "${DEST_BIN_DIR}" "${DEST_COMPLETIONS_DIR}"

HOST_ARCH="$(uname -m)"
REQUESTED_ARCHS="${ARCHS:-${HOST_ARCH}}"

build_cli_arch() {
  local arch="$1"
  local scratch_dir="${SCRATCH_BASE}/${arch}"
  mkdir -p "${scratch_dir}"

  # Sanitize Xcode build environment variables so SwiftPM uses the native macOS toolchain cleanly.
  env -u SDKROOT \
      -u PLATFORM_NAME \
      -u TOOLCHAINS \
      -u LIBRARY_SEARCH_PATHS \
      -u FRAMEWORK_SEARCH_PATHS \
      -u HEADER_SEARCH_PATHS \
      -u IPHONEOS_DEPLOYMENT_TARGET \
      -u MACOSX_DEPLOYMENT_TARGET \
      swift build \
      --package-path "${CLI_PACKAGE}" \
      --scratch-path "${scratch_dir}" \
      -c "${SWIFT_CONFIG}" \
      --arch "${arch}" \
      --product acidscope >&2

  echo "${scratch_dir}/${arch}-apple-macosx/${SWIFT_CONFIG}/acidscope"
}

resolve_cli_arch() {
  local arch="$1"
  local bin_path
  bin_path="$(build_cli_arch "${arch}")"
  if [[ ! -x "${bin_path}" ]]; then
    # Fallback to SwiftPM default product path layout if triple path differs.
    local alt_path="${SCRATCH_BASE}/${arch}/${SWIFT_CONFIG}/acidscope"
    if [[ -x "${alt_path}" ]]; then
      bin_path="${alt_path}"
    else
      echo "error: Expected built CLI binary not found for arch ${arch}: ${bin_path}" >&2
      exit 1
    fi
  fi
  echo "${bin_path}"
}

BUILT_BINARIES=()
COMPLETION_RUNNER=""
for arch in ${REQUESTED_ARCHS}; do
  bin_path="$(resolve_cli_arch "${arch}")"
  BUILT_BINARIES+=("${bin_path}")
  if [[ "${arch}" == "${HOST_ARCH}" ]]; then
    COMPLETION_RUNNER="${bin_path}"
  fi
done

if [[ "${#BUILT_BINARIES[@]}" -eq 1 ]]; then
  cp -f "${BUILT_BINARIES[0]}" "${DEST_CLI}"
else
  /usr/bin/lipo -create "${BUILT_BINARIES[@]}" -output "${DEST_CLI}"
fi
chmod 0755 "${DEST_CLI}"

if [[ "${CODE_SIGNING_ALLOWED:-YES}" == "YES" && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" && "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]]; then
  TIMESTAMP_FLAG="--timestamp"
  if [[ "${ACIDSCOPE_CODESIGN_NO_TIMESTAMP:-0}" == "1" ]]; then
    TIMESTAMP_FLAG="--timestamp=none"
  fi
  /usr/bin/codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY}" "${TIMESTAMP_FLAG}" "${DEST_CLI}"
else
  /usr/bin/codesign --force --sign - "${DEST_CLI}"
fi

# Generate shell completions using a host-runnable binary.
if [[ -z "${COMPLETION_RUNNER}" ]]; then
  COMPLETION_RUNNER="$(resolve_cli_arch "${HOST_ARCH}")"
fi

"${COMPLETION_RUNNER}" completions zsh > "${DEST_COMPLETIONS_DIR}/_acidscope"
"${COMPLETION_RUNNER}" completions bash > "${DEST_COMPLETIONS_DIR}/acidscope.bash"
"${COMPLETION_RUNNER}" completions fish > "${DEST_COMPLETIONS_DIR}/acidscope.fish"

echo "Bundled acidscope CLI (${SWIFT_CONFIG}, archs: ${REQUESTED_ARCHS}) and shell completions into ${DEST_BIN_DIR}"
