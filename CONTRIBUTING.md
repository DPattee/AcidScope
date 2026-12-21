# Contributing to AcidScope

Thank you for your interest in contributing to AcidScope! The project is in early development, so issues, bug reports, preset compatibility notes, and pull requests are all welcome.

## Code of Conduct

By participating in this project, you agree to abide by our [Code of Conduct](CODE_OF_CONDUCT.md).

## Development Requirements

- **macOS**: 15.0+ (for `AcidScopeMac` and `AcidScopeMacWidget`)
- **iOS**: 17.0+ (for `AcidScopeiOS`)
- **Swift**: 6.0
- **Xcode**: Latest Xcode supporting macOS 15 / iOS 17 SDKs
- **XcodeGen**: Used to generate `AcidScope.xcodeproj` from `project.yml`

## Getting Started

1. Fork and clone the repository:
   ```bash
   git clone https://github.com/DPattee/AcidScope.git
   cd AcidScope
   ```
2. Build or stage native dependencies (see scripts in `Scripts/`):
   - `Scripts/build-projectm.sh` — builds `libprojectM.xcframework`
   - `Scripts/stage-ndi-sdk.sh` — stages the optional NDI runtime (`libndi.dylib`)
3. Generate the Xcode project:
   ```bash
   Scripts/generate-project.sh
   ```
4. Open `AcidScope.xcodeproj` and select the `AcidScopeMac`, `AcidScopeMacWidget`, or `AcidScopeiOS` scheme.

## Project Layout

- `Apps/AcidScopeMac` — macOS visualizer app
- `Apps/AcidScopeMacWidget` — macOS widget extension
- `Apps/AcidScopeiOS` — iOS companion app
- `Packages/AcidScopeCore` — Core Swift packages (`AcidScopeAudio`, `AcidScopeRender`, `AcidScopePresets`, `AcidScopeControl`)
- `Packages/AcidScopeProtocol` — Shared protocol types
- `Scripts/` — Project generation and dependency scripts
- `docs/` — Design notes and architecture docs

## Making Changes

1. Create a topic branch from `main` (for example: `git checkout -b fix/preset-transition-crash`).
2. Keep pull requests focused and minimal.
3. Update `project.yml` (rather than editing `AcidScope.xcodeproj` directly) when changing targets, dependencies, or build settings.
4. Build all affected schemes and verify your changes locally before opening a PR.
5. Open a pull request against `main` using the PR template.

## Reporting Bugs & Requesting Features

- Check existing [issues](https://github.com/DPattee/AcidScope/issues) before creating a new one.
- Use the **Bug Report** or **Feature Request** issue template.
- For security vulnerabilities, see [`SECURITY.md`](SECURITY.md).

## Third-Party Code & Licensing

Be mindful of third-party licenses when adding dependencies or assets (for example, `projectM` is LGPL-2.1 and NDI is subject to Vizrt NDI SDK terms). Do not commit proprietary SDK binaries or unlicensed preset packs.
