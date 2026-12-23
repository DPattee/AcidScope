# AcidScope — System Architecture & Engineering Design Document

> **Document Purpose:** Master architectural specification and phased build plan for **AcidScope**, designed to be executed incrementally across future implementation sessions with **Neon Orchestrator**.
>
> **Target Platform Baseline:** macOS 15+ (Apple Silicon primary, Universal-ready), iOS 17+ (Companion App), Linux (`x86_64`/`arm64`) & Windows (`x86_64`/`arm64`) CLI, Swift 6 / C++17 / Metal / OpenGL 4.1 Core.

---

## 1. Executive Summary & Product Vision

**AcidScope** is a native macOS, MilkDrop-compatible real-time audio visualizer blending classic 90s visualizer aesthetics with modern broadcast (NDI) and remote-control workflows.

### Core Capabilities

1. **Full `.milk` Preset Compatibility:** Powered by an embedded native `libprojectM` v4 C/C++ engine rendering MilkDrop 2/3 presets (EEL2 per-frame/per-vertex equations, warp/composite shaders, custom shapes & waves, beat detection).
2. **Flexible Multi-Source Audio Input:**
   - Native macOS **System Audio & Per-App Audio** via Core Audio Process Taps (`CATapDescription`, macOS 14.2+) — no virtual audio drivers required.
   - Standard **Core Audio Input Devices** (microphones, USB audio interfaces, DJ mixers, virtual devices).
   - **Remote NDI Audio Receive** (audio-only bandwidth mode for minimal LAN load, auto-discovered via NDI/mDNS).
3. **Flexible Multi-Sink Video Output:**
   - **Local Display:** Windowed or native/borderless Fullscreen on any attached display (`MTKView` with zero-copy `IOSurface` Metal presentation + optional retro 90s HUD).
   - **Headless / Menu-Bar NDI-Only:** Renders offscreen and streams over NDI without requiring an open visualizer window.
   - **Simultaneous Local + NDI Output:** Renders once on the GPU and fans out zero-copy to both local Metal display and NDI video send.
4. **Unified Remote Control Plane:**
   - Embedded **HTTP REST + WebSocket API** advertised over LAN via **Bonjour (`_acidscope._tcp`)** with **6-digit PIN / QR pairing** and revocable **Bearer tokens**.
   - Drives four first-class clients sharing a single Swift protocol package:
     1. Native **macOS App** (Control Window + Visualizer Window + Menu Bar Extra)
     2. **Cross-Platform Command-Line Interface** (`acidscope` for macOS, Linux, and Windows)
     3. **macOS Desktop Widgets** (`WidgetKit` with interactive `AppIntent` controls)
     4. **iOS Companion App** (SwiftUI remote control with Bonjour discovery & live preview)

---

## 2. System Architecture Overview

### 2.1 High-Level Component Diagram

```mermaid
flowchart LR
    subgraph AudioSources["Audio Input Layer"]
        TAP["Core Audio Process Tap\n(System / Per-App)"]
        CAIN["Core Audio Input\n(Mic / Interface)"]
        NDIA["NDI Audio Receiver\n(Audio-Only Mode)"]
    end

    subgraph AudioPipe["Audio Processing"]
        RB["Lock-Free SPSC Ring Buffer\n(Float32 Stereo 48kHz)"]
        AR["AudioRouter\n(Gain, AGC, Mute, Meters)"]
    end

    subgraph RenderCore["Render & GPU Bridge"]
        PM["libprojectM v4\n(Dedicated CGL Thread)"]
        IOS["Triple-Buffered IOSurface\n(BGRA8 Shared Memory)"]
    end

    subgraph VideoSinks["Video Output Layer"]
        MTK["Local Display Sink\n(Metal MTKView + HUD)"]
        CS["Metal Compute Shader\n(Y-Flip + BGRA to UYVY)"]
        NDIV["NDI Video Sender\n(Async v2 + Optional Audio)"]
    end

    subgraph Control["Control Plane"]
        STATE["AppState Actor & PresetManager"]
        API["Embedded REST + WS Server\n(Hummingbird 2 + Bonjour)"]
        AG["App Group Bridge\n(Widget State + Snapshot)"]
    end

    subgraph Clients["Control Clients"]
        MACUI["macOS App UI & Menu Bar"]
        CLI["acidscope CLI"]
        WIDGET["macOS WidgetKit Extension"]
        IOSAPP["iOS Companion App"]
    end

    TAP --> RB
    CAIN --> RB
    NDIA --> RB
    RB --> AR
    AR --> PM
    AR -.->|"Audio Meters (15Hz)"| STATE
    AR -.->|"Optional Audio Passthrough"| NDIV

    PM --> IOS
    IOS --> MTK
    IOS --> CS
    CS --> NDIV
    IOS -.->|"Throttled JPEG Thumbnail"| API

    STATE <--> PM
    STATE <--> AR
    STATE <--> VideoSinks
    STATE <--> API
    STATE --> AG

    MACUI <--> STATE
    CLI <-->|"REST / WS"| API
    IOSAPP <-->|"LAN REST / WS"| API
    WIDGET <-->|"Loopback REST + App Group"| API
    AG --> WIDGET
```

### 2.2 Threading & Real-Time Concurrency Model

Real-time audio/video pipelines fail if locks or Swift actor hops occur on audio or GPU threads. AcidScope enforces five strict execution domains:

| Execution Domain | Mechanism | QoS / Priority | Rules & Constraints |
| :--- | :--- | :--- | :--- |
| **Audio Capture Thread(s)** | Core Audio IOProc callback / NDI receive thread | Real-Time (`AURender` / high priority) | **Strictly lock-free & allocation-free.** No Swift `async`, no Obj-C messaging, no `malloc`, no mutexes. Converts/normalizes incoming PCM and writes into an atomic SPSC ring buffer. |
| **OpenGL Render Thread** | Dedicated POSIX/Foundation `Thread` owning `CGLContextObj` | `.userInteractive` | Exclusive owner of `projectm_handle` and GL resources. Drains PCM ring buffer, drains lock-free control command queue (preset loads, parameter updates), renders into next `IOSurface`-backed FBO, inserts `GLsync` fence, publishes latest surface index atomically. |
| **Display / Metal Thread** | `MTKView` / `CVDisplayLink` (on `@MainActor` or Metal queue) | `.userInteractive` | Reads latest published `IOSurface` as `MTLTexture` (zero-copy) and draws fullscreen quad + HUD to `MTKView` drawable. Never blocks waiting on OpenGL. |
| **NDI Send Queue** | Dedicated serial `DispatchQueue` + Metal command buffer completion handler | `.userInitiated` | Dispatches Metal compute kernel (Y-flip + BGRA→UYVY into double-buffered `storageModeShared` `MTLBuffer`), calls `NDIlib_send_send_video_async_v2` on completion. Zero CPU pixel-format conversion. |
| **Control Plane & UI** | Swift Concurrency (`@MainActor` for SwiftUI/AppKit, custom `actor` for `AppState`, SwiftNIO event loops for Hummingbird 2) | `.default` / `.userInitiated` | Handles REST/WS requests, preset indexing, Bonjour discovery, NDI discovery polling, settings persistence, and WidgetKit refreshes. Pushes immutable snapshots/commands to Render/Audio threads via atomic queues. |

---

## 3. Non-Sandboxed vs. Sandboxed Implementation Comparison

A primary architectural decision for macOS apps combining Core Audio Process Taps, NDI networking, user preset directories, local HTTP servers, and WidgetKit is **Non-Sandboxed (Direct Distribution / Developer ID)** vs. **Sandboxed (Mac App Store)**.

> [!NOTE]
> Even when the macOS host app is **non-sandboxed**, two components of AcidScope are **always sandboxed by Apple OS policy**:
> 1. The **macOS WidgetKit Extension** (`AcidScopeMacWidget.appex`)
> 2. The **iOS Companion App** (`AcidScopeiOS.app`)

### 3.1 Subsystem-by-Subsystem Comparison

| Subsystem | Non-Sandboxed (Direct / Developer ID + Notarization) | Sandboxed (Mac App Store) | Engineering & UX Impact |
| :--- | :--- | :--- | :--- |
| **Core Audio Process Taps (`CATapDescription`)** | Works directly in-process with `NSAudioCaptureUsageDescription` in `Info.plist`. Prompts user once in *Privacy & Security → System Audio Recording Only*. | Frequently restricted or silently blocked for cross-PID process enumeration/tapping under strict App Sandbox profiles without special Apple-granted entitlements or `ScreenCaptureKit` fallback (which escalates to the scarier *Screen Recording* TCC permission). | **High impact.** Non-sandboxed enables clean, in-process system & per-app audio capture without Screen Recording permission. |
| **Core Audio Input Devices** | Works directly with `NSMicrophoneUsageDescription` + Hardened Runtime `com.apple.security.device.audio-input`. | Works with `com.apple.security.device.audio-input` + `NSMicrophoneUsageDescription`. | **Low impact.** Nearly identical. |
| **NDI SDK v6 (`libndi.dylib`)** | Bundle `libndi.dylib` in `Contents/Frameworks/`, re-sign with Developer ID + Hardened Runtime (`--options runtime`). Full mDNS/multicast/TCP/UDP discovery and streaming out of the box. | Must bundle & re-sign `libndi.dylib` under `3rd Party Mac Developer Application`, request `network.client` + `network.server`, pass MAS automated private-API scanner, and justify listening sockets + NDI runtime behavior to App Review. Any `MAP_JIT` or undocumented symbol in third-party `libndi.dylib` causes immediate MAS rejection. | **High risk in MAS.** NDI SDK binaries are closed-source; future NDI updates can break MAS automated validation. |
| **`.milk` Preset Folders & Hot-Reloading** | Direct read/watch access to any user-selected folder (e.g., `~/Music/MilkDrop`, external drives, symlinks) via standard paths and `FSEvents`. | Requires `NSOpenPanel` + persisting **Security-Scoped Bookmarks** (`URL.bookmarkData(options: .withSecurityScope)`) for every user folder, calling `startAccessingSecurityScopedResource()` on every launch, and handling stale bookmarks. CLI cannot pass arbitrary filesystem paths for the app to load unless previously bookmarked. | **Moderate impact.** Security-scoped bookmarks add state management overhead and restrict CLI path-loading commands. |
| **Embedded HTTP/WS Server & Bonjour** | Binds `0.0.0.0:8765` (or custom port) and advertises `_acidscope._tcp` freely. macOS prompts once for Local Network access (macOS 15+). | Requires `com.apple.security.network.server` + `com.apple.security.network.client` + `NSLocalNetworkUsageDescription` + `NSBonjourServices`. App Review scrutinizes embedded HTTP servers in Mac App Store apps. | **Moderate impact.** Feasible in sandbox, but extra App Review scrutiny. |
| **macOS WidgetKit Extension** | Widget extension is **sandboxed** regardless. Uses shared **App Group** (`group.<team>.acidscope` or `$(TeamIdentifierPrefix)com.acidscope.shared`) for state/snapshots + `com.apple.security.network.client` for `AppIntent` loopback HTTP calls to `127.0.0.1` (or App Group command queue). | Identical Widget Extension architecture. App Group identifier format must match MAS provisioning (`$(TeamIdentifierPrefix)...`). | **Identical design.** Solve once using App Groups + loopback HTTP. |
| **CLI (`acidscope`)** | Easily installed to `/usr/local/bin/acidscope` or Homebrew tap, or symlinked from `AcidScope.app/Contents/MacOS/acidscope`. Can auto-read local auth token from `~/.config/acidscope/local.token` or shared App Group. | MAS apps cannot install binaries into `/usr/local/bin` automatically; users must manually invoke/symlink from inside the `.app` bundle or install CLI separately via Homebrew. Sandboxed host app cannot write tokens to `~/.config/acidscope/`. | **Moderate impact.** Non-sandboxed makes CLI UX seamless. |
| **Launch at Login & Headless Mode** | `SMAppService.mainApp` works natively in macOS 13+. | `SMAppService.mainApp` works natively in macOS 13+. | **Low impact.** Identical. |
| **Distribution & Auto-Updates** | Signed with Developer ID, notarized via `notarytool`, distributed via GitHub Releases / DMG, **Homebrew Tap** (`brew install --cask` for app + bundled CLI, `brew install` for standalone CLI formula), and **Sparkle 2** auto-updater. Fast release cycle. | Distributed via Mac App Store. Built-in updates and Apple billing, but App Review delays and strict entitlement review. | **Operational tradeoff.** |
| **iOS Companion App** | Distributed via **TestFlight / iOS App Store** (or local Xcode sideload for personal use). Always sandboxed; requires `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_acidscope._tcp`). | Same — iOS apps are always sandboxed and distributed via App Store / TestFlight. | **Identical on iOS.** |

### 3.2 Entitlements & `Info.plist` Profile Comparison

