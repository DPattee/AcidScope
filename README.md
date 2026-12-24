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

Phases 0–4 implemented on `main`: core MilkDrop engine, native system/per-app audio capture, NDI audio/video I/O with headless menu-bar mode, and LAN REST/WebSocket Control Plane with Bonjour discovery and PIN/QR Bearer auth. Phases 5–10 (CLI, macOS Widgets, release packaging & Sparkle auto-updater, Stream Deck plugin, iOS Companion, and Homebrew distribution) are upcoming.

## Licenses & Trademarks

- AcidScope is licensed under the [MIT License](LICENSE).
- NDI® is a registered trademark of Vizrt NDI AB ([ndi.video](https://ndi.video/)).
- AcidScope dynamically links `libprojectM` under the LGPL-2.1 license (`ThirdParty/projectM/LICENSE.txt`).
