#!/usr/bin/env bash
set -euo pipefail

# Local curl test harness for the AcidScope Control REST API (/api/v1/*).
# Compatible with macOS /bin/bash 3.2.

DEFAULT_BASE_URL="http://127.0.0.1:8765"
DEFAULT_TOKEN_FILE="${HOME}/.config/acidscope/local.token"
DEFAULT_SNAPSHOT_OUT="/tmp/acidscope-snapshot.jpg"

BASE_URL="${ACIDSCOPE_URL:-$DEFAULT_BASE_URL}"
HOST_OVERRIDE=""
PORT_OVERRIDE=""
TOKEN="${ACIDSCOPE_TOKEN:-}"
TOKEN_EXPLICIT=0
VERBOSE=0

# Track temp directory and E2E restore state for EXIT trap.
WORK_DIR=""
E2E_NEED_RESTORE=0
E2E_ORIG_CURRENT_PRESET_ID=""
E2E_ORIG_ACTIVE_PLAYLIST_ID=""
E2E_ORIG_PLAYBACK_JSON=""
E2E_ORIG_AUDIO_MUTED=""
E2E_ORIG_LOCAL_ENABLED=""
E2E_ORIG_NDI_ENABLED=""

# Counters for smoke / e2e runs.
PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0

# Last request results.
LAST_STATUS=""
LAST_BODY_FILE=""

HAS_JQ=0
if command -v jq >/dev/null 2>&1; then
  HAS_JQ=1
fi

HAS_PYTHON3=0
if command -v python3 >/dev/null 2>&1; then
  HAS_PYTHON3=1
fi

init_workdir() {
  if [ -z "$WORK_DIR" ]; then
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/acidscope-api-test.XXXXXX")"
  fi
}