#### Profile A: Non-Sandboxed Direct Distribution (Recommended Primary Target)
- **`AcidScopeMac.entitlements`** (Hardened Runtime enabled for Notarization):
  - `com.apple.security.app-sandbox` = `false`
  - `com.apple.security.device.audio-input` = `true`
  - `com.apple.security.application-groups` = `["$(TeamIdentifierPrefix)com.acidscope.shared"]`
  - *(Note: No `disable-library-validation` needed as long as `libndi.dylib` and `libprojectM` are re-signed with the same Team ID!)*
- **`Info.plist`**:
  - `NSAudioCaptureUsageDescription` — explains system/app audio capture for visualization.
  - `NSMicrophoneUsageDescription` — explains microphone/line-in audio capture.
  - `NSLocalNetworkUsageDescription` — explains NDI discovery/streaming and LAN remote control API.
  - `NSBonjourServices` = `["_acidscope._tcp", "_ndi._tcp"]`

#### Profile B: Sandboxed Mac App Store Target (Optional Secondary Configuration)
- **`AcidScopeMac-MAS.entitlements`**:
  - `com.apple.security.app-sandbox` = `true`
  - `com.apple.security.device.audio-input` = `true`
  - `com.apple.security.network.client` = `true`
  - `com.apple.security.network.server` = `true`
  - `com.apple.security.files.user-selected.read-only` = `true`
  - `com.apple.security.files.bookmarks.app-scope` = `true`
  - `com.apple.security.application-groups` = `["$(TeamIdentifierPrefix)com.acidscope.shared"]`
- **Additional MAS fallback required:** If Core Audio Process Tap is denied under App Sandbox in a future macOS release, fall back to `ScreenCaptureKit` audio-only capture (`SCStreamConfiguration.capturesAudio = true`) with user guidance.

#### Always-Sandboxed Companion Targets
- **`AcidScopeMacWidget.entitlements`**:
  - `com.apple.security.app-sandbox` = `true`
  - `com.apple.security.network.client` = `true`
  - `com.apple.security.application-groups` = `["$(TeamIdentifierPrefix)com.acidscope.shared"]`
- **`AcidScopeiOS.entitlements` / `Info.plist`**:
  - `NSLocalNetworkUsageDescription`
  - `NSBonjourServices` = `["_acidscope._tcp"]`
  - `NSCameraUsageDescription` (for QR code pairing)

### 3.3 Architectural Decision & Isolation Strategy

**Decision:** Build **Profile A (Non-Sandboxed + Hardened Runtime + Notarization)** as the primary macOS target, while isolating the three sandbox-sensitive boundaries behind Swift protocols from Day 1:

1. `PresetFolderAccessProvider`: Direct filesystem implementation (Profile A) vs. Security-Scoped Bookmark manager (Profile B).
2. `SystemAudioCaptureProvider`: Core Audio Process Tap implementation (Profile A) vs. ScreenCaptureKit audio fallback (Profile B).
3. `LocalAuthTokenStore`: Writes local CLI/widget credential to App Group container (works for both Profile A and Profile B) plus optional symlink/copy to `~/.config/acidscope/` in Profile A.

This avoids fighting App Sandbox during core R&D while preserving a clean path to a Mac App Store build if desired later.

---

## 4. Repository Layout & Modular Target Architecture

To ensure deterministic, merge-conflict-free builds across multiple Neon Orchestrator sessions, the Xcode workspace is generated declaratively from **`project.yml` via XcodeGen** (never hand-editing `.pbxproj` files), while core libraries and shared contracts live in local **Swift Packages**.

```text
AcidScope/
├── docs/
│   └── DESIGN.md                         # This design document
├── project.yml                           # XcodeGen spec (macOS App, Widget Extension, iOS App)
├── Scripts/
│   ├── build-projectm.sh                 # Builds libprojectM v4 -> ThirdParty/projectM/libprojectM.xcframework
│   ├── stage-ndi-sdk.sh                  # Locates NDI SDK headers & libndi.dylib, fixes rpath & codesign
│   ├── generate-project.sh               # Runs xcodegen + verifies SwiftPM resolution
│   ├── build-version.sh                  # Zero-state UTC build number (YYYYMMDD.<secs>) & short git SHA
│   ├── stamp-build-version.sh            # Stamps CFBundleVersion & GitCommitSHA into built Info.plist
│   ├── package-dmg.sh                    # Developer ID signing, notarization, DMG + CLI tarball creation
│   └── release-homebrew.sh               # Updates Cask & Formula versions/SHA-256 and runs brew audit/style
├── .github/workflows/
│   └── release-cli.yml                   # CI matrix: builds/tests CLI for macOS, Linux (x86_64/arm64), Windows (acidscope.exe)
├── Packaging/
│   ├── Homebrew/
│   │   ├── Casks/acidscope.rb            # Homebrew Cask (AcidScope.app + linked `acidscope` CLI + completions)
│   │   └── Formula/acidscope-cli.rb      # Standalone `acidscope` CLI formula (macOS + Linux Homebrew/Linuxbrew)
│   └── Scoop/
│       └── acidscope-cli.json            # Optional Windows Scoop manifest for `acidscope.exe`
├── ThirdParty/                           # Git-ignored build artifacts + committed modulemaps/licenses
│   ├── projectM/
│   │   ├── module.modulemap
│   │   └── libprojectM.xcframework/      # Generated by build-projectm.sh
│   ├── NDI/
│   │   ├── module.modulemap
│   │   ├── include/                      # NDI SDK v6 headers
│   │   └── libndi.dylib                  # Staged & re-signed universal dylib
│   └── Presets/                          # Curated permissive-licensed starter .milk presets
├── Packages/
│   ├── AcidScopeProtocol/                # Pure Swift (macOS + iOS + Linux + Windows CLI): zero native C deps
│   │   ├── Package.swift
│   │   └── Sources/AcidScopeProtocol/
│   │       ├── Models/                   # AppStateSnapshot, PresetInfo, AudioSource, VideoConfig, ErrorResponse
│   │       ├── Events/                   # WebSocketEvent, WebSocketCommand
│   │       ├── Auth/                     # PairingRequest, PairingResponse, ClientInfo
│   │       ├── Client/                   # AcidScopeAPIClient (URLSession REST + URLSessionWebSocketTask)
│   │       └── Discovery/                # AcidScopeBonjourConstants (_acidscope._tcp, TXT keys)
│   └── AcidScopeCore/                    # macOS Engine Package (links libprojectM + NDI + CoreAudio + Metal)
│       ├── Package.swift
│       └── Sources/
│           ├── CProjectMBridge/          # Thin C/ObjC++ shim: CGLContext, IOSurface FBO, GLsync, libprojectM v4
│           ├── CNDIBridge/               # Thin C shim: NDIlib_v6 load/init, find, recv (audio), send (video+audio)
│           ├── AcidScopeAudio/           # SPSC ring buffer, ProcessTapSource, CoreAudioInputSource, NDIAudioSource, AudioRouter
│           ├── AcidScopeRender/          # RenderCoordinator, IOSurfacePool, MetalDisplayRenderer, MetalUYVYConverter, SnapshotEncoder
│           ├── AcidScopePresets/         # PresetIndex, FileWatcher, PlaylistController, Favorites/Quarantine store
│           └── AcidScopeControl/         # AppState actor, Hummingbird 2 REST+WS server, BonjourAdvertiser, AuthManager, AppGroupBridge
├── Apps/
│   ├── AcidScopeMac/                     # macOS Host App (SwiftUI + AppKit)
│   │   ├── AcidScopeMacApp.swift         # App lifecycle, MenuBarExtra, Settings, WindowGroup
│   │   ├── Views/                        # ControlWindow, PresetBrowser, AudioPanel, OutputPanel, PairingSheet, RetroTheme
│   │   ├── VisualizerWindow/             # NSWindowController, MTKView wrapper, Fullscreen/Kiosk, Retro HUD, Keyboard shortcuts
│   │   └── Resources/                    # Info.plist, Entitlements, Assets, retro pixel/mono fonts
│   ├── AcidScopeMacWidget/               # macOS WidgetKit Extension (Always Sandboxed)
│   │   ├── AcidScopeWidgetBundle.swift
│   │   ├── Providers/                    # TimelineProvider reading App Group state + snapshot
│   │   ├── Views/                        # Small, Medium, Large widget layouts
│   │   └── Intents/                      # NextPresetIntent, PrevPresetIntent, ToggleLockIntent, ToggleNDIIntent
│   ├── AcidScopeCLI/                     # Cross-platform SwiftPM executable (`acidscope` / `acidscope.exe`: macOS, Linux, Windows)
│   │   ├── Package.swift                 # Depends on AcidScopeProtocol + swift-argument-parser
│   │   └── Sources/AcidScopeCLI/         # Subcommands: discover, pair, status, preset, audio, video, watch, snapshot
│   └── AcidScopeiOS/                     # iOS 17+ Companion App (SwiftUI)
│       ├── AcidScopeiOSApp.swift
│       ├── Discovery/                    # NWBrowser for _acidscope._tcp + QRCodeScanner + KeychainStore
│       └── Views/                        # RemoteDeckView, PresetLibraryView, AudioVideoSheet, HostPickerView
└── Tests/
    ├── AcidScopeProtocolTests/           # Codable round-trip, API client mock tests
    ├── AcidScopeCoreTests/               # SPSC ring buffer stress tests, Preset indexing, API endpoint/WS integration tests
    └── AcidScopeCLITests/                # CLI arg parsing & mock server tests
```

---

## 5. Deep-Dive Subsystem Specifications

### 5.1 MilkDrop Rendering Engine (`libprojectM` v4 + `IOSurface` + Metal)

#### 5.1.1 `libprojectM` v4 Integration
- Build **libprojectM v4** (latest `4.1.x` release tag) from source via `Scripts/build-projectm.sh` using CMake (`-DENABLE_GLES=OFF -DBUILD_TESTING=OFF -DCMAKE_OSX_ARCHITECTURES="arm64"` or `"arm64;x86_64"`).
- Wrap all C API calls inside `CProjectMBridge` so Swift never touches raw `CGLContextObj`, GL enums, or `projectm_handle` pointers directly.
- Key C API lifecycle calls:
  1. Create an offscreen OpenGL 4.1 Core Profile context via `CGLChoosePixelFormat` (`kCGLPFAAccelerated`, `kCGLPFAOpenGLProfile` = `kCGLOGLPVersion_3_2_Core`, `kCGLPFANoRecovery`) + `CGLCreateContext` + `CGLSetCurrentContext`.
  2. Call `projectm_create()` **only after** `CGLSetCurrentContext` succeeds on the dedicated Render Thread.
  3. Configure engine properties via v4 C API:
     - `projectm_set_window_size(pm, width, height)`
     - `projectm_set_fps(pm, targetFps)`
     - `projectm_set_mesh_size(pm, meshX, meshY)` (default `48x36`, configurable up to `128x96`)
     - `projectm_set_preset_duration(pm, seconds)`
     - `projectm_set_soft_cut_duration(pm, seconds)`
     - `projectm_set_beat_sensitivity(pm, sensitivity)`
     - `projectm_set_hard_cut_enabled(pm, enabled)` / `projectm_set_hard_cut_sensitivity(pm, val)`
     - `projectm_set_preset_locked(pm, locked)`
     - `projectm_set_aspect_correction(pm, true)`
     - Register callbacks: `projectm_set_preset_switch_failed_event_callback` (auto-quarantines broken `.milk` files and advances cleanly!).

#### 5.1.2 Zero-Copy `IOSurface` Triple-Buffered Bridge
To support headless NDI rendering AND simultaneous local display at 60–120 fps without `glReadPixels` CPU stalls:

1. Allocate a pool of **3 `IOSurfaceRef`s** at the active render canvas size (e.g., `1920x1080`, `kCVPixelFormatType_32BGRA`, 4 bytes/pixel, 16-byte row alignment).
2. For each `IOSurface`, attach an OpenGL texture (`GL_TEXTURE_RECTANGLE`) via `CGLTexImageIOSurface2D(..., GL_RGBA8, w, h, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, surface, 0)` and attach it as `GL_COLOR_ATTACHMENT0` to a dedicated FBO (`glFBO[i]`).
3. Import each `IOSurface` into Metal once via `MTLDevice.makeTexture(descriptor:iosurface:plane:)` (`pixelFormat = .bgra8Unorm`, `storageMode = .shared`, `usage = [.shaderRead]`).
4. **Per-frame render step (on OpenGL Render Thread):**
   - Pick next free slot `i` (not currently read by Metal or NDI).
   - Drain pending float32 stereo PCM chunks from the lock-free ring buffer and call `projectm_pcm_add_float(pm, samples, frameCount, PROJECTM_STEREO)`.
   - Bind `glFBO[i]` and call `projectm_opengl_render_frame_fbo(pm, glFBO[i])`.
   - Call `glFlush()` and record a `GLsync` (`glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)`). Wait/confirm fence completion before signaling `latestPublishedSlot = i` (or call `glFinish()` only on the tiny FBO command stream if fence latency causes visual artifacts; benchmark both in Phase 1).
   - Notify active sinks (`LocalDisplaySink`, `NDIVideoSink`, and throttled `SnapshotEncoder`).
