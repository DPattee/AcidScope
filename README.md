<div align="center">
  <img src="Apps/AcidScopeMac/Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" alt="AcidScope App Icon" width="128" height="128" />
  <h1>AcidScope</h1>
  <p>A 90s-inspired real-time audio visualizer for macOS.</p>
</div>

## Goals

- Milkdrop compatible visualizer support
- Native visualizers
- Full screen, high resolution, high framerate capabilities
- Network control for integration in to light shows and home automation systems
- Native system audio capture and NDI I/O

## Status

Phases 0–5 implemented on `main`: core MilkDrop engine, native system/per-app audio capture, NDI audio/video I/O with headless menu-bar mode, LAN REST/WebSocket Control Plane with Bonjour discovery and PIN/QR Bearer auth, and the cross-platform `acidscope` CLI (macOS, Linux, and Windows) with bundled macOS completions, Homebrew formula, and release CI matrix. Phases 6–10 (macOS Widgets, release packaging & Sparkle auto-updater, Stream Deck plugin, iOS Companion, and Homebrew distribution) are upcoming.

## CLI Quickstart (`acidscope`)

Build from source inside `Apps/AcidScopeCLI`:

```bash
swift build -c release --package-path Apps/AcidScopeCLI
```

Common commands (defaults to `http://127.0.0.1:8765` with automatic local token loading on macOS):

```bash
acidscope discover
acidscope pair --host 192.168.1.42:8765 --pin 482910
acidscope status
acidscope preset list --fav
acidscope preset next --hard
acidscope visualizer start --local --ndi
acidscope watch --levels --json
acidscope snapshot --width 480 -o preview.jpg
```

## Licenses & Trademarks

- AcidScope is licensed under the [MIT License](LICENSE).
- NDI® is a registered trademark of Vizrt NDI AB ([ndi.video](https://ndi.video/)).
- AcidScope dynamically links `libprojectM` under the LGPL-2.1 license (`ThirdParty/projectM/LICENSE.txt`).