cleanup() {
  local exit_code=$?
  if [ "$E2E_NEED_RESTORE" -eq 1 ]; then
    restore_e2e_state || true
  fi
  if [ -n "$WORK_DIR" ] && [ -d "$WORK_DIR" ]; then
    rm -rf "$WORK_DIR"
  fi
  exit "$exit_code"
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: Scripts/test-local-api.sh [options] [command [args...]]

Test the AcidScope local Control REST API (/api/v1/*) with curl.

Options:
  --url <url>          Base URL (default: $ACIDSCOPE_URL or http://127.0.0.1:8765)
  --host <host>        Host override (builds http://<host>:<port>)
  --port <port>        Port override (default: 8765 when combined with --host)
  --token <token>      Bearer token (default: $ACIDSCOPE_TOKEN or ~/.config/acidscope/local.token)
  -v, --verbose        Print the copy-pasteable curl command before each request
  -h, --help           Show this help message

Automated Test Modes:
  smoke                (default) Read-only checks across GET endpoints, snapshot, and /ws probe
  e2e                  Full read+write tests; captures and restores initial app state on exit

Interactive Subcommands (all 16 REST routes):
  health                                   GET    /api/v1/health
  pair <pin> [clientName] [clientType]     POST   /api/v1/auth/pair
  state                                    GET    /api/v1/state
  start [local|ndi|all|<json>]             POST   /api/v1/visualizer/start
  stop [local|ndi|all|<json>]              POST   /api/v1/visualizer/stop
  presets [query] [limit]                  GET    /api/v1/presets
  select <id-or-slug> [soft|hard]          POST   /api/v1/presets/select
  next [soft|hard]                         POST   /api/v1/presets/next
  prev [soft|hard]                         POST   /api/v1/presets/previous
  random [soft|hard]                       POST   /api/v1/presets/random
  playlists                                GET    /api/v1/playlists
  active-playlist <id-or-slug|null>        PUT    /api/v1/playlists/active
  tags                                     GET    /api/v1/tags
  playback <json>                          PATCH  /api/v1/playback
  mute [true|false|on|off]                 PUT    /api/v1/audio/mute
  unmute                                   PUT    /api/v1/audio/mute (isMuted=false)
  snapshot [out.jpg] [width]               GET    /api/v1/snapshot.jpg
  cheatsheet                               Print raw curl one-liners for every endpoint

Environment Variables:
  ACIDSCOPE_URL        Default base URL (http://127.0.0.1:8765)
  ACIDSCOPE_TOKEN      Optional Bearer token

Examples:
  ./Scripts/test-local-api.sh
  ./Scripts/test-local-api.sh -v e2e
  ./Scripts/test-local-api.sh start local
  ./Scripts/test-local-api.sh stop all
  ./Scripts/test-local-api.sh mute on
  ./Scripts/test-local-api.sh --port 9000 presets "neon" 10
  ./Scripts/test-local-api.sh playback '{"isPresetLocked":true,"presetDurationSec":45}'
  ./Scripts/test-local-api.sh snapshot ./preview.jpg 640
  ./Scripts/test-local-api.sh cheatsheet
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

trim_whitespace() {
  local s="$1"
  s="$(printf '%s' "$s" | tr -d '\r\n')"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

strip_trailing_slash() {
  local u="$1"
  while [ "${u%/}" != "$u" ]; do
    u="${u%/}"
  done
  printf '%s' "$u"
}

shell_quote() {
  local s="$1"
  printf "'%s'" "$(printf '%s' "$s" | sed "s/'/'\\\\''/g")"
}

urlencode() {
  local raw="$1"
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$raw"
  else
    # Fallback pure-ASCII encoding for common reserved chars when python3 is absent.
    local i=0 len=${#raw} ch out=""
    while [ "$i" -lt "$len" ]; do
      ch="${raw:$i:1}"
      case "$ch" in
        [a-zA-Z0-9.~_-]) out="${out}${ch}" ;;
        *) out="${out}$(printf '%%%02X' "'$ch")" ;;
      esac
      i=$((i + 1))
    done
    printf '%s' "$out"
  fi
}

pretty_print_json_file() {
  local file="$1"
  if [ ! -s "$file" ]; then
    return 0
  fi
  if [ "$HAS_JQ" -eq 1 ]; then
    jq . "$file" 2>/dev/null || cat "$file"
  elif [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -m json.tool "$file" 2>/dev/null || cat "$file"
  else
    cat "$file"
  fi
}

# Extracts a scalar value from a JSON file using a dot-path expression (supports numeric indices like items.0.id).
# Outputs "__NULL__" for missing/null values.
json_get() {
  local file="$1"
  local path="$2"
  if [ ! -s "$file" ]; then
    printf '__NULL__'
    return 0
  fi
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)
cur = data
for part in sys.argv[2].split("."):
    if cur is None:
        break
    if isinstance(cur, list):
        try:
            cur = cur[int(part)]
        except (ValueError, IndexError):
            cur = None
    elif isinstance(cur, dict):
        cur = cur.get(part)
    else:
        cur = None
if cur is None:
    print("__NULL__", end="")
elif isinstance(cur, bool):
    print("true" if cur else "false", end="")
elif isinstance(cur, (dict, list)):
    print(json.dumps(cur), end="")
else:
    print(str(cur), end="")
' "$file" "$path"
  elif [ "$HAS_JQ" -eq 1 ]; then
    local jq_expr=""
    local old_ifs="$IFS"
    local part
    IFS='.'
    for part in $path; do
      case "$part" in
        ''|*[!0-9]*) jq_expr="${jq_expr}.${part}" ;;
        *) jq_expr="${jq_expr}[${part}]" ;;
      esac
    done
    IFS="$old_ifs"
    jq -r "${jq_expr} // \"__NULL__\"" "$file" | tr -d '\n'
  else
    printf '__NULL__'
  fi
}

# Returns compact JSON for an object subset from a JSON file.
json_pick_object() {
  local file="$1"
  shift
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    data = json.load(f)
cur = data
for part in sys.argv[2].split("."):
    cur = cur.get(part) if isinstance(cur, dict) else None
    if cur is None:
        print("{}")
        sys.exit(0)
allowed = set(sys.argv[3:])
out = {k: v for k, v in cur.items() if k in allowed and v is not None}
print(json.dumps(out))
' "$file" "$@"
  elif [ "$HAS_JQ" -eq 1 ]; then
    local target="$1"
    shift
    local keys_json="["
    local first=1
    local k
    for k in "$@"; do
      if [ "$first" -eq 1 ]; then
        keys_json="${keys_json}\"${k}\""
        first=0
      else
        keys_json="${keys_json},\"${k}\""
      fi
    done
    keys_json="${keys_json}]"
    jq -c --argjson keys "$keys_json" ".${target} | with_entries(select((.key as \$k | \$keys | index(\$k)) != null and .value != null))" "$file"
  else
    printf '{}'
  fi
}

json_build_select() {
  local preset_id="$1"
  local transition="$2"
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c 'import json, sys; print(json.dumps({"presetId": sys.argv[1], "transition": sys.argv[2]}))' "$preset_id" "$transition"
  elif [ "$HAS_JQ" -eq 1 ]; then
    jq -nc --arg id "$preset_id" --arg tr "$transition" '{presetId: $id, transition: $tr}'
  else
    printf '{"presetId":"%s","transition":"%s"}' "$preset_id" "$transition"
  fi
}

json_build_step() {
  local transition="$1"
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c 'import json, sys; print(json.dumps({"transition": sys.argv[1]}))' "$transition"
  elif [ "$HAS_JQ" -eq 1 ]; then
    jq -nc --arg tr "$transition" '{transition: $tr}'
  else
    printf '{"transition":"%s"}' "$transition"
  fi
}

json_build_active_playlist() {
  local playlist_id="$1"
  if [ "$playlist_id" = "null" ] || [ -z "$playlist_id" ]; then
    printf '{"playlistId":null}'
    return 0
  fi
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c 'import json, sys; print(json.dumps({"playlistId": sys.argv[1]}))' "$playlist_id"
  elif [ "$HAS_JQ" -eq 1 ]; then
    jq -nc --arg id "$playlist_id" '{playlistId: $id}'
  else
    printf '{"playlistId":"%s"}' "$playlist_id"
  fi
}

json_build_pair() {
  local pin="$1"
  local client_name="$2"
  local client_type="$3"
  if [ "$HAS_PYTHON3" -eq 1 ]; then
    python3 -c 'import json, sys; print(json.dumps({"pin": sys.argv[1], "clientName": sys.argv[2], "clientType": sys.argv[3]}))' "$pin" "$client_name" "$client_type"
  elif [ "$HAS_JQ" -eq 1 ]; then
    jq -nc --arg pin "$pin" --arg name "$client_name" --arg typ "$client_type" '{pin: $pin, clientName: $name, clientType: $typ}'
  else
    printf '{"pin":"%s","clientName":"%s","clientType":"%s"}' "$pin" "$client_name" "$client_type"
  fi
}

json_build_audio_mute() {
  local raw="$1"
  case "$raw" in
    true|TRUE|on|ON|1) printf '{"isMuted":true}' ;;
    false|FALSE|off|OFF|0) printf '{"isMuted":false}' ;;
    *) die "Invalid mute value '${raw}' (expected true|false|on|off)" ;;
  esac
}

json_build_visualizer_lifecycle() {
  local target="${1:-}"
  case "$target" in
    "") printf '' ;;
    local) printf '{"local":true}' ;;
    ndi) printf '{"ndi":true}' ;;
    all|both) printf '{"local":true,"ndi":true}' ;;
    \{*) printf '%s' "$target" ;;
    *) die "Invalid visualizer target '${target}' (expected local|ndi|all|<json>)" ;;
  esac
}

# Core curl wrapper.
# Usage: api_request <METHOD> <PATH_OR_QUERY> [JSON_BODY] [OUTPUT_FILE]
api_request() {
  local method="$1"
  local path="$2"
  local body="${3:-}"
  local out_file="${4:-}"

  init_workdir
  if [ -z "$out_file" ]; then
    out_file="$(mktemp "${WORK_DIR}/resp.XXXXXX")"
  fi
  LAST_BODY_FILE="$out_file"

  local url="${BASE_URL}${path}"
  local curl_args=(-sS -X "$method" -o "$out_file" -w "%{http_code}")

  if [ -n "$TOKEN" ]; then
    curl_args+=(-H "Authorization: Bearer ${TOKEN}")
  fi

  if [ -n "$body" ]; then
    curl_args+=(-H "Content-Type: application/json" -d "$body")
  fi

  curl_args+=("$url")

  if [ "$VERBOSE" -eq 1 ]; then
    local cmd_str="curl -sS -X $(shell_quote "$method")"
    if [ -n "$TOKEN" ]; then
      cmd_str="${cmd_str} -H $(shell_quote "Authorization: Bearer ${TOKEN}")"
    fi
    if [ -n "$body" ]; then
      cmd_str="${cmd_str} -H 'Content-Type: application/json' -d $(shell_quote "$body")"
    fi
    cmd_str="${cmd_str} $(shell_quote "$url")"
    echo ">>> ${cmd_str}" >&2
  fi

  local curl_rc=0
  LAST_STATUS="$(curl "${curl_args[@]}")" || curl_rc=$?
  if [ "$curl_rc" -ne 0 ]; then
    LAST_STATUS="000"
    return "$curl_rc"
  fi
  return 0
}

# Interactive helper that prints status and formatted response body.
run_interactive() {
  local method="$1"
  local path="$2"
  local body="${3:-}"

  if ! api_request "$method" "$path" "$body"; then
    die "curl failed connecting to ${BASE_URL}${path}"
  fi

  echo "HTTP ${LAST_STATUS}" >&2
  if [ -s "$LAST_BODY_FILE" ]; then
    pretty_print_json_file "$LAST_BODY_FILE"
    echo ""
  fi

  case "$LAST_STATUS" in
    2*) return 0 ;;
    *) return 1 ;;
  esac
}

record_pass() {
  local label="$1"
  local detail="${2:-}"
  PASS_COUNT=$((PASS_COUNT + 1))
  if [ -n "$detail" ]; then
    printf '[PASS] %s (%s)\n' "$label" "$detail"
  else
    printf '[PASS] %s\n' "$label"
  fi
}

record_fail() {
  local label="$1"
  local detail="${2:-}"
  FAIL_COUNT=$((FAIL_COUNT + 1))
  if [ -n "$detail" ]; then
    printf '[FAIL] %s (%s)\n' "$label" "$detail" >&2
  else
    printf '[FAIL] %s\n' "$label" >&2
  fi
  if [ -n "$LAST_BODY_FILE" ] && [ -s "$LAST_BODY_FILE" ]; then
    printf '       Body: %s\n' "$(tr '\n' ' ' < "$LAST_BODY_FILE" | cut -c1-240)" >&2
  fi
}

record_skip() {
  local label="$1"
  local detail="${2:-}"
  SKIP_COUNT=$((SKIP_COUNT + 1))
  if [ -n "$detail" ]; then
    printf '[SKIP] %s (%s)\n' "$label" "$detail"
  else
    printf '[SKIP] %s\n' "$label"
  fi
}

expect_status() {
  local label="$1"
  local expected="$2"
  local method="$3"
  local path="$4"
  local body="${5:-}"

  if ! api_request "$method" "$path" "$body"; then
    record_fail "$label" "curl error connecting to ${BASE_URL}${path}"
    return 1
  fi

  if [ "$LAST_STATUS" = "$expected" ]; then
    record_pass "$label" "HTTP ${LAST_STATUS}"
    return 0
  else
    record_fail "$label" "expected HTTP ${expected}, got HTTP ${LAST_STATUS}"
    return 1
  fi
}

check_snapshot_endpoint() {
  local label="GET /api/v1/snapshot.jpg?width=240"
  local snap_file
  init_workdir
  snap_file="${WORK_DIR}/smoke-snapshot.jpg"

  if ! api_request "GET" "/api/v1/snapshot.jpg?width=240" "" "$snap_file"; then
    record_fail "$label" "curl error"
    return 1
  fi

  if [ "$LAST_STATUS" = "200" ]; then
    local magic=""
    if command -v od >/dev/null 2>&1; then
      magic="$(od -An -tx1 -N3 "$snap_file" | tr -d ' \n')"
    fi
    local size
    size="$(wc -c < "$snap_file" | tr -d '[:space:]')"
    if [ "$magic" = "ffd8ff" ]; then
      record_pass "$label" "HTTP 200, valid JPEG, ${size} bytes"
      return 0
    else
      record_fail "$label" "HTTP 200 but invalid JPEG header '${magic}' (${size} bytes)"
      return 1
    fi
  elif [ "$LAST_STATUS" = "503" ]; then
    local code
    code="$(json_get "$snap_file" "code")"
    if [ "$code" = "no_frame" ]; then
      record_pass "$label" "HTTP 503 no_frame (expected before first rendered frame)"
      return 0
    fi
    record_pass "$label" "HTTP 503 (no frame available yet)"
    return 0
  else
    record_fail "$label" "expected HTTP 200 or 503, got HTTP ${LAST_STATUS}"
    return 1
  fi
}

print_summary() {
  echo ""
  echo "Summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed, ${SKIP_COUNT} skipped"
  if [ "$FAIL_COUNT" -gt 0 ]; then
    return 1
  fi
  return 0
}

run_smoke() {
  echo "Running read-only smoke tests against ${BASE_URL}..."
  if [ -n "$TOKEN" ]; then
    echo "Auth: Bearer token configured"
  else
    echo "Auth: No token (unauthenticated / localhost dev mode)"
  fi
  echo ""

  local health_file=""
  if expect_status "GET /api/v1/health" "200" "GET" "/api/v1/health"; then
    health_file="$LAST_BODY_FILE"
    local srv_name srv_ver api_ver auth_req
    srv_name="$(json_get "$health_file" "serverName")"
    srv_ver="$(json_get "$health_file" "version")"
    api_ver="$(json_get "$health_file" "apiVersion")"
    auth_req="$(json_get "$health_file" "authRequired")"
    echo "       serverName=${srv_name} version=${srv_ver} apiVersion=${api_ver} authRequired=${auth_req}"
  fi

  expect_status "GET /api/v1/state" "200" "GET" "/api/v1/state" || true
  expect_status "GET /api/v1/presets?limit=5&offset=0" "200" "GET" "/api/v1/presets?limit=5&offset=0" || true
  expect_status "GET /api/v1/playlists" "200" "GET" "/api/v1/playlists" || true
  expect_status "GET /api/v1/tags" "200" "GET" "/api/v1/tags" || true
  check_snapshot_endpoint || true
  expect_status "GET /api/v1/ws (HTTP probe)" "426" "GET" "/api/v1/ws" || true
}

restore_e2e_state() {
  echo ""
  echo "Restoring initial state..."

  if [ -n "$E2E_ORIG_ACTIVE_PLAYLIST_ID" ]; then
    local active_restore_body
    if [ "$E2E_ORIG_ACTIVE_PLAYLIST_ID" = "__NULL__" ]; then
      active_restore_body='{"playlistId":null}'
    else
      active_restore_body="$(json_build_active_playlist "$E2E_ORIG_ACTIVE_PLAYLIST_ID")"
    fi
    if api_request "PUT" "/api/v1/playlists/active" "$active_restore_body" && [ "$LAST_STATUS" = "200" ]; then
      echo "  restored active playlist (${E2E_ORIG_ACTIVE_PLAYLIST_ID})"
    else
      echo "  WARN: failed to restore active playlist (HTTP ${LAST_STATUS})" >&2
    fi
    E2E_ORIG_ACTIVE_PLAYLIST_ID=""
  fi

  if [ -n "$E2E_ORIG_CURRENT_PRESET_ID" ] && [ "$E2E_ORIG_CURRENT_PRESET_ID" != "__NULL__" ]; then
    local sel_body
    sel_body="$(json_build_select "$E2E_ORIG_CURRENT_PRESET_ID" "soft")"
    if api_request "POST" "/api/v1/presets/select" "$sel_body" && [ "$LAST_STATUS" = "200" ]; then
      echo "  restored current preset (${E2E_ORIG_CURRENT_PRESET_ID})"
    else
      echo "  WARN: failed to restore current preset (HTTP ${LAST_STATUS})" >&2
    fi
    E2E_ORIG_CURRENT_PRESET_ID=""
  fi

  if [ -n "$E2E_ORIG_AUDIO_MUTED" ]; then
    local mute_restore_body
    mute_restore_body="$(json_build_audio_mute "$E2E_ORIG_AUDIO_MUTED")"
    if api_request "PUT" "/api/v1/audio/mute" "$mute_restore_body" && [ "$LAST_STATUS" = "200" ]; then
      echo "  restored audio mute (${E2E_ORIG_AUDIO_MUTED})"
    else
      echo "  WARN: failed to restore audio mute (HTTP ${LAST_STATUS})" >&2
    fi
    E2E_ORIG_AUDIO_MUTED=""
  fi

  if [ -n "$E2E_ORIG_LOCAL_ENABLED" ]; then
    local local_action="stop"
    if [ "$E2E_ORIG_LOCAL_ENABLED" = "true" ]; then
      local_action="start"
    fi
    if api_request "POST" "/api/v1/visualizer/${local_action}" '{"local":true}' && [ "$LAST_STATUS" = "200" ]; then
      echo "  restored local visualizer (enabled=${E2E_ORIG_LOCAL_ENABLED})"
    else
      echo "  WARN: failed to restore local visualizer (HTTP ${LAST_STATUS})" >&2
    fi
    E2E_ORIG_LOCAL_ENABLED=""
  fi

  if [ -n "$E2E_ORIG_NDI_ENABLED" ]; then
    local ndi_action="stop"
    if [ "$E2E_ORIG_NDI_ENABLED" = "true" ]; then
      ndi_action="start"
    fi
    if api_request "POST" "/api/v1/visualizer/${ndi_action}" '{"ndi":true}' && [ "$LAST_STATUS" = "200" ]; then
      echo "  restored NDI visualizer (enabled=${E2E_ORIG_NDI_ENABLED})"
    else
      echo "  WARN: failed to restore NDI visualizer (HTTP ${LAST_STATUS})" >&2
    fi
    E2E_ORIG_NDI_ENABLED=""
  fi

  # Restore playback last so startVisualizer's automatic unpause does not clobber isPaused.
  if [ -n "$E2E_ORIG_PLAYBACK_JSON" ] && [ "$E2E_ORIG_PLAYBACK_JSON" != "{}" ]; then
    if api_request "PATCH" "/api/v1/playback" "$E2E_ORIG_PLAYBACK_JSON" && [ "$LAST_STATUS" = "200" ]; then
      echo "  restored playback settings"
    else
      echo "  WARN: failed to restore playback settings (HTTP ${LAST_STATUS})" >&2
    fi
    E2E_ORIG_PLAYBACK_JSON=""
  fi

  E2E_NEED_RESTORE=0
}

run_e2e() {
  if [ "$HAS_PYTHON3" -eq 0 ] && [ "$HAS_JQ" -eq 0 ]; then
    die "e2e mode requires either python3 or jq for JSON state capture/restore."
  fi

  run_smoke

  echo ""
  echo "Running end-to-end read+write tests (with state restore)..."
  echo ""

  # Capture authRequired from health.
  local auth_required="false"
  if api_request "GET" "/api/v1/health" "" && [ "$LAST_STATUS" = "200" ]; then
    auth_required="$(json_get "$LAST_BODY_FILE" "authRequired")"
  fi

  # Capture initial state so EXIT trap can restore cleanly.
  if ! api_request "GET" "/api/v1/state" "" || [ "$LAST_STATUS" != "200" ]; then
    record_fail "Capture initial state" "HTTP ${LAST_STATUS}"
    return 1
  fi
  local state_file="$LAST_BODY_FILE"
  E2E_ORIG_CURRENT_PRESET_ID="$(json_get "$state_file" "currentPreset.id")"
  E2E_ORIG_ACTIVE_PLAYLIST_ID="$(json_get "$state_file" "activePlaylistId")"
  E2E_ORIG_PLAYBACK_JSON="$(json_pick_object "$state_file" "playback" \
    isPaused isPresetLocked isShuffled presetDurationSec softCutDurationSec beatSensitivity)"
  E2E_ORIG_AUDIO_MUTED="$(json_get "$state_file" "audio.settings.isMuted")"
  E2E_ORIG_LOCAL_ENABLED="$(json_get "$state_file" "video.local.enabled")"
  E2E_ORIG_NDI_ENABLED="$(json_get "$state_file" "video.ndi.enabled")"
  if [ "$E2E_ORIG_AUDIO_MUTED" = "__NULL__" ]; then E2E_ORIG_AUDIO_MUTED="false"; fi
  if [ "$E2E_ORIG_LOCAL_ENABLED" = "__NULL__" ]; then E2E_ORIG_LOCAL_ENABLED="false"; fi
  if [ "$E2E_ORIG_NDI_ENABLED" = "__NULL__" ]; then E2E_ORIG_NDI_ENABLED="false"; fi
  E2E_NEED_RESTORE=1

  # Preset navigation tests (if at least one preset is indexed).
  local first_preset_id="__NULL__"
  local first_preset_slug="__NULL__"
  if api_request "GET" "/api/v1/presets?limit=1&offset=0" "" && [ "$LAST_STATUS" = "200" ]; then
    first_preset_id="$(json_get "$LAST_BODY_FILE" "items.0.id")"
    first_preset_slug="$(json_get "$LAST_BODY_FILE" "items.0.slug")"
  fi

  if [ "$first_preset_id" != "__NULL__" ]; then
    local target_ref="$first_preset_slug"
    if [ "$target_ref" = "__NULL__" ] || [ -z "$target_ref" ]; then
      target_ref="$first_preset_id"
    fi
    local sel_body
    sel_body="$(json_build_select "$target_ref" "soft")"
    expect_status "POST /api/v1/presets/select (by slug/id)" "200" "POST" "/api/v1/presets/select" "$sel_body" || true
    expect_status "POST /api/v1/presets/next (empty body)" "200" "POST" "/api/v1/presets/next" "" || true
    expect_status "POST /api/v1/presets/next (soft)" "200" "POST" "/api/v1/presets/next" '{"transition":"soft"}' || true
    expect_status "POST /api/v1/presets/previous" "200" "POST" "/api/v1/presets/previous" '{"transition":"soft"}' || true
    expect_status "POST /api/v1/presets/random" "200" "POST" "/api/v1/presets/random" '{"transition":"soft"}' || true
  else
    record_skip "Preset select/next/prev/random" "no indexed presets"
  fi

  # Active playlist tests
  local first_playlist_id="__NULL__"
  if api_request "GET" "/api/v1/playlists" "" && [ "$LAST_STATUS" = "200" ]; then
    first_playlist_id="$(json_get "$LAST_BODY_FILE" "0.id")"
  fi
  if [ "$first_playlist_id" != "__NULL__" ]; then
    local act_body
    act_body="$(json_build_active_playlist "$first_playlist_id")"
    expect_status "PUT /api/v1/playlists/active (set first)" "200" "PUT" "/api/v1/playlists/active" "$act_body" || true
  else
    record_skip "PUT /api/v1/playlists/active (set first)" "no playlists available"
  fi
  expect_status "PUT /api/v1/playlists/active (clear)" "200" "PUT" "/api/v1/playlists/active" '{"playlistId":null}' || true
  expect_status "PUT /api/v1/playlists/active (unknown -> 404)" "404" "PUT" "/api/v1/playlists/active" '{"playlistId":"nonexistent-playlist-xyz"}' || true

  # Playback patch (6 streamlined fields only)
  expect_status "PATCH /api/v1/playback" "200" "PATCH" "/api/v1/playback" \
    '{"isPresetLocked":true,"presetDurationSec":42.0,"softCutDurationSec":2.5,"beatSensitivity":1.5}' || true

  # Audio mute toggle & validation
  local toggled_mute="true"
  if [ "$E2E_ORIG_AUDIO_MUTED" = "true" ]; then
    toggled_mute="false"
  fi
  expect_status "PUT /api/v1/audio/mute (toggle)" "200" "PUT" "/api/v1/audio/mute" \
    "{\"isMuted\":${toggled_mute}}" || true
  expect_status "PUT /api/v1/audio/mute (invalid -> 400)" "400" "PUT" "/api/v1/audio/mute" '{}' || true

  # Visualizer start/stop & validation
  expect_status "POST /api/v1/visualizer/start (local)" "200" "POST" "/api/v1/visualizer/start" '{"local":true}' || true
  expect_status "POST /api/v1/visualizer/stop (local)" "200" "POST" "/api/v1/visualizer/stop" '{"local":true}' || true
  expect_status "POST /api/v1/visualizer/start (invalid -> 400)" "400" "POST" "/api/v1/visualizer/start" '{"local":"bad"}' || true

  # Pairing negative check
  local pair_body
  pair_body="$(json_build_pair "000000" "AcidScope Smoke Script" "cli")"
  if [ "$auth_required" = "true" ]; then
    if ! api_request "POST" "/api/v1/auth/pair" "$pair_body"; then
      record_fail "POST /api/v1/auth/pair (negative)" "curl error"
    elif [ "$LAST_STATUS" = "401" ] || [ "$LAST_STATUS" = "429" ]; then
      record_pass "POST /api/v1/auth/pair (negative)" "HTTP ${LAST_STATUS}"
    else
      record_fail "POST /api/v1/auth/pair (negative)" "expected HTTP 401 or 429, got HTTP ${LAST_STATUS}"
    fi
  else
    expect_status "POST /api/v1/auth/pair (disabled -> 501)" "501" "POST" "/api/v1/auth/pair" "$pair_body" || true
  fi

  restore_e2e_state
}

print_cheatsheet() {
  local auth_flag=""
  if [ -n "$TOKEN" ]; then
    auth_flag=" -H $(shell_quote "Authorization: Bearer ${TOKEN}")"
  fi
  cat <<EOF
# AcidScope Local Control API curl Cheatsheet
# Base URL: ${BASE_URL}
# Set BASE_URL / TOKEN in your shell:
export ACIDSCOPE_URL=$(shell_quote "$BASE_URL")
EOF
  if [ -n "$TOKEN" ]; then
    echo "export ACIDSCOPE_TOKEN=$(shell_quote "$TOKEN")"
  fi
  cat <<EOF

# Health & Auth
curl -sS ${BASE_URL}/api/v1/health | jq
curl -sS -X POST -H 'Content-Type: application/json' -d '{"pin":"123456","clientName":"Local curl","clientType":"cli"}' ${BASE_URL}/api/v1/auth/pair | jq

# State & Visualizer Lifecycle
curl -sS${auth_flag} ${BASE_URL}/api/v1/state | jq
curl -sS -X POST${auth_flag} ${BASE_URL}/api/v1/visualizer/start | jq
curl -sS -X POST${auth_flag} -H 'Content-Type: application/json' -d '{"local":true,"ndi":true}' ${BASE_URL}/api/v1/visualizer/start | jq
curl -sS -X POST${auth_flag} ${BASE_URL}/api/v1/visualizer/stop | jq
curl -sS -X POST${auth_flag} -H 'Content-Type: application/json' -d '{"ndi":true}' ${BASE_URL}/api/v1/visualizer/stop | jq

# Presets
curl -sS${auth_flag} --get --data-urlencode 'q=neon' --data-urlencode 'limit=20' --data-urlencode 'offset=0' ${BASE_URL}/api/v1/presets | jq
curl -sS -X POST${auth_flag} -H 'Content-Type: application/json' -d '{"presetId":"<ID_OR_SLUG>","transition":"soft"}' ${BASE_URL}/api/v1/presets/select | jq
curl -sS -X POST${auth_flag} -H 'Content-Type: application/json' -d '{"transition":"soft"}' ${BASE_URL}/api/v1/presets/next | jq
curl -sS -X POST${auth_flag} -H 'Content-Type: application/json' -d '{"transition":"hard"}' ${BASE_URL}/api/v1/presets/previous | jq
curl -sS -X POST${auth_flag} -H 'Content-Type: application/json' -d '{"favoritesOnly":false,"transition":"soft"}' ${BASE_URL}/api/v1/presets/random | jq

# Playlists & Tags
curl -sS${auth_flag} ${BASE_URL}/api/v1/playlists | jq
curl -sS -X PUT${auth_flag} -H 'Content-Type: application/json' -d '{"playlistId":"<PLAYLIST_ID>"}' ${BASE_URL}/api/v1/playlists/active | jq
curl -sS -X PUT${auth_flag} -H 'Content-Type: application/json' -d '{"playlistId":null}' ${BASE_URL}/api/v1/playlists/active | jq
curl -sS${auth_flag} ${BASE_URL}/api/v1/tags | jq

# Playback & Audio Mute
curl -sS -X PATCH${auth_flag} -H 'Content-Type: application/json' -d '{"isPaused":false,"isPresetLocked":false,"isShuffled":true,"presetDurationSec":30,"softCutDurationSec":3,"beatSensitivity":1.2}' ${BASE_URL}/api/v1/playback | jq
curl -sS -X PUT${auth_flag} -H 'Content-Type: application/json' -d '{"isMuted":true}' ${BASE_URL}/api/v1/audio/mute | jq

# Snapshot & WebSocket probe (Bearer header only; plain HTTP returns 426 Upgrade Required when authorized)
curl -sS${auth_flag} -o /tmp/acidscope-snapshot.jpg -w 'HTTP %{http_code} (%{size_download} bytes)\n' '${BASE_URL}/api/v1/snapshot.jpg?width=480'
curl -sS -i${auth_flag} ${BASE_URL}/api/v1/ws
EOF
}

# Parse global options.
while [ "$#" -gt 0 ]; do
  case "$1" in
    --url)
      [ "$#" -ge 2 ] || die "Missing value for --url"
      BASE_URL="$2"
      shift 2
      ;;
    --host)
      [ "$#" -ge 2 ] || die "Missing value for --host"
      HOST_OVERRIDE="$2"
      shift 2
      ;;
    --port)
      [ "$#" -ge 2 ] || die "Missing value for --port"
      PORT_OVERRIDE="$2"
      shift 2
      ;;
    --token)
      [ "$#" -ge 2 ] || die "Missing value for --token"
      TOKEN="$2"
      TOKEN_EXPLICIT=1
      shift 2
      ;;
    -v|--verbose)
      VERBOSE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "Unknown option: $1 (use --help for usage)"
      ;;
    *)
      break
      ;;
  esac
done

# Resolve BASE_URL from --host / --port if provided.
if [ -n "$HOST_OVERRIDE" ] || [ -n "$PORT_OVERRIDE" ]; then
  local_host="${HOST_OVERRIDE:-127.0.0.1}"
  local_port="${PORT_OVERRIDE:-8765}"
  BASE_URL="http://${local_host}:${local_port}"
fi
BASE_URL="$(strip_trailing_slash "$BASE_URL")"

# Auto-load local token if not explicitly supplied via --token or ACIDSCOPE_TOKEN.
if [ "$TOKEN_EXPLICIT" -eq 0 ] && [ -z "$TOKEN" ] && [ -f "$DEFAULT_TOKEN_FILE" ]; then
  TOKEN="$(trim_whitespace "$(cat "$DEFAULT_TOKEN_FILE")")"
fi

CMD="${1:-smoke}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$CMD" in
  smoke)
    run_smoke
    print_summary
    ;;
  e2e)
    run_e2e
    print_summary
    ;;
  cheatsheet)
    print_cheatsheet
    ;;
  health)
    run_interactive "GET" "/api/v1/health"
    ;;
  start|visualizer-start)
    body="$(json_build_visualizer_lifecycle "${1:-}")"
    run_interactive "POST" "/api/v1/visualizer/start" "$body"
    ;;
  stop|visualizer-stop)
    body="$(json_build_visualizer_lifecycle "${1:-}")"
    run_interactive "POST" "/api/v1/visualizer/stop" "$body"
    ;;
  state)
    run_interactive "GET" "/api/v1/state"
    ;;
  presets)
    q="${1:-}"
    limit="${2:-50}"
    init_workdir
    out_file="$(mktemp "${WORK_DIR}/resp.XXXXXX")"
    curl_args=(-sS --get -o "$out_file" -w "%{http_code}")
    if [ -n "$TOKEN" ]; then
      curl_args+=(-H "Authorization: Bearer ${TOKEN}")
    fi
    if [ -n "$q" ]; then
      curl_args+=(--data-urlencode "q=${q}")
    fi
    curl_args+=(--data-urlencode "limit=${limit}" --data-urlencode "offset=0")
    curl_args+=("${BASE_URL}/api/v1/presets")
    if [ "$VERBOSE" -eq 1 ]; then
      echo ">>> curl -sS --get ${q:+--data-urlencode q=$(shell_quote "$q") }--data-urlencode limit=${limit} --data-urlencode offset=0 $(shell_quote "${BASE_URL}/api/v1/presets")" >&2
    fi
    LAST_STATUS="$(curl "${curl_args[@]}")"
    echo "HTTP ${LAST_STATUS}" >&2
    pretty_print_json_file "$out_file"
    echo ""
    case "$LAST_STATUS" in 2*) exit 0 ;; *) exit 1 ;; esac
    ;;
  select)
    [ "$#" -ge 1 ] || die "Usage: select <id-or-slug> [soft|hard]"
    transition="${2:-soft}"
    body="$(json_build_select "$1" "$transition")"
    run_interactive "POST" "/api/v1/presets/select" "$body"
    ;;
  next)
    transition="${1:-}"
    if [ -n "$transition" ]; then
      run_interactive "POST" "/api/v1/presets/next" "$(json_build_step "$transition")"
    else
      run_interactive "POST" "/api/v1/presets/next" ""
    fi
    ;;
  prev|previous)
    transition="${1:-}"
    if [ -n "$transition" ]; then
      run_interactive "POST" "/api/v1/presets/previous" "$(json_build_step "$transition")"
    else
      run_interactive "POST" "/api/v1/presets/previous" ""
    fi
    ;;
  random)
    transition="${1:-}"
    if [ -n "$transition" ]; then
      run_interactive "POST" "/api/v1/presets/random" "$(json_build_step "$transition")"
    else
      run_interactive "POST" "/api/v1/presets/random" ""
    fi
    ;;
  playlists)
    run_interactive "GET" "/api/v1/playlists"
    ;;
  active-playlist)
    [ "$#" -ge 1 ] || die "Usage: active-playlist <id-or-slug|null>"
    body="$(json_build_active_playlist "$1")"
    run_interactive "PUT" "/api/v1/playlists/active" "$body"
    ;;
  tags)
    run_interactive "GET" "/api/v1/tags"
    ;;
  playback)
    [ "$#" -ge 1 ] || die "Usage: playback <json>"
    run_interactive "PATCH" "/api/v1/playback" "$1"
    ;;
  mute|audio-mute)
    body="$(json_build_audio_mute "${1:-true}")"
    run_interactive "PUT" "/api/v1/audio/mute" "$body"
    ;;
  unmute)
    run_interactive "PUT" "/api/v1/audio/mute" '{"isMuted":false}'
    ;;
  snapshot)
    out_path="${1:-$DEFAULT_SNAPSHOT_OUT}"
    width="${2:-480}"
    if ! api_request "GET" "/api/v1/snapshot.jpg?width=$(urlencode "$width")" "" "$out_path"; then
      die "curl failed connecting to ${BASE_URL}/api/v1/snapshot.jpg"
    fi
    if [ "$LAST_STATUS" = "200" ]; then
      size="$(wc -c < "$out_path" | tr -d '[:space:]')"
      echo "HTTP 200 -> saved ${out_path} (${size} bytes)"
      exit 0
    else
      echo "HTTP ${LAST_STATUS}" >&2
      pretty_print_json_file "$out_path" >&2
      echo "" >&2
      exit 1
    fi
    ;;
  pair)
    [ "$#" -ge 1 ] || die "Usage: pair <pin> [clientName] [clientType]"
    pin="$1"
    client_name="${2:-AcidScope Local Test}"
    client_type="${3:-cli}"
    body="$(json_build_pair "$pin" "$client_name" "$client_type")"
    run_interactive "POST" "/api/v1/auth/pair" "$body"
    ;;
  *)
    die "Unknown command: ${CMD} (use --help for usage)"
    ;;
esac