5. **Coordinate System Note:** OpenGL renders with `(0,0)` at bottom-left, whereas Metal textures and NDI video frames use `(0,0)` at top-left. Both `LocalDisplaySink`'s vertex shader and `NDIVideoSink`'s Metal compute kernel invert `v = 1.0 - v` in the same pass at zero extra cost.
6. **Canvas Resize Handling:** Re-allocate the `IOSurface` pool synchronously on the Render Thread whenever canvas resolution changes (e.g., switching between 1080p, 1440p, 4K, or "Match Display" mode), holding a lightweight generation counter so sinks ignore stale frames.

---

### 5.2 Audio Input Pipeline

#### 5.2.1 Canonical Audio Format & Lock-Free Buffer
- All audio sources normalize output to **Interleaved Float32 Stereo (`2 channels`)** at the source sample rate (preferring `48,000 Hz` or `44,100 Hz`; `libprojectM` v4 performs internal FFT/beat analysis cleanly on 44.1/48 kHz PCM frames).
- **Lock-Free SPSC Ring Buffer (`LockFreeAudioRingBuffer`):**
  - Capacity: `16,384` stereo frames (~340 ms at 48 kHz), power-of-two size for bitmask wraparound.
  - Uses Swift 6's built-in `Synchronization` module (`Atomic<UInt64>` read/write cursors with `.acquiring` / `.releasing` ordering) with zero external SwiftPM dependencies.
  - Overflow policy: drop oldest unread frames (visualizer always favors lowest latency over buffered backlog).

#### 5.2.2 Source 1: Core Audio Process Tap (`ProcessTapSource`, macOS 14.2+)
- **System-Wide Mode:** `CATapDescription(stereoGlobalTapButExcludeProcesses: [selfAudioObjectID])` — captures all macOS output audio while automatically excluding AcidScope itself.
- **Per-Application Mode:** Enumerate active audio processes via `kAudioHardwarePropertyProcessObjectList`, resolve PIDs via `kAudioProcessPropertyPID` and `NSRunningApplication(processIdentifier:)` (app name, bundle ID, icon), and construct `CATapDescription(stereoMixdownOfProcesses: [targetObjectID])`.
- **Tap Activation Sequence:**
  1. `AudioHardwareCreateProcessTap(tapDescription, &tapID)`
  2. Read tap UUID (`kAudioTapPropertyUID`)
  3. Create private HAL Aggregate Device (`AudioHardwareCreateAggregateDevice`) with `kAudioAggregateDeviceIsPrivateKey = true`, `kAudioAggregateDeviceTapListKey = [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]]`, `kAudioAggregateDeviceTapAutoStartKey = true`.
  4. Attach `AudioDeviceCreateIOProcIDWithBlock` and call `AudioDeviceStart`.
  5. On stop/switch: `AudioDeviceStop` → `AudioDeviceDestroyIOProcID` → `AudioHardwareDestroyAggregateDevice` → `AudioHardwareDestroyProcessTap`.
- **Silent Permission-Denial Guard:** Because `AudioHardwareCreateProcessTap` can return `noErr` while streaming all-zero buffers if System Audio Recording permission was denied, `ProcessTapSource` tracks consecutive zero-energy buffers (>2 seconds while macOS system output is active) and surfaces a non-blocking banner + API status flag (`permissionStatus: .deniedOrSilent`) with a one-click button opening *System Settings → Privacy & Security → Screen & System Audio Recording*.

#### 5.2.3 Source 2: Core Audio Input Device (`CoreAudioInputSource`)
- Enumerate all input-capable devices via `kAudioHardwarePropertyDevices` (filtering for `kAudioDevicePropertyStreamConfiguration` input channels > 0).
- Subscribe to `kAudioHardwarePropertyDevices` listener for live hot-plug updates (USB interfaces, AirPods, BlackHole).
- Capture via `AVAudioEngine` input node or direct AUHAL `AudioUnit` with selectable stereo channel pair (e.g., `Ch 1-2`, `Ch 3-4` for multi-channel audio interfaces).

#### 5.2.4 Source 3: NDI Audio Receive (`NDIAudioReceiveSource`)
- Background `NDIDiscoveryService` maintains a single `NDIlib_find_instance_t` (`show_local_sources = true`, optional extra IPs / NDI Access Manager groups) and updates `discoveredNDISources: [NDISourceDescriptor]` every 2 seconds (pushing `audio.sources_changed` over WebSocket on diff).
- When the user selects an NDI source:
  - Create `NDIlib_recv_create_v3` with `bandwidth = NDIlib_recv_bandwidth_audio_only` and `allow_video_fields = false`. This ensures **only audio packets traverse the LAN**, avoiding wasted video decode CPU/bandwidth even if the remote NDI sender transmits 4K video alongside audio.
  - Dedicated receiver thread calls `NDIlib_recv_capture_v3(..., timeout_in_ms: 100)` in a loop, extracts `NDIlib_audio_frame_v3_t` (32-bit float planar channels), interleaves Ch 0 & Ch 1 (or folds mono to stereo), pushes into `LockFreeAudioRingBuffer`, and immediately calls `NDIlib_recv_free_audio_v3`.
  - Handles remote source disconnect/reconnect cleanly and publishes NDI connection telemetry (`connected`, `reconnecting`, `sampleRate`, `channels`).

#### 5.2.5 Conditioning & Metering (`AudioRouter`)
- Runs on Render Thread when draining PCM before feeding `projectm_pcm_add_float`:
  - **Input Gain:** `-24 dB` to `+24 dB` linear scalar.
  - **Optional Auto-Gain Control (AGC):** Soft envelope follower targeting `-12 dBFS` RMS so quiet ambient tracks still produce vibrant MilkDrop motion without clipping loud tracks.
  - **3-Band Sensitivity Filters:** Independent Bass / Mid / Treble sensitivity scalars (`0.0×` to `3.0×`, default `1.0×`) via a lightweight 1-pole stereo crossover shaping visualizer reactivity and band meters (while NDI audio passthrough receives clean pre-filter PCM, respecting Mute).
  - **Mute / Silence Freeze:** Optional mute toggle (sends zeros to projectM and NDI passthrough) + silence detector flag.
  - **Live Telemetry:** Computes L/R RMS, Peak, and simple 3-band energy (Bass / Mid / Treble), throttled to 15 Hz for SwiftUI meters and opt-in WebSocket subscribers.

---

### 5.3 Video Output Pipeline (Local Display + NDI Video Send)

#### 5.3.1 Output Scheduling & Headless Modes
AcidScope decouples **rendering** from **window visibility**:

| Mode | Local Window | NDI Send | Render Loop Active? | Frame Pacer |
| :--- | :--- | :--- | :--- | :--- |
| **Local Only** | Open (Windowed / Fullscreen) | Off | Yes | `CVDisplayLink` / `MTKView` vsync |
| **Headless NDI-Only** | Closed / Hidden (Menu Bar active) | On | Yes (unless `pauseWhenNoReceivers` & 0 receivers) | High-precision `DispatchSourceTimer` locked to NDI target FPS (e.g., `1/60s`) |
| **Simultaneous Local + NDI** | Open | On | Yes | Single render pass paced by target FPS; Local `MTKView` displays latest `IOSurface`, NDI grabs frames at NDI FPS (dropping/decimating cleanly if Local is 120 Hz and NDI is 60 Hz) |
| **Idle** | Closed | Off | **Paused** (0% GPU) | None |

#### 5.3.2 Local Display Sink (`MetalDisplayRenderer`)
- Uses `MTKView` (`framebufferOnly = true`, `preferredFramesPerSecond` configurable 30/60/120).
- Renders a textured full-screen triangle/quad reading the latest `IOSurface`-backed `MTLTexture` with Y-flip and configurable scaling mode (`aspectFill`, `aspectFit`, `stretch`).
- **Fullscreen Support:**
  - Supports both native macOS Fullscreen Space AND **Borderless Display Fullscreen** (targets a specific `NSScreen` by persistent display UUID without hijacking other displays or triggering macOS Spaces animations — ideal for secondary TVs/projectors!).
  - Auto-hides mouse cursor after 2.5 seconds of inactivity in fullscreen.
  - Prevents display sleep while visualizing via `IOPMAssertionCreateWithName(kIOPMAssertionTypeNoDisplaySleep)`.
- **90s MilkDrop HUD Overlay:**
  - Crisp retro pixel/monospace HUD toast showing preset name, author, audio source, and optional FPS/NDI badge.
  - Configurable duration (e.g., show for 4 seconds on preset change, always on, or always off) and optional burn-in onto NDI output.

#### 5.3.3 NDI Video Send Sink (`NDIVideoSendSink`)
- **Zero-Copy GPU Format Conversion:**
  - NDI's highest-efficiency standard format is **UYVY 4:2:2 (`NDIlib_FourCC_video_type_UYVY`)**, cutting LAN bandwidth by 50% vs BGRA (`~125 Mbps` vs `~250 Mbps` at 1080p60) with Rec.709 color accuracy.
  - A tiny Metal compute shader (`bgraToUYVYKernel`) reads pairs of adjacent pixels from the `IOSurface` `MTLTexture` (with vertical Y-flip), converts RGB→YCbCr (BT.709), and writes packed `UYVY` bytes directly into a double-buffered `MTLBuffer(options: .storageModeShared)`.
  - Also supports optional `BGRA` mode (`NDIlib_FourCC_video_type_BGRA`) if a downstream receiver requires full 4:4:4 chroma.
- **Async Submission:**
  - Uses `NDIlib_send_send_video_async_v2(sendInstance, &videoFrame)` alternating between Buffer A and Buffer B so NDI encodes/transmits Buffer A on its internal worker threads while Metal renders/converts into Buffer B.
  - **Important NDI Async Rule:** Never overwrite Buffer A until the next `NDIlib_send_send_video_async_v2` call with Buffer B has returned (or call `NDIlib_send_send_video_async_v2(sendInstance, nil)` before tearing down/re-allocating buffers on resolution change!).
- **Optional Audio Passthrough:**
  - When `includeAudio == true`, submits matching stereo Float32 planar audio chunks via `NDIlib_send_send_audio_v3` so downstream NDI monitors/OBS receive synchronized A/V.
- **Configuration Options:**
  - `streamName` (default `"AcidScope"`), `groups` (optional NDI group string), `resolution` (`1280x720`, `1920x1080`, `2560x1440`, `3840x2160`, or match canvas), `fps` (`30`, `59.94`, `60`), `pixelFormat` (`uyvy` | `bgra`), `includeAudio` (`Bool`), `pauseWhenNoReceivers` (`Bool`, polls `NDIlib_send_get_no_connections(inst, 0)`).

#### 5.3.4 Snapshot Thumbnail Pipeline (for iOS & Widgets)
- A lightweight Metal blit/scale pass downscales the active `IOSurface` texture on demand (max 2 Hz, cached) to `480x270` JPEG (`CGImage` / `ImageIO`) for `GET /api/v1/snapshot.jpg` and WidgetKit shared App Group preview.

---

### 5.4 Preset Library & Playlist Engine

