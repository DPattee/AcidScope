# AcidScope Stream Deck Plugin

Native Elgato Stream Deck SDK v2 plugin (`com.acidscope.streamdeck.sdPlugin`, macOS & Windows, Stream Deck 6.5+) for real-time tactile control of **AcidScope** over its REST (`/api/v1/*`) and WebSocket (`/api/v1/ws`) Control Plane API.

## Features

- **Zero-config local macOS auth:** Automatically reads `~/.config/acidscope/local.token` (or `$XDG_CONFIG_HOME/acidscope/local.token`) when connecting to loopback (`127.0.0.1` / `localhost` / `::1`).
- **Remote LAN pairing:** Pair with any AcidScope Mac via a 6-digit PIN in the Property Inspector; stores the Bearer token in Stream Deck global settings with automatic WebSocket reconnect and backoff.
- **13 Actions (Keys & Stream Deck+ Dials):**
  - *Preset Control:* Next Preset, Previous Preset, Random Preset (Favorite / Tag / Playlist filters, soft/hard cut), Select Preset (active highlight), Now Playing (live title + optional throttled `/api/v1/snapshot.jpg` thumbnail).
  - *Playback & Audio:* Preset Lock, Play / Pause, Audio Mute (real-time WebSocket state sync).
  - *Outputs:* Start / Stop Visualizer, Local Display Output, NDI Output (with live receiver-count badge updated from `video.updated` & 1 Hz `metrics.updated`).
  - *Dials / Steppers:* Beat Sensitivity (`0.2x–3.0x`) and Preset Duration (`5s–120s`) with optimistic touch-strip feedback, coalesced `PATCH /api/v1/playback` updates, dial press/touch actions, and Keypad stepper mode fallback.

> **Note:** On remote pairing, the plugin sends `clientType: "cli"` (with default `clientName: "Elgato Stream Deck"`) so it works out of the box with AcidScope's current `ClientType` contract (`ios | cli | widget | mac`).

## Prerequisites

- Node.js 20.5+ (for local development & bundling)
- Elgato Stream Deck 6.5+ (macOS 12+ or Windows 10+)
- AcidScope running with the Control Plane API enabled (default `http://127.0.0.1:8765`)

## Development & Packaging

```bash
cd Plugins/StreamDeck
npm install
npm run typecheck      # Strict TypeScript check
npm test               # Unit & mock-server integration tests (Vitest)
npm run build          # Rollup bundle -> com.acidscope.streamdeck.sdPlugin/bin/plugin.js
npm run validate       # Official @elgato/cli schema & asset validation
npm run pack           # Builds, validates, and outputs dist/com.acidscope.streamdeck.streamDeckPlugin
```

To regenerate the bundled PNG icons (zero native dependencies, AcidScope Jazz palette):

```bash
npm run generate-icons
```

## Installing in Stream Deck

Double-click the generated `dist/com.acidscope.streamdeck.streamDeckPlugin` file to install it in Elgato Stream Deck.

- **Same Mac:** Drag any AcidScope action onto a key or dial—it connects automatically via `http://127.0.0.1:8765` and `~/.config/acidscope/local.token`.
- **Remote LAN (macOS or Windows):** In the action's Property Inspector, enter `http://<mac-ip>:8765`, generate a 6-digit PIN in **AcidScope → Network → Pair New Device**, enter the PIN, and click **Pair**.