- **Bundled Starter Pack:** Ships with 15 curated, self-contained, MIT-licensed `.milk` starter presets (classic geometric, tunnel, plasma, oscilloscope, and shader-rich presets) inside `ThirdParty/Presets/`, copied to `Resources/Presets/` (matching Phase 0's `10–20` target; expandable in later releases).
- **User Directories:** Add any number of local folders containing `.milk` files (recursive scan + live filesystem watcher).
- **Preset Identification & Metadata:**
  - Stable ID: SHA-256 prefix (16 hex chars) of canonical relative path + file size so favorites, tags, and playlists remain stable across restarts.
  - REST/CLI Slug (`AcidScopeSlug`): Every `PresetInfo` and `PresetPlaylist` also carries a deterministic, unique lowercase ASCII `slug` (`^[a-z0-9]+(?:-[a-z0-9]+)*$`) derived from its display name (transliterating diacritics, dropping apostrophes, and collapsing spaces, emojis, and punctuation into `-` with numeric disambiguation `-2`, `-3`, … on collisions and fallback IDs for symbol-only names). `PresetManager` resolves presets and playlists by either canonical ID or slug.
  - Parses standard MilkDrop filename convention (`Author - Preset Name.milk`) into `author`, `title`, `folder`, and initial `tags` extracted from bracketed `[tag]` / `[tag1, tag2]` and `#tag` tokens (only stripping tokens from `title` when non-empty text remains).
- **Tags:**
  - User-editable normalized tags (trimmed, leading `#` stripped, internal whitespace collapsed, lowercased, deduplicated, sorted alphabetically).
  - Supports setting, adding, removing (explicitly persisted even when empty so removing filename-parsed tags sticks across rescans), renaming, and deleting tags across the library, plus multi-tag filtering and search matching.
- **Custom Playlists & Active Playback Scoping:**
  - Ordered, deduplicated collections (`PresetPlaylist`) with create, rename, duplicate, delete, add/remove, set, and reorder (`IndexSet` move) operations via `PlaylistController`.
  - Setting an active playlist scopes `next()`, `previous()`, shuffled `next()`, and `random()` strictly to the playable (indexed, non-quarantined) presets in that playlist, preserving custom order and wrapping cleanly. Deleting the active playlist clears `activePlaylistId` back to All Presets.
- **Quarantine / Resilience:**
  - If `libprojectM` triggers `preset_switch_failed` on a corrupt `.milk` file or incompatible shader, `PresetManager` marks it `quarantined = true` (with error reason), logs it, and immediately advances to the next valid preset without freezing playback.
- **Persistence:** Lightweight JSON store (`~/Library/Application Support/AcidScope/preset-library.json`, ISO-8601 dates via `AcidScopeJSONCodec`, with backward-compatible `decodeIfPresent` defaults) storing user folders, favorites, quarantined preset records, per-preset tags (`tagsByPresetId`), custom playlists, and `activePlaylistId` (plus synced summary in App Group for widgets).

---

### 5.5 Remote Control API, Discovery & Security

#### 5.5.1 Embedded Server Technology
- **Framework:** **Hummingbird 2** (`hummingbird-project/hummingbird` + `hummingbird-websocket`) running natively on SwiftNIO + Swift Concurrency inside the macOS app process.
  - *Why Hummingbird 2 over Vapor:* Smaller dependency footprint, first-class Swift 6 structured concurrency, native WebSocket upgrade support, trivial lifecycle start/stop inside a macOS GUI app.
- **Default Binding:** `0.0.0.0:8765` (configurable port; toggleable to `127.0.0.1` localhost-only mode).

#### 5.5.2 Bonjour / mDNS Discovery
- Advertise via `NetService` / `NWListener` Bonjour service:
  - **Service Type:** `_acidscope._tcp`
  - **Service Name:** Host display name (e.g., `Studio Mac — AcidScope`)
  - **TXT Record:**
    - `ver=1` (API schema version)
    - `id=<persistent-uuid>` (unique Mac instance ID)
    - `ws=/api/v1/ws`
    - `auth=bearer`

#### 5.5.3 Authentication & Pairing Flow
1. **Unauthenticated Endpoint:** Only `GET /api/v1/health` and `POST /api/v1/auth/pair` are accessible without a token.
2. **Pairing Flow (for iOS App & Remote LAN CLI):**
   - User clicks **"Pair New Device"** in AcidScope macOS UI (or views QR code).
   - Server generates a cryptographically random 6-digit PIN valid for 120 seconds (max 5 failed attempts before lockout/regeneration) and renders a QR code encoding:
     `acidscope://pair?id=<uuid>&host=<ip>&port=8765&pin=482910`
   - Client sends `POST /api/v1/auth/pair` with `{ "pin": "482910", "clientName": "Alex's iPhone", "clientType": "ios" | "cli" }`.
   - Server returns `{ "clientId": "...", "token": "<32-byte-base64url>", "serverId": "...", "serverName": "..." }`.
   - Server stores only the **SHA-256 hash** of the token alongside `clientId`, `clientName`, `clientType`, `createdAt`, `lastSeenAt`.
   - User can revoke any paired client individually at any time from macOS Preferences.
3. **Localhost Auto-Auth (for same-Mac CLI & WidgetKit):**
   - On startup, the host app generates a dedicated `localToken` stored in the App Group container (`widget-auth.json`, `0600` permissions) and, in Non-Sandboxed mode, mirrored to `~/.config/acidscope/local.token` (`0600`).
   - Local CLI and WidgetKit automatically present `Authorization: Bearer <localToken>` when connecting to `127.0.0.1`, eliminating manual pairing on the same machine while still keeping full token authentication active.

#### 5.5.4 REST API Contract (`/api/v1`)

All JSON payloads use `camelCase`, ISO-8601 timestamps, and standard HTTP status codes (`200`, `201`, `204`, `400`, `401`, `404`, `409`, `429`).

| Method | Endpoint | Description | Request / Query Summary |
| :--- | :--- | :--- | :--- |
| `GET` | `/api/v1/health` | Unauthenticated liveness & server metadata | Returns `{ serverId, serverName, version, apiVersion, authRequired }` |
| `POST` | `/api/v1/auth/pair` | Exchange active 6-digit PIN for Bearer token | `{ pin, clientName, clientType }` → `{ clientId, token, serverId, serverName }` |
| `GET` | `/api/v1/auth/clients` | List paired remote clients | Returns `[ClientInfo]` |
| `DELETE` | `/api/v1/auth/clients/{id}` | Revoke a paired client's token | `204 No Content` |
| `GET` | `/api/v1/state` | Complete canonical state snapshot | Returns `AppStateSnapshot` (playback, preset, audio, local video, NDI video, telemetry) |
| `GET` | `/api/v1/presets` | List/search presets | Query: `?q=`, `?folder=`, `?favoritesOnly=true`, `?tag=`, `?playlistId=`, `?limit=50`, `?offset=0` |
| `POST` | `/api/v1/presets/select` | Load specific preset | `{ presetId, transition: "soft" \| "hard" }` |
| `POST` | `/api/v1/presets/next` | Advance to next preset | `{ transition?: "soft" \| "hard" }` |
| `POST` | `/api/v1/presets/previous` | Return to previous preset in history | `{ transition?: "soft" \| "hard" }` |
| `POST` | `/api/v1/presets/random` | Jump to random preset | `{ favoritesOnly?: Bool, playlistId?: String, tag?: String, transition?: "soft" \| "hard" }` |
| `PATCH` | `/api/v1/presets/{id}` | Update preset metadata | `{ isFavorite?: Bool, isQuarantined?: Bool, tags?: [String] }` |
| `POST` | `/api/v1/presets/rescan` | Trigger library folder rescan | Returns `{ totalCount, addedCount }` |
| `GET` | `/api/v1/playlists` | List custom playlists | Returns `[PresetPlaylist]` |
| `POST` | `/api/v1/playlists` | Create a playlist | `{ name, presetIds? }` → `PresetPlaylist` |
| `PATCH` | `/api/v1/playlists/{id}` | Rename or replace playlist items | `{ name?, presetIds? }` → `PresetPlaylist` |
| `DELETE` | `/api/v1/playlists/{id}` | Delete a playlist | `204 No Content` |
| `PUT` | `/api/v1/playlists/active` | Activate/clear playback playlist | `{ playlistId: String \| null }` → `AppStateSnapshot` |
| `GET` | `/api/v1/tags` | List tags with preset counts | Returns `[{ tag, count }]` |
| `PATCH` | `/api/v1/playback` | Modify visualizer playback settings | `{ isPaused?, isPresetLocked?, isShuffled?, presetDurationSec?, softCutDurationSec?, beatSensitivity?, hardCutEnabled?, meshWidth?, meshHeight? }` |
| `GET` | `/api/v1/audio/sources` | Enumerate all available audio sources | Returns `{ systemTapAvailable, permissionStatus, runningApps: [...], inputDevices: [...], ndiSources: [...] }` |
| `PUT` | `/api/v1/audio/source` | Switch active audio source | `{ type: "systemTap" \| "appTap" \| "inputDevice" \| "ndi", identifier?: String, channelOffset?: Int }` |
| `PATCH` | `/api/v1/audio/settings` | Adjust audio conditioning | `{ gainDb?, agcEnabled?, isMuted?, bassSensitivity?, midSensitivity?, trebleSensitivity? }` |
| `GET` | `/api/v1/video/displays` | List connected macOS screens | Returns `[{ displayId, name, width, height, scaleFactor, isMain }]` |
| `PATCH` | `/api/v1/video/local` | Control local visualizer window | `{ enabled?, mode?: "windowed" \| "fullscreen" \| "borderlessFullscreen", displayId?, hudMode?: "auto" \| "always" \| "off", fps? }` |
| `PATCH` | `/api/v1/video/ndi` | Control NDI video output | `{ enabled?, streamName?, groups?, width?, height?, fps?, pixelFormat?: "uyvy" \| "bgra", includeAudio?, hudBurnIn?, pauseWhenNoReceivers? }` |
| `GET` | `/api/v1/snapshot.jpg` | Live downscaled JPEG preview of output | Query: `?width=480&quality=75` → `image/jpeg` |

#### 5.5.5 WebSocket Protocol (`/api/v1/ws`)
- Auth via `Authorization: Bearer <token>` header (or `?token=<token>` fallback if needed, preferring header).
- Upon connect, server immediately pushes `state.snapshot`.
- **Server → Client Events:**
  - `state.snapshot` — full `AppStateSnapshot`
  - `preset.changed` — `{ currentPreset, historyIndex, transition }`
  - `playlists.updated` — `[PresetPlaylist]`
  - `playback.updated` — updated `PlaybackState`
  - `audio.updated` — active audio source & settings
  - `audio.sources_changed` — updated list of running apps / devices / NDI sources
  - `audio.levels` — `{ rmsL, rmsR, peakL, peakR, bass, mid, treble, isSilent }` *(opt-in via client subscribe, 15 Hz)*
  - `video.updated` — local display + NDI send state & receiver count
  - `metrics.updated` — `{ renderFps, gpuFrameMs, ndiReceiverCount, droppedFrames }` *(1 Hz)*
- **Client → Server Messages:**
  - `{ "type": "subscribe", "channels": ["state", "audio.levels", "metrics"] }`
  - `{ "type": "ping", "ts": 1734738000 }`

---

### 5.6 Native macOS Application UI (`AcidScopeMac`)

- **Color Schemes & Appearance:**
  - **Three Themes (`Settings` tab & Menu Bar):** **Jazz** (default 90s retro aesthetic), **Outrun** (80s synthwave palette), and **Native macOS** (adaptive macOS controls for studio/broadcast environments), each paired with **Dark**, **Light**, or **System** appearance. Crisp LCD-style preset ticker, retro segmented VU meter bars, and tactile transport buttons.
- **Window Architecture:**
  1. **Control Window:** Live mini-preview (renders directly from the same `IOSurface` `MTLTexture` — zero extra GPU render!), transport bar (Prev / Play-Pause / Lock / Shuffle / Random / Next / Favorite), live L/R VU meters, and 5 sidebar tabs:
     - *Presets* (instant search, playlists, tags, favorites filter, folders, double-click to soft-cut, option-click to hard-cut)
     - *Inputs* (Audio Filters with Gain / AGC / Mute / Bass-Mid-Treble sensitivity sliders + unified tabbed picker for System Audio, Running Apps, Input Devices, and NDI Audio Sources)
     - *Outputs* (unified tabbed picker for Local Display + Fullscreen/Borderless controls and NDI Output with live receiver count & bandwidth estimate, plus collapsible Engine Tuning)
     - *Network* (NDI Network status, live discovered LAN source count, NDI Discovery Settings for Groups & Extra IPs, and Remote Control API status / Phase 4 QR Code + 6-digit PIN pairing)
     - *Settings* (Color Scheme theme cards and Dark / Light / System appearance picker)
  2. **Visualizer Window:** Independent borderless/fullscreen-capable window hosting `MTKView` + Retro HUD. Full keyboard controls: `Space` (lock preset), `Right/Left` (next/prev), `R` (random), `F` (fullscreen), `H` (cycle HUD), `L` (favorite), `M` (mute), `P` (pause/resume), `N` (toggle NDI send, Phase 3), `Esc` (exit fullscreen).
  3. **Menu Bar Extra (`MenuBarExtra`):** Persistent minimal static template waveform icon (`MenuBarStatusIcon`) whose dropdown displays live status (idle / control preview / local / NDI standby or active + receiver count), current preset & active playlist, quick transport controls, audio source switcher, color scheme menu, "Show Controls / Show Visualizer", and NDI Output toggle. Enables true **headless NDI-only operation** when all windows are closed.

---

### 5.7 Command-Line Interface (`acidscope`)

Built with Swift `swift-argument-parser` + `AcidScopeProtocol`:

```text
acidscope discover                              # Lists AcidScope instances on LAN via Bonjour
acidscope pair [--host <ip:port>] [--pin <pin>] # Pairs and saves profile to ~/.config/acidscope/config.json
acidscope status [--json]                       # Prints playback, preset, audio, local & NDI video status

acidscope preset list [--search <q>] [--fav] [--json]
acidscope preset next [--hard]
acidscope preset prev [--hard]
acidscope preset random [--fav] [--hard]
acidscope preset select <id-or-name> [--hard]
acidscope preset lock | unlock | fav | unfav

acidscope audio list [--json]                   # Shows system tap, running apps, devices, NDI sources
acidscope audio use system
acidscope audio use app <bundle-id-or-name>
acidscope audio use device <name-or-uid>
acidscope audio use ndi <source-name>
acidscope audio gain <dB> | agc <on|off> | mute | unmute

acidscope video local <on|off> [--fullscreen | --borderless | --windowed] [--display <id>]
acidscope video ndi <on|off> [--name <str>] [--res 1920x1080] [--fps 60] [--format uyvy|bgra] [--audio on|off]

acidscope watch [--levels] [--json]             # Streams live WebSocket events to stdout
acidscope snapshot -o preview.jpg               # Saves current visual frame thumbnail
```

- **Global flags:** `--host <url>`, `--profile <name>`, `--token <bearer>`, `--json` (for automation, Stream Deck, Alfred/Raycast, Shortcuts).
- **Zero-config local use:** Defaults to `http://127.0.0.1:8765` with auto-loaded `~/.config/acidscope/local.token` when no `--host` or `--profile` is passed.
- **Homebrew & Bundle Distribution:**
  - Installing the desktop app via Homebrew Cask (`brew install --cask <owner>/acidscope/acidscope`) automatically links `AcidScope.app/Contents/MacOS/acidscope` onto `$PATH` along with `zsh`/`bash`/`fish` shell completions.
  - Installing standalone via Homebrew Formula (`brew install <owner>/acidscope/acidscope-cli`) installs only the lightweight `acidscope` binary + completions (zero GUI, `libprojectM`, or NDI dependencies) for remote LAN control and headless machines.
- **Cross-Platform Architecture (macOS, Linux & Windows):**
  - **Networking & WebSockets:** `AcidScopeProtocol` uses `#if canImport(FoundationNetworking) import FoundationNetworking #endif` for REST requests on Linux/Windows and guards `URLSessionWebSocketTask` behind `#if canImport(Darwin)`. `acidscope watch` uses a platform-neutral WebSocket client abstraction (native `URLSessionWebSocketTask` on Darwin; SwiftNIO WebSocket client on Linux and Windows).
  - **LAN Discovery (`acidscope discover`):** Uses `NWBrowser` on macOS and a zero-daemon pure-Swift mDNS UDP multicast querier (`224.0.0.251:5353`, PTR/SRV/TXT/A for `_acidscope._tcp`) on Linux and Windows, always allowing explicit `--host <ip:port>` fallback.
  - **Config Paths & Completions:** Uses `$XDG_CONFIG_HOME/acidscope/config.json` (default `~/.config/acidscope/config.json`) on macOS/Linux and `%APPDATA%\AcidScope\config.json` on Windows. Generates `zsh`/`bash`/`fish` completions on macOS/Linux and PowerShell completions on Windows.

---

### 5.8 macOS Desktop Widgets (`AcidScopeMacWidget`)

- **Always Sandboxed** (`com.apple.security.app-sandbox = true`, `com.apple.security.network.client = true`, shared App Group).
- **Widget Families (macOS 14+ Interactive Widgets):**
  - **Small (`systemSmall`):** Live frame thumbnail backdrop (dimmed) + current preset title + audio/NDI status dot + 2 interactive `AppIntent` buttons (`Lock`, `Next`).
  - **Medium (`systemMedium`):** Thumbnail + Preset name & author + active Audio Source & NDI receiver count + 4 interactive buttons (`Prev`, `Lock`, `Next`, `NDI On/Off`).
  - **Large (`systemLarge`):** Everything in Medium + 4 pinned Favorite Preset quick-launch buttons + Audio Source quick toggle.
- **State Sync & Action Execution:**
  - **Read path (instant, zero network):** Whenever `AppState` changes preset, lock state, audio source, or NDI status, `AppGroupBridge` atomically writes `widget-state.json` and a downscaled `widget-thumb.jpg` into the shared App Group container and calls `WidgetCenter.shared.reloadAllTimelines()` (debounced to respect WidgetKit's daily reload budget, ~max once per 5–10s during rapid skipping).
  - **Write path (`AppIntent.perform()`):** Interactive buttons read `localToken` + port from the shared App Group and fire a fast HTTP `POST`/`PATCH` to `http://127.0.0.1:<port>/api/v1/...` (timeout 1.5s). If the API server is disabled by user preference, `AppIntent` falls back to writing a timestamped command file into the App Group watched by the host app via `DispatchSource`.

---

### 5.9 iOS Companion App (`AcidScopeiOS`)

- **Target:** iOS 17+, native SwiftUI, sharing `AcidScopeProtocol` (100% type-safe parity with macOS API).
- **Discovery & Pairing:**
  - `NWBrowser` scans `_acidscope._tcp` on LAN and displays discovered Macs with live online indicators.
  - Tap a Mac → enter 6-digit PIN or tap **"Scan QR Code"** (camera scans QR displayed on Mac) → Bearer token stored in iOS **Keychain**.
  - Supports manual `host:port` entry (works over Tailscale/VPN too!) and switching between multiple paired Macs.
- **Core Screens:**
  1. **Remote Deck (Primary Tab):** Large touch-friendly visualizer preview (throttled `/api/v1/snapshot.jpg` at 1–2 fps, toggleable to save battery), preset title/author, live WebSocket VU meters, big transport controls (`Prev`, `Lock`, `Random`, `Next`, `Favorite`), quick sliders for Beat Sensitivity & Preset Duration.
  2. **Presets Tab:** Instant search, Favorites filter, folder grouping, tap for soft-cut, long-press for hard-cut or favorite.
  3. **Sources & Outputs Tab:** Live list of Mac's System Audio, Running Apps, Audio Input Devices, and Discovered NDI Audio Sources; toggles for Local Display (Windowed/Fullscreen + Display picker) and NDI Output (On/Off, receiver badge, resolution/FPS).
  4. **Hosts & Settings Tab:** Paired Macs, reconnect status, haptic feedback toggle, preview refresh rate.

---

## 6. Dependencies, Licensing & Environment Setup

### 6.1 External Dependencies & Licensing Notes

| Dependency | Version / Source | License | Integration & Compliance Notes |
| :--- | :--- | :--- | :--- |
| **libprojectM** | v4.1+ (`projectM-visualizer/projectm`) | **LGPL-2.1** | Built via CMake into XCFramework. For public binary distribution under LGPL-2.1, prefer **dynamic linking** (`libprojectM.dylib` in `Contents/Frameworks/`) or provide relinkable object files + LGPL license notice. *(Dynamic linking in `Contents/Frameworks/` is recommended and clean!)* |
| **NDI SDK for Apple** | v6 (`ndi.video`) | Proprietary Royalty-Free SDK License | Bundle & re-sign `libndi.dylib` inside `Contents/Frameworks/` with `@rpath` install name. Include required trademark attribution ("NDI® is a registered trademark of Vizrt NDI AB") in About window & README. |
| **Starter `.milk` Presets** | Curated subset (e.g., `projectm-presets` / MIT-licensed packs) | MIT / Permissive | Audit license headers before bundling; users can point AcidScope at any local MilkDrop preset archive. |
| **Hummingbird 2** | SwiftPM `2.x` | Apache-2.0 | Embedded HTTP/1.1 + WebSocket server. |
| **Swift Argument Parser** | SwiftPM `1.5+` | Apache-2.0 | Powers `acidscope` CLI. |
| **Swift Synchronization** | Built-in Swift 6 stdlib (`Synchronization`) | Apache-2.0 | Lock-free `Atomic` / `Mutex` primitives for the SPSC ring buffer and thread-safe state (replaces external `swift-atomics`). |
| **XcodeGen** | Homebrew (`xcodegen`) | MIT | Generates `.xcodeproj` from `project.yml`. |
| **Sparkle 2** | SwiftPM (`sparkle-project/Sparkle`, `2.x`) | MIT | In-app auto-updater for Profile A (non-sandboxed direct macOS builds) with EdDSA-signed appcast updates. Excluded from Profile B (Mac App Store). |

### 6.2 Developer Machine Prerequisites (macOS 15 Apple Silicon)

Before Phase 0 executes, verify:
1. **Xcode active path:** `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` and accept license (`sudo xcodebuild -license accept`).
2. **Build tools:** `brew install cmake ninja pkg-config xcodegen`
3. **NDI SDK for Apple:** Install NDI 6 SDK for Apple (installs headers and `libndi.dylib` to `/Library/NDI SDK for Apple/`; alternatively `Scripts/stage-ndi-sdk.sh` can locate it via `NDI_SDK_DIR` env var).

### 6.3 Distribution, Homebrew & Cross-Platform CLI Packaging

AcidScope supports native distribution on macOS (Homebrew Cask), macOS/Linux (Homebrew/Linuxbrew Formula), and Windows (release archive / Scoop):

1. **Desktop App + Bundled CLI (Homebrew Cask — macOS)**
   ```bash
   brew tap <owner>/acidscope
   brew install --cask acidscope
   ```
   - Installs signed & notarized `AcidScope.app` into `/Applications/` (`depends_on macos: ">= :sequoia"`).
   - Links the bundled CLI binary onto `$PATH` via `binary "#{appdir}/AcidScope.app/Contents/MacOS/acidscope"`.
   - Installs pre-generated `zsh`/`bash`/`fish` shell completions from `Contents/Resources/Completions/`.
   - Declares `zap trash:` for full clean uninstall (`~/Library/Application Support/AcidScope`, `~/Library/Preferences/com.acidscope.mac.plist`, `~/.config/acidscope`).

2. **Standalone CLI Only (Homebrew / Linuxbrew Formula — macOS & Linux)**
   ```bash
   brew install <owner>/acidscope/acidscope-cli
   ```
   - Installs only the lightweight `acidscope` executable and shell completions — zero GUI, `libprojectM`, or NDI dependencies — ideal for remote LAN control, SSH, and headless machines.
   - Uses `on_macos` / `on_linux` (`on_arm` / `on_intel`) blocks backed by prebuilt macOS and static Linux (`x86_64`, `arm64`) release tarballs, with `swift build -c release` source-build fallback inside `Apps/AcidScopeCLI`.
   - Declares conflict/guidance with the Cask's `acidscope` binary symlink so users avoid collisions on `/opt/homebrew/bin/acidscope`.

3. **Windows CLI Distribution (`acidscope.exe`)**
   - Publishes `acidscope-cli-<version>-windows-x86_64.zip` (and `arm64` when available) via GitHub Releases containing `acidscope.exe`, bundled Swift runtime DLLs (or `--static-swift-stdlib`), and PowerShell completions.
   - Optional Scoop manifest at `Packaging/Scoop/acidscope-cli.json` (and straightforward Winget manifest path) for package-managed installs on Windows.

4. **Release Automation**
   - `.github/workflows/release-cli.yml` builds, tests, and publishes macOS, Linux (`x86_64`/`arm64`), and Windows (`x86_64`) CLI archives on release tags.
   - `Scripts/package-dmg.sh` produces the notarized DMG (containing `AcidScope.app` with bundled `Contents/MacOS/acidscope` + `Contents/Resources/Completions/`) and the macOS standalone `acidscope-cli-<version>-macos.tar.gz` archive.
   - `Scripts/release-homebrew.sh` updates version strings and SHA-256 checksums in `Packaging/Homebrew/Casks/acidscope.rb` and `Packaging/Homebrew/Formula/acidscope-cli.rb`, runs `brew style` / `brew audit`, and optionally pushes or opens a PR against `homebrew-acidscope`.

### 6.4 Versioning & Build Numbering

AcidScope separates user-facing release versions from monotonic build numbers and source commit traceability across all Apple targets (`AcidScopeMac`, `AcidScopeMacWidget`, `AcidScopeiOS`):

- **Marketing Version (`CFBundleShortVersionString`):** Declared centrally via `MARKETING_VERSION` in `project.yml` and referenced as `$(MARKETING_VERSION)` in every target's `Info.plist`. Bumped only on intentional releases using 1–3 dot-separated non-negative integers compatible with Sparkle 2 and App Store Connect.
- **Build Number (`CFBundleVersion`):** Uses the zero-state UTC date + seconds-since-midnight format **`YYYYMMDD.<seconds-since-midnight-UTC>`** (e.g., `20261222.1174`, range `YYYYMMDD.0`–`YYYYMMDD.86399`), computed by `Scripts/build-version.sh` in a single atomic `date -u` call with base-10 arithmetic (`10#`).
  - Strictly monotonic across multiple builds per day (1-second resolution).
  - No leading zeros in either component (avoids App Store Connect normalization/rejection of values like `0905`).
  - At most 14 characters (comfortably within Apple's 18-character and 32-bit integer limits).
  - Zero external state—works identically on developer machines and CI without persistent counters or tags—and is compatible with Sparkle 2, TestFlight, and the Mac App Store.
- **Git Traceability (`GitCommitSHA`):** Stamped separately into a custom `GitCommitSHA` key in the built `Info.plist` (`<short-sha>`, or `<short-sha>-dirty` when tracked files have uncommitted changes, via `Scripts/build-version.sh --git-sha`) so `CFBundleVersion` remains strictly numeric. Displayed in the **About AcidScope** panel (`Apps/AcidScopeMac/AcidScopeMacApp.swift`) alongside the marketing version and build number (e.g., `Version 1.0 (20261222.1174 • 91e7996)`).
- **Synchronization & Clean Working Tree:**
  - Committed `Apps/*/Resources/Info.plist` files retain `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` (`1`); only built bundle plists under `${TARGET_BUILD_DIR}` are stamped before `CodeSign`.
  - Scheme `preActions` (`Prepare Build Version`) run `Scripts/stamp-build-version.sh --prepare "${OBJROOT}/acidscope-build-version.txt"` once per build, and `postActions` (`Cleanup Build Version`) delete the stamp file afterward.
  - All three targets run `Stamp Build Version` (`basedOnDependencyAnalysis: false`) in `postBuildScripts`, ensuring `AcidScopeMac.app` and the embedded `AcidScopeMacWidget.appex` always share the exact same `CFBundleVersion` and pass `codesign --verify --deep --strict`.
- **Override Precedence (`Scripts/stamp-build-version.sh`):**
  1. `ACIDSCOPE_BUILD_VERSION` environment variable (if non-empty).
  2. Explicit `xcodebuild CURRENT_PROJECT_VERSION=<value>` override (when non-empty and `!= "1"`).
  3. Shared scheme stamp file `${OBJROOT}/acidscope-build-version.txt` (if present and non-empty).
  4. Fallback for direct `-target` builds without scheme pre-actions: adopt today's UTC-dated `CFBundleVersion` from the embedded `AcidScopeMacWidget.appex` if already stamped, otherwise generate a fresh `YYYYMMDD.<secs>` value.

---

## 7. Phased Implementation Plan for Neon Orchestrator

Each phase is scoped to be **independently buildable, testable, and verifiable** in 1–2 Neon Orchestrator sessions, with explicit parallelizable workstreams for subagents. Larger phases (Phases 3, 4, 5, and 7) are split into smaller vertical-slice branches so each PR remains reviewable, fast to verify, and safe to merge into `main`.

### 7.0 Branching Strategy & Vertical-Slice Delivery

AcidScope uses a **trunk-based workflow with short-lived branches off `main`** (no long-lived `develop` branch). **`main` must always build, pass tests, and run cleanly as a working visualizer.**

#### Branch Naming Conventions

| Branch Type | Naming Pattern | When to Use |
| :--- | :--- | :--- |
| **Phase / Vertical Slice** | `phase-<N>/<topic>` or `feat/<topic>` | Implementing a phase or an independently verifiable vertical slice (see Phases 3–7 below). |
| **Bug Fix** | `fix/<topic>` | Targeted fixes (e.g., `fix/preset-quarantine-crash`, `fix/ndi-yflip`). |
| **Experiment / Spike** | `spike/<topic>` | High-risk or throwaway R&D: benchmarking `GLsync` vs. `glFinish()`, prototyping Profile B (Sandboxed MAS) + `ScreenCaptureKit` fallback (§3.2–3.3), or testing an ANGLE/GLES3 swap inside `CProjectMBridge` (§8.2). |
| **Build / CI / Packaging** | `chore/<topic>` | Changes to `project.yml`, `Scripts/`, CI workflows (`.github/workflows/`), or Homebrew/Scoop manifests. |
| **Documentation** | `docs/<topic>` | Large design or community documentation edits (small solo typo or note tweaks may land directly on `main`). |
| **Release / Hotfix** *(post-v1.0 only)* | `release/vX.Y`, `hotfix/vX.Y.Z-<topic>` | Defer until public builds ship via Sparkle 2 / Homebrew. Prior to v1.0, tag releases directly on `main`. |

#### Standard Branch Lifecycle

1. **Branch from an up-to-date `main`:**
   ```bash
   git checkout main
   git pull --ff-only
   git checkout -b <branch>
   ```
2. **Commit at compiling checkpoints** (each verified sub-task or working build).
3. **Sync with `main` before opening a PR** if `main` moved while working:
   ```bash
   git fetch origin
   git rebase origin/main
   ```
4. **Verify before merge:** Satisfy the slice or phase **Verification Criteria** before opening a pull request against `main` (using `.github/PULL_REQUEST_TEMPLATE.md`).
5. **Merge and delete:** Prefer **squash and merge** for focused `feat/` or `fix/` slices, or a **merge commit** when preserving multi-milestone phase commits. Delete both the local and remote head branch immediately after merging (enable *"Automatically delete head branches"* in GitHub settings).

#### AcidScope-Specific Git & Build Rules

- **XcodeGen (`project.yml`):** `AcidScope.xcodeproj` is git-ignored. Always re-run `./Scripts/generate-project.sh` after switching to or rebasing across branches that modify `project.yml`.
- **Native `ThirdParty/` Artifacts:** `libprojectM.xcframework` and `libndi.dylib` are git-ignored. Re-run `Scripts/build-projectm.sh` or `Scripts/stage-ndi-sdk.sh` after switching across branches that update those scripts.
- **`AcidScopeProtocol` Coordination:** Land additive `AcidScopeProtocol` contract updates on `main` first (or keep protocol and consumer changes in a single branch) so parallel client branches (`AcidScopeMac`, `AcidScopeMacWidget`, `AcidScopeCLI`, `AcidScopeiOS`) do not drift or break compilation.
- **Parallel Workstreams (`git worktree`):** When executing parallel vertical slices or quick fixes without stashing or clobbering `.build/` / Xcode state, use a sibling worktree (symlink or re-stage git-ignored `ThirdParty/` artifacts inside the new worktree):
  ```bash
  git worktree add ../AcidScope-ndi-send -b feat/ndi-video-send
  # after merge:
  git worktree remove ../AcidScope-ndi-send
  ```
- **Secret Hygiene:** Never commit Sparkle EdDSA private keys, Apple signing files (`.p12`, `.p8`, `.pem`), `ExportOptions.plist`, or proprietary `libndi.dylib` to any branch—even temporary branches pushed to GitHub. Check `git status` and `git diff --staged` before pushing.

### Phase 0: Foundation, Monorepo Scaffolding & Native Dependencies *(Merged into `main`)*
- **Goal:** Establish the repository layout, build `libprojectM` v4 and NDI C bridges, define `AcidScopeProtocol`, and prove a clean build of all SwiftPM/Xcode targets.
- **Deliverables:**
  - `project.yml` + `Scripts/generate-project.sh` producing working Xcode workspace (`AcidScopeMac`, `AcidScopeMacWidget`, `AcidScopeiOS`).
  - `Scripts/build-projectm.sh` compiling `libprojectM` v4 (`libprojectM.dylib` + headers + `module.modulemap`) for `arm64`.
  - `Scripts/stage-ndi-sdk.sh` staging NDI v6 headers & `libndi.dylib` with `@rpath` fixups + `CNDIBridge` module.
  - Complete `Packages/AcidScopeProtocol` with all Codable state/API/WebSocket DTOs and `AcidScopeAPIClient` skeleton.
  - Starter set of 10–20 verified `.milk` presets in `ThirdParty/Presets/`.
- **Parallelizable Workstreams:**
  - *Worker A:* `Scripts/build-projectm.sh` + `CProjectMBridge` CMake/SwiftPM linkage.
  - *Worker B:* `Scripts/stage-ndi-sdk.sh` + `CNDIBridge` C shim.
  - *Worker C:* `Packages/AcidScopeProtocol` full schema + Codable unit tests.
- **Verification Criteria:**
  - `swift test` passes in `AcidScopeProtocol`.
  - Smoke C/Swift test successfully creates an offscreen `CGLContextObj`, calls `projectm_create()` (non-null), renders 1 frame to an `IOSurface` FBO, and verifies non-empty pixel output.
  - Smoke test initializes `NDIlib_initialize()` cleanly.

### Phase 1: Core MilkDrop Render Engine & Local Display MVP *(Merged into `main`)*
- **Goal:** Working native macOS app rendering real `.milk` presets at 60 fps in windowed & fullscreen modes driven by Core Audio input devices.
- **Deliverables:**
  - `LockFreeAudioRingBuffer` + `CoreAudioInputSource` + `AudioRouter` (gain, AGC, mute, RMS/Peak/3-band meters).
  - `RenderCoordinator` (dedicated OpenGL thread, triple-buffered `IOSurface` pool, `libprojectM` v4 command queue, preset quarantine on shader failure).
  - `MetalDisplayRenderer` (`MTKView` reading `IOSurface` zero-copy with Y-flip, aspect modes, display sleep assertion, cursor auto-hide).
  - `PresetManager` (recursive `.milk` indexing, `FSEvents` watcher, favorites, shuffle/lock/history).
  - `AcidScopeMac` Control Window (mini preview, preset browser, audio device picker, 90s theme + native theme) & Visualizer Window (windowed, native fullscreen, borderless multi-display fullscreen, retro HUD, keyboard shortcuts).
- **Parallelizable Workstreams:**
  - *Worker A:* `AcidScopeAudio` (RingBuffer + `CoreAudioInputSource` + `AudioRouter` + unit tests).
  - *Worker B:* `AcidScopeRender` (`IOSurfacePool` + `RenderCoordinator` + `MetalDisplayRenderer`).
  - *Worker C:* `AcidScopePresets` (`PresetManager` + persistence + tests).
- **Verification Criteria:**
  - App launches, renders bundled `.milk` presets smoothly at 60 fps with live mic/audio input reactivity.
  - Switching presets (soft-cut & hard-cut), locking, and fullscreening on primary or external display work without glitches or memory leaks.
  - Ring buffer concurrent producer/consumer unit tests pass with zero data races under Thread Sanitizer (TSan).

### Phase 2: Native System & Per-App Audio Capture (Core Audio Process Tap) *(Merged into `main`)*
- **Goal:** Visualize any macOS system or per-app audio (Apple Music, Spotify, browser, DAW) with zero third-party virtual audio drivers.
- **Deliverables:**
  - `ProcessTapSource` implementing `CATapDescription` (system global tap excluding self + per-app PID tap), private HAL aggregate device lifecycle, and real-time IOProc pushing to `LockFreeAudioRingBuffer`.
  - Live running-audio-apps enumerator (`kAudioHardwarePropertyProcessObjectList` + `NSRunningApplication` metadata).
  - Permission-denial / silent-stream detector + guided macOS Privacy & Security banner.
  - UI integration in macOS Audio panel (System Audio, Running Apps list, Input Devices).
- **Verification Criteria:**
  - Playing audio in Apple Music / Safari produces immediate, low-latency visualization in AcidScope with no virtual audio driver installed.
  - Switching between System Audio, a specific App Tap, and a Microphone input works seamlessly at runtime with zero HAL device leaks (verify via Audio MIDI Setup / Core Audio device list that private aggregate devices are destroyed on switch/quit).
  - Denying permission triggers the silence detector and clear remediation prompt.

### Phase 3: NDI Audio Receive & NDI Video Send Pipeline
- **Goal:** Full bidirectional NDI support plus headless menu-bar NDI-only operation and simultaneous local + NDI output.
- **Vertical Slices (Recommended Branches):**
  - **Slice 3A — `feat/ndi-audio-receive`:**
    - *Deliverables:* `NDIDiscoveryService` polling LAN NDI sources and pushing live source updates; `NDIAudioReceiveSource` (`bandwidth_audio_only`, planar→interleaved float32, auto-reconnect); UI integration in macOS Audio (NDI Receive list).
    - *Slice Verification:* Receive audio from **NDI Test Patterns** or another NDI audio source (installed locally in `/Applications/NDI Test Patterns.app`) and confirm reactive visualization.
  - **Slice 3B — `feat/ndi-video-send`:**
    - *Deliverables:* `MetalUYVYConverter` compute shader (Y-flip + BT.709 BGRA→UYVY into double-buffered `storageModeShared` `MTLBuffer`, plus optional BGRA mode); `NDIVideoSendSink` (`NDIlib_send_send_video_async_v2`, configurable resolution/FPS/stream name/groups, optional `NDIlib_send_send_audio_v3` passthrough, `pauseWhenNoReceivers` power-saver); UI integration in macOS Outputs (NDI Send panel with live receiver count).
    - *Slice Verification:* Stream AcidScope video to **NDI Video Monitor** (`/Applications/NDI Video Monitor.app`) at `1920x1080@60` in simultaneous (local + NDI) mode with correct orientation (not upside-down), accurate Rec.709 colors, and steady 60 fps.
  - **Slice 3C — `feat/menubar-headless`:**
    - *Deliverables:* `MenuBarExtra` & decoupled headless render timer (`DispatchSourceTimer`) so AcidScope runs cleanly with all windows closed while streaming NDI (and pauses at 0% GPU when idle).
    - *Slice Verification:* Headless (window closed, NDI-only) streaming to **NDI Video Monitor** at `1920x1080@60` with correct orientation, accurate Rec.709 colors, and steady 60 fps, plus idle pause verification when windows are closed and NDI is off.
- **Parallelizable Workstreams:**
  - *Worker A:* `NDIDiscoveryService` + `NDIAudioReceiveSource` (Slice 3A).
  - *Worker B:* `MetalUYVYConverter` Metal shader + `NDIVideoSendSink` (Slice 3B) + headless frame pacer (Slice 3C).
  - *Worker C:* `MenuBarExtra` (Slice 3C) + macOS NDI UI panels (Slices 3A/3B).
- **Phase Verification Criteria (End-to-End):**
  - Receive audio from **NDI Test Patterns** or another NDI audio source (installed locally in `/Applications/NDI Test Patterns.app`) and confirm reactive visualization.
  - Stream AcidScope video to **NDI Video Monitor** (`/Applications/NDI Video Monitor.app`) at `1920x1080@60` in both simultaneous (local + NDI) and headless (window closed, NDI-only) modes with correct orientation (not upside-down), accurate Rec.709 colors, and steady 60 fps.

### Phase 4: Control Plane API, WebSocket, Bonjour & Security
- **Goal:** Expose every AcidScope setting and action over an authenticated, auto-discoverable LAN REST + WebSocket API.
- **Vertical Slices (Recommended Branches):** *(May also ship as a single `phase-4/control-api` branch, though 2 slices keep PRs smaller.)*
  - **Slice 4A — `feat/control-api-core`:**
    - *Deliverables:* Embedded Hummingbird 2 HTTP + WebSocket server in `AcidScopeControl`; complete `/api/v1/*` REST routes and `/api/v1/ws` event fan-out (including opt-in 15 Hz audio levels and 1 Hz metrics); `SnapshotEncoder` GPU downscaler serving `/api/v1/snapshot.jpg`.
    - *Slice Verification:* Automated Swift integration tests exercise REST endpoints and WebSocket event delivery; `curl` against `/api/v1/snapshot.jpg` returns a valid JPEG matching the current visual frame.
  - **Slice 4B — `feat/control-bonjour-auth`:**
    - *Deliverables:* `BonjourAdvertiser` publishing `_acidscope._tcp` with TXT metadata; `AuthManager` (6-digit PIN generation, QR payload generator, SHA-256 hashed Bearer tokens, revocation, localhost auto-token); macOS Remote Control settings tab with live QR code, PIN display, and Paired Clients list.
    - *Slice Verification:* Automated Swift integration tests cover 401 unauthorized rejection and PIN pairing → Bearer auth → token revocation; `dns-sd -B _acidscope._tcp` discovers the running Mac app immediately.
- **Phase Verification Criteria (End-to-End):**
  - Automated Swift integration test suite exercises every REST endpoint, 401 unauthorized rejection, PIN pairing → Bearer auth → token revocation, and WebSocket event delivery.
  - `dns-sd -B _acidscope._tcp` discovers the running Mac app immediately.
  - `curl` against `/api/v1/snapshot.jpg` returns a valid JPEG matching the current visual frame.

### Phase 5: Cross-Platform Command-Line Interface (`acidscope` CLI)
- **Goal:** Full-featured terminal remote control for **macOS, Linux, and Windows** supporting local scripting, SSH, Stream Deck, and LAN administration.
- **Vertical Slices (Recommended Branches):**
  - **Slice 5A — `feat/cli-protocol-core`:**
    - *Deliverables:* Cross-platform `AcidScopeProtocol` updates (`#if canImport(FoundationNetworking)` for REST on Linux/Windows, Darwin-guarded `URLSessionWebSocketTask`, and a platform-neutral WebSocket client abstraction — native on Darwin; SwiftNIO WebSocket client on Linux & Windows for `acidscope watch`); `Apps/AcidScopeCLI` (`acidscope` / `acidscope.exe` executable) using `swift-argument-parser` and `AcidScopeProtocol`; cross-platform `discover` (`NWBrowser` on macOS + zero-daemon pure-Swift mDNS UDP querier on Linux/Windows), interactive `pair`, OS-native config paths (`$XDG_CONFIG_HOME/acidscope` / `~/.config/acidscope` on macOS & Linux; `%APPDATA%\AcidScope` on Windows), and automatic local token discovery; full command tree (`status`, `preset`, `audio`, `video`, `watch`, `snapshot`) + `--json` structured output + shell completion generation (`zsh`/`bash`/`fish`/PowerShell).
    - *Slice Verification:* Unit tests cover command parsing, config path resolution, and `--json` formatting; `swift test` passes for `AcidScopeProtocol` and `AcidScopeCLI`; end-to-end test drives a live AcidScope instance through preset switching, audio source switching, NDI toggling, live WebSocket `watch`, and JPEG snapshot export.
  - **Slice 5B — `chore/cli-packaging-ci`:**
    - *Deliverables:* Bundle signed `acidscope` CLI binary (`AcidScope.app/Contents/MacOS/acidscope`) and generated `zsh`/`bash`/`fish` completions (`Contents/Resources/Completions/`) into the `AcidScopeMac` build; add `Packaging/Homebrew/Formula/acidscope-cli.rb` standalone Homebrew/Linuxbrew formula definition; add `.github/workflows/release-cli.yml` CI matrix building and testing `AcidScopeProtocol` + `AcidScopeCLI` on `macos-15`, `ubuntu-latest` (including Static Linux SDK or native `x86_64`/`arm64`), and `windows-latest` (`acidscope.exe`).
    - *Slice Verification:* Release builds and `swift test` pass on macOS, Linux (Docker / Static Linux SDK / GitHub Actions `ubuntu-latest`), and Windows (GitHub Actions `windows-latest` producing `acidscope.exe`); local Homebrew formula install (`brew install --build-from-source ./Packaging/Homebrew/Formula/acidscope-cli.rb`) succeeds, passes `brew audit --strict` and `brew test`, and installs a working `acidscope` binary + shell completions.
- **Phase Verification Criteria (End-to-End):**
  - Unit tests cover command parsing, config path resolution, and `--json` formatting.
  - `swift test` and release builds pass for `AcidScopeProtocol` and `AcidScopeCLI` on macOS, Linux (Docker / Static Linux SDK / GitHub Actions `ubuntu-latest`), and Windows (GitHub Actions `windows-latest` producing `acidscope.exe`).
  - End-to-end test drives a live AcidScope instance through preset switching, audio source switching, NDI toggling, live WebSocket `watch`, and JPEG snapshot export.
  - Local Homebrew formula install (`brew install --build-from-source ./Packaging/Homebrew/Formula/acidscope-cli.rb`) succeeds, passes `brew audit --strict` and `brew test`, and installs a working `acidscope` binary + shell completions.

### Phase 6: macOS Desktop Widgets (`WidgetKit`)
- **Recommended Branch:** `phase-6/macos-widgets` *(cohesive enough to ship as a single vertical-slice branch)*
- **Goal:** Interactive macOS desktop widgets for one-click preset & NDI control directly from the desktop/Notification Center.
- **Deliverables:**
  - `AppGroupBridge` in `AcidScopeCore` (debounced state + thumbnail writer + `WidgetCenter.shared.reloadAllTimelines()` + command-file fallback watcher).
  - `Apps/AcidScopeMacWidget` extension (`Small`, `Medium`, `Large` widgets) with interactive `AppIntent` controls (`NextPresetIntent`, `PrevPresetIntent`, `ToggleLockIntent`, `ToggleNDIIntent`, `SelectFavoriteIntent`).
  - Sandbox entitlements verified (`app-sandbox = true`, `network.client = true`, shared App Group).
- **Verification Criteria:**
  - Widgets render current preset name, live thumbnail, audio source, and NDI status on the macOS desktop.
  - Clicking Next, Lock, and NDI Toggle on the desktop widget updates the running AcidScope app within <300 ms and refreshes the widget state.
  - Widget gracefully displays an "AcidScope Not Running" state (with launch action) when the host app is closed.

### Phase 7: iOS Companion App (`AcidScopeiOS`), Release Packaging, Sparkle Auto-Updater & Homebrew Distribution
- **Goal:** Native iOS remote control app + production macOS Developer ID signing/notarization packaging + Sparkle 2 auto-updating + Homebrew Cask & Formula distribution.
- **Vertical Slices (Recommended Branches):**
  - **Slice 7A — `feat/ios-companion`:**
    - *Deliverables:* `Apps/AcidScopeiOS` SwiftUI app with `NWBrowser` Bonjour discovery, QR scanner & 6-digit PIN pairing, Keychain token storage, multi-Mac switching, live WebSocket VU meters, throttled live preview, full preset browser, and audio/video/NDI controls.
    - *Slice Verification:* iOS Simulator / physical iPhone on the same LAN discovers Mac via Bonjour, pairs via PIN/QR, receives real-time preset/meter updates over WebSocket, and controls presets, audio sources, and NDI output with <150 ms perceived latency.
  - **Slice 7B — `feat/sparkle-updater`:**
    - *Deliverables:* **Sparkle 2 auto-updater integration** in `AcidScopeMac` (Profile A direct-distribution builds only; excluded from Profile B / MAS): add `Sparkle` SwiftPM package dependency to `project.yml` (`AcidScopeMac` target); configure `Info.plist` keys (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`) and wire `SPUStandardUpdaterController` with a *"Check for Updates…"* menu item in the app menu / `MenuBarExtra` and an automatic-updates toggle in Settings; store the EdDSA private signing key securely in the developer Keychain / CI secret (never committed to git) and commit only the public key in `Info.plist`.
    - *Slice Verification:* Sparkle 2 end-to-end update test succeeds: installing an older signed build pointed at a test `appcast.xml`, clicking *"Check for Updates…"*, verifying the EdDSA signature, downloading, installing, and relaunching the newer version (with bundled `libndi.dylib`, `libprojectM`, widget extension, and `acidscope` CLI all updated cleanly).
  - **Slice 7C — `chore/release-packaging-homebrew`:**
    - *Deliverables:* `Scripts/package-dmg.sh` automating universal/arm64 release build, bundling the signed `acidscope` CLI (`Contents/MacOS/acidscope`) + completions (`Contents/Resources/Completions/`) inside `AcidScope.app`, `libndi.dylib` & `libprojectM.dylib` `@rpath` + Developer ID signing (including Sparkle framework/XPC components), Hardened Runtime verification, notarization, generating/updating the EdDSA-signed Sparkle `appcast.xml` via `generate_appcast`, and emitting the standalone `acidscope-cli-<version>-macos.tar.gz` release archive alongside the notarized `.dmg`; `Packaging/Homebrew/Casks/acidscope.rb` (`app "AcidScope.app"`, `binary "#{appdir}/AcidScope.app/Contents/MacOS/acidscope"`, completions, `depends_on macos: ">= :sequoia"`, and `zap trash:`) and multi-OS `Packaging/Homebrew/Formula/acidscope-cli.rb` (`on_macos` + `on_linux` blocks); optional `Packaging/Scoop/acidscope-cli.json` manifest for Windows CLI installs (`acidscope.exe`); `Scripts/release-homebrew.sh` automating SHA-256 checksum updates, `brew style` / `brew audit` checks, and tap publication (`homebrew-acidscope`); automated GitHub Releases publishing (via `.github/workflows/release-cli.yml` + `Scripts/package-dmg.sh`) for macOS DMG, Sparkle `appcast.xml`, Linux CLI tarballs (`x86_64`/`arm64`), and Windows CLI zip (`acidscope.exe`); optional verification report for Profile B (Sandboxed build configuration) confirming protocol isolation points.
    - *Slice Verification:* Release `.app` passes `codesign --verify --deep --strict` and `spctl --assess`; `brew audit --cask --strict` and `brew audit --strict` pass on the Cask and Formula with zero errors; installing from a local Homebrew tap via `brew install --cask` installs `/Applications/AcidScope.app`, places `acidscope` on `$PATH` with working `acidscope --version` / `acidscope status`, and cleanly removes the app & symlink on `brew uninstall --cask`; cross-platform CLI release binaries (Linux tarball & Windows `acidscope.exe`) build cleanly in CI, pass unit tests, and control a running macOS AcidScope host over LAN (`status`, `preset next`, `watch`, `snapshot`).
- **Phase Verification Criteria (End-to-End):**
  - iOS Simulator / physical iPhone on the same LAN discovers Mac via Bonjour, pairs via PIN/QR, receives real-time preset/meter updates over WebSocket, and controls presets, audio sources, and NDI output with <150 ms perceived latency.
  - Release `.app` passes `codesign --verify --deep --strict` and `spctl --assess`.
  - Sparkle 2 end-to-end update test succeeds: installing an older signed build pointed at a test `appcast.xml`, clicking *"Check for Updates…"*, verifying the EdDSA signature, downloading, installing, and relaunching the newer version (with bundled `libndi.dylib`, `libprojectM`, widget extension, and `acidscope` CLI all updated cleanly).
  - `brew audit --cask --strict` and `brew audit --strict` pass on the Cask and Formula with zero errors.
  - Installing from a local Homebrew tap via `brew install --cask` installs `/Applications/AcidScope.app`, places `acidscope` on `$PATH` with working `acidscope --version` / `acidscope status`, and cleanly removes the app & symlink on `brew uninstall --cask`.
  - Cross-platform CLI release binaries (Linux tarball & Windows `acidscope.exe`) build cleanly in CI, pass unit tests, and control a running macOS AcidScope host over LAN (`status`, `preset next`, `watch`, `snapshot`).

---

## 8. Performance Budgets, Testing Strategy & Risk Register

### 8.1 Performance Budgets (Apple Silicon M1/M2/M3/M4 Baseline)

| Metric | Target Budget | Measurement Method |
| :--- | :--- | :--- |
| **Render Frame Rate** | Sustained **60 fps** at `1920x1080` (simultaneous Local + NDI) | In-app metrics + Metal GPU frame counter |
| **Total GPU Frame Time** | **< 10 ms** (projectM GL render + Metal display + UYVY compute) | `MTLCommandBuffer.gpuEndTime - gpuStartTime` + GL timer query *(Phase 1–2 `RenderCoordinator` reports wall-clock `renderNextSlot()` time including `glClientWaitSync`)* |
| **CPU Utilization** | **< 25%** of 1 performance core at 1080p60 (no CPU pixel copies) | Instruments Time Profiler |
| **Audio Callback Jitter** | **0 allocations, 0 locks** on IOProc / NDI audio thread | Instruments System Trace + code audit |
| **NDI Video Glass-to-Glass** | **< 100 ms** on wired Gigabit LAN (`UYVY`) | Timestamp HUD captured in NDI Video Monitor |
| **Memory Stability** | **< 250 MB RSS**, zero unbounded growth over 2-hour soak test (cycling presets every 15s) | Instruments Leaks + Allocations |
| **Idle Headless Overhead** | **< 1% CPU, 0% GPU** when local window closed and NDI off (or paused with 0 receivers) | Activity Monitor |

### 8.2 Risk Register & Mitigations

| Risk | Likelihood | Impact | Mitigation |
| :--- | :--- | :--- | :--- |
| **Future macOS OpenGL Removal:** Apple has marked OpenGL deprecated since macOS 10.14; a future macOS release could remove CGL. | Medium | High | All OpenGL calls are strictly isolated behind `CProjectMBridge`. If CGL is removed, swap the backend inside `CProjectMBridge` to **ANGLE (OpenGL ES 3.0 → Metal)** — `libprojectM` v4 already supports GLES3 natively — without touching Swift app, Metal sinks, audio, or API layers. |
| **Corrupt / Incompatible `.milk` Presets:** Legacy Windows HLSL shaders in community preset packs can fail GLSL transpilation or stall frame compilation. | High | Medium | Hook `projectm_set_preset_switch_failed_event_callback`, auto-quarantine failing presets, and log shader compiler errors without blocking the UI. Curate the bundled starter pack with automated render-every-preset CI smoke test. |
| **Core Audio Process Tap Silent Failure:** Permission denial returns `noErr` with all-zero PCM frames. | High | Medium | Built-in silence energy watchdog in `ProcessTapSource` detects sustained zeros while audio is expected and presents clear System Settings guidance. |
| **Wi-Fi Multicast / Bonjour Drops:** Some consumer routers drop mDNS/multicast packets, affecting NDI or `_acidscope._tcp` discovery. | Medium | Medium | Support manual IP/port entry in CLI & iOS app, expose NDI Access Manager extra-IP support, and keep WebSocket auto-reconnect with exponential backoff. |
| **WidgetKit Reload Throttling:** Excessive `WidgetCenter.reloadAllTimelines()` calls get throttled by macOS. | Medium | Low | Debounce host-side widget updates (coalesce rapid preset skips) and only trigger timeline reload on user-meaningful state transitions (never on 15 Hz audio meters!). |
| **LGPL-2.1 Compliance for `libprojectM`:** Static linking complicates closed-source/App Store redistribution. | Low | Medium | Build and bundle `libprojectM` as a **dynamic library (`libprojectM.dylib`)** inside `Contents/Frameworks/` alongside LGPL notice and build script. |

---

## 9. Handoff Notes for Future Neon Orchestrator Sessions

When invoking **Neon Orchestrator** to implement AcidScope:
1. Reference `docs/DESIGN.md` and specify the exact **Phase or Slice** (e.g., *"Implement Slice 3A (`feat/ndi-audio-receive`) from docs/DESIGN.md"* or *"Execute Phase 4 using parallel workstreams"*), working on the corresponding short-lived branch off `main` (see §7.0).
2. Always keep `AcidScopeProtocol` free of macOS-only or C-library imports and cross-platform safe across macOS, iOS, Linux, and Windows (`#if canImport(FoundationNetworking)`, `#if canImport(Darwin)` for Apple-only APIs) so `AcidScopeMac`, `AcidScopeMacWidget`, `AcidScopeCLI`, and `AcidScopeiOS` compile cleanly against the exact same API contract.
3. Run the **Slice / Phase Verification Criteria** at the end of every slice or phase, merge each verified branch via PR to `main` (re-running `./Scripts/generate-project.sh` after switching/rebasing branches that touch `project.yml`) before advancing to dependent slices, and record any deviations or learned build quirks back into `docs/DESIGN.md`.

### Phase 0 Implementation Notes & Build Quirks
- **`libprojectM` v4.2.0 Required for Custom FBO Rendering:** All `v4.1.x` releases (including `v4.1.4` through `v4.1.8`) lack `projectm_opengl_render_frame_fbo()` and hardcode `glBindFramebuffer(GL_DRAW_FRAMEBUFFER, 0);`. `Scripts/build-projectm.sh` is pinned to upstream `master` commit `569b46e305eeb7c4c23ba09cd24a471c1e940d90` (v4.2.0 dev, submodule `projectm-eval` at `22fb0cf`) to use native `projectm_opengl_render_frame_fbo(pm, fbo)` with zero local patches.
- **Flat Umbrella Framework Layout:** `libprojectM.xcframework` copies headers flat into `Versions/A/Headers/` with rewritten `#include "foo.h"` and `umbrella header "projectM.h"` + `module * { export * }` so both SwiftPM and Xcode 26 explicit modules compile cleanly with zero `-Wnon-modular-include-in-framework-module` errors.
- **NDI Runtime Staging Fallback:** When `/Library/NDI SDK for Apple` is not installed, `Scripts/stage-ndi-sdk.sh` falls back to the Universal (`x86_64`+`arm64`) `libndi.dylib` bundled in NDI Tools (`/Applications/NDI Scan Converter.app/Contents/Frameworks/libndi.dylib`, verified runtime version `6.4.0.2`; falls back to `NDI Virtual Input.app` on older NDI 6.2 installs where it had not yet switched to `libndi_advanced.dylib`), re-ids to `@rpath/libndi.dylib`, and ad-hoc signs. `CNDIBridge` loads it dynamically via `dlopen`/`dlsym` without requiring official SDK headers for Phase 0.
- **iOS Platform Component Check:** `AcidScopeProtocol` passes strict Swift 6 typechecking against `iPhoneOS26.2.sdk` (`-target arm64-apple-ios17.0`). Full `xcodebuild` for `AcidScopeiOS` requires installing the iOS 26.2 platform component in *Xcode → Settings → Components* (not preinstalled on this machine).
- **Build Environment Note:** Inside sandboxed shells where `/var/db/xcode_select_link` is unreadable, scripts auto-export `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Running `ProjectMSmokeTests` requires `IOSurface` / GPU access outside Seatbelt sandboxing.

### Phase 1 & Phase 2 Implementation Notes
- **Swift 6 Built-In Atomics:** `LockFreeAudioRingBuffer`, `AudioRouter`, `IOSurfacePool`, `RenderCoordinator`, `DisplaySleepManager`, and `SilenceWatchdog` use Swift 6's standard `Synchronization` module (`Atomic`, `Mutex`) on macOS 15+, requiring zero external SwiftPM packages.
- **Triple-Buffered `IOSurface` Pool:** `CProjectMBridge` manages 3 `IOSurfaceRef`/FBO slots (`acidscope_pm_render_next_slot`) with a `generation` counter so `IOSurfacePool` rebuilds zero-copy `MTLTexture`s seamlessly on resize while preserving Phase 0 API compatibility.
- **Core Audio Process Tap Async HAL Cleanup:** `AudioHardwareDestroyAggregateDevice` returns `noErr` immediately while `coreaudiod` removes the destroyed private aggregate device from `kAudioHardwarePropertyDevices` asynchronously (~5–50 ms). `ProcessTapTests` polls up to 500 ms post-`stopAll()` to confirm zero leaked `com.acidscope.tap.aggregate.*` devices across repeated runtime switch cycles.
- **App Launch:** Build and run `AcidScopeMac` from `AcidScope.xcodeproj` (regenerated via `./Scripts/generate-project.sh`) or via `xcodebuild ... CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" build && open .../AcidScopeMac.app`. Note: live audio playback verification with Apple Music/Safari and TCC System Audio permission prompts should be exercised interactively on the running app.

### Phase 3 Implementation Notes & Build Quirks
- **NDI 6 `libndi.dylib` Dynamic ABI Gotchas:**
  - `libndi.dylib` (6.4.0.2) exports `NDIlib_send_create` (not `NDIlib_send_create_v2`).
  - Planar Float32 audio FourCC is `'F','L','T','p'` (**lowercase `'p'`**).
  - `NDIlib_recv_capture_v3` emits `NDIlib_frame_type_source_change = 101` on initial connection in NDI 6.x; `CNDIBridge` maps both `100` (`status_change`) and `101` (`source_change`) — as well as future informational values `>= 100` — to `ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE` rather than tearing down the receiver as an error.
  - `acidscope_ndi_initialize()` / `acidscope_ndi_destroy()` are ref-counted so `NDIDiscoveryService`, `NDIAudioReceiveSource`, and `NDIVideoSendSink` can overlap safely.
- **Zero-Copy GPU Y-Orientation & Rec.709 UYVY:** Verified empirically with `ProjectMOffscreenEngine` + a synthetic top-half green `.milk` shape that `IOSurface` row `0` corresponds to OpenGL bottom (`y = 0`); `MetalUYVYConverter` applies `vSrc = 1.0 - vOut` (with `flipY = true`) and `AspectScalingMode` UV scaling (`.aspectFill`, `.aspectFit` with black bars, `.stretch`) for both UYVY 4:2:2 (Rec.709 Studio Swing `[16, 235]` / `[16, 240]`) and BGRA 4:4:4 output, and composites a compact-strip cached CoreText/CoreGraphics HUD burn-in (including playlist name) using premultiplied-over blending (`hud.rgb + rgb * (1 - hud.a)`) in the same compute pass.
- **Audio Passthrough & Async Video Buffer Safety:** `RenderCoordinator` loop-drains up to 4 ring-buffer chunks (8,192 frames/tick for 96–192 kHz streams) and invokes `onProcessedPCM` *before* `audioRouter.process(...)` with clean pre-AGC PCM (or zeroed silence when muted). `NDIVideoSendSink` applies configuration asynchronously on `sendQueue` (`onConfigurationApplied` callback + `waitUntilIdle()` helper), submits `NDIlib_send_send_video_async_v2` from a dedicated `submitQueue` (separate from `sendQueue` to prevent deadlocks during `waitForInFlightEncoding()`), guards double-buffer indexing under `senderLock`, emits an initial frame immediately when a published texture exists, and flushes with `NULL` before reallocating buffers or destroying the sender.
- **NDI Discovery & Multi-Channel Receive:** `AudioEngineManager.updateNDIDiscovery(groups:extraIPs:)` and `AcidScopeAppController` persist and normalize NDI Access Manager groups/extra IPs, exposed in `NetworkPanelView` (on the Network tab), alongside a multi-channel `Channel Pair` offset picker for NDI sources with `> 2` channels. Selecting an NDI source no longer overwrites macOS TCC `audioPermissionStatus`.
- **Headless Menu-Bar Mode & Mixed-FPS Pacing:** `RenderCoordinator` uses a strict `DispatchSourceTimer` when `displaySyncActive == false` and cancels it immediately when idle/paused (0% GPU/CPU). `AcidScopeAppController.shouldUseDisplaySync` disengages display VSync pacing whenever `ndiVideo.enabled` and either `ndiVideo.fps` exceeds the effective local display refresh rate (min of configured `localVideo.fps` and physical `NSScreen.maximumFramesPerSecond`) or the ratio is non-harmonic (such as `59.94` fps), preventing a lower-refresh display or 60 Hz VSync from throttling or drifting NDI output. `AcidScopeAppDelegate` returns `false` from `applicationShouldTerminateAfterLastWindowClosed(_:)` and manages `ProcessInfo.beginActivity` modes (`[.userInitiated, .latencyCritical]` while streaming vs. `[.userInitiatedAllowingIdleSystemSleep]` in standby). `MenuBarExtra` renders a minimal static template waveform icon (`MenuBarStatusIcon`) and surfaces live streaming/standby/local/idle status and RX receiver count inside the dropdown menu.
- **Interactive Verification Remaining (`GAP-12`):** Automated tests verify discovery & hot reconfiguration, audio-only & video loopback (`320x180 UYVY` → pause-wake → `640x360 BGRA`), clean pre-AGC passthrough & mute silence, premultiplied HUD burn-in, aspect-fit letterboxing, mixed-FPS pacing logic, and `Match Canvas` persistence. Before merging `Phase3` into `main`, interactively verify against **NDI Test Patterns** (`/Applications/NDI Test Patterns.app`) and **NDI Video Monitor** (`/Applications/NDI Video Monitor.app`) at `1920x1080@60` in both simultaneous and headless (window-closed) modes, and confirm §8.1 Apple Silicon performance budgets.
