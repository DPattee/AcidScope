import AcidScopeProtocol
import AppIntents
import SwiftUI
import WidgetKit

struct AcidScopeWidgetEntryView: View {
    let entry: AcidScopeWidgetEntry

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var palette: WidgetPalette {
        WidgetPalette.resolve(
            themeMode: entry.state.themeMode,
            appearanceMode: entry.state.appearanceMode,
            systemScheme: colorScheme
        )
    }

    var body: some View {
        Group {
            if !entry.isHostRunning {
                AcidScopeNotRunningView(family: family, palette: palette)
            } else {
                switch family {
                case .systemSmall:
                    AcidScopeSmallWidgetView(entry: entry, palette: palette)
                case .systemMedium:
                    AcidScopeMediumWidgetView(entry: entry, palette: palette)
                case .systemLarge:
                    AcidScopeLargeWidgetView(entry: entry, palette: palette)
                default:
                    AcidScopeMediumWidgetView(entry: entry, palette: palette)
                }
            }
        }
        .widgetURL(AcidScopeAppGroupConstants.openAppURL)
        .containerBackground(for: .widget) {
            widgetBackground
        }
    }

    @ViewBuilder
    private var widgetBackground: some View {
        if renderingMode == .fullColor {
            ZStack {
                LinearGradient(
                    colors: [palette.backgroundStart, palette.backgroundEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if family == .systemSmall, entry.isHostRunning, let thumbnail = entry.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .opacity(0.62)
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.55),
                            Color.black.opacity(0.32),
                            Color.black.opacity(0.84)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else if entry.isHostRunning, family != .systemSmall {
                    RadialGradient(
                        colors: [palette.accent.opacity(0.14), .clear],
                        center: .topTrailing,
                        startRadius: 12,
                        endRadius: 220
                    )
                }
            }
        } else {
            Color.clear
        }
    }
}

// MARK: - Not Running State

private struct AcidScopeNotRunningView: View {
    let family: WidgetFamily
    let palette: WidgetPalette

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 8 : 10) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: family == .systemSmall ? 14 : 16, weight: .bold))
                    .foregroundStyle(isFullColor ? palette.accent : .primary)
                    .widgetAccentable()
                Text("AcidScope")
                    .font(.system(family == .systemSmall ? .caption : .subheadline, design: .monospaced).weight(.bold))
                    .foregroundStyle(isFullColor ? palette.primaryText : .primary)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 3) {
                Text("AcidScope Not Running")
                    .font(.system(family == .systemSmall ? .caption : .headline, design: .monospaced).weight(.bold))
                    .foregroundStyle(isFullColor ? palette.primaryText : .primary)
                    .lineLimit(2)
                Text("Launch the app to control presets, audio, and NDI output.")
                    .font(.system(.caption2, design: .default))
                    .foregroundStyle(isFullColor ? palette.secondaryText : .secondary)
                    .lineLimit(family == .systemSmall ? 2 : 3)
            }

            if family == .systemSmall {
                launchButtonLabel
            } else {
                Link(destination: AcidScopeAppGroupConstants.openAppURL) {
                    launchButtonLabel
                }
            }
        }
        .padding(family == .systemSmall ? 12 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var launchButtonLabel: some View {
        HStack(spacing: 5) {
            Image(systemName: "play.fill")
                .font(.system(size: 10, weight: .bold))
            Text("Launch AcidScope")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
        }
        .foregroundStyle(isFullColor ? palette.accentForeground : .primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isFullColor ? palette.accent : Color.primary.opacity(0.24))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isFullColor ? Color.clear : Color.primary.opacity(0.45), lineWidth: 1)
        )
    }
}

// MARK: - Small Widget

private struct AcidScopeSmallWidgetView: View {
    let entry: AcidScopeWidgetEntry
    let palette: WidgetPalette

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    private var hasBackdropImage: Bool {
        isFullColor && entry.thumbnail != nil
    }

    private var primaryColor: Color {
        if hasBackdropImage { return .white }
        return isFullColor ? palette.primaryText : .primary
    }

    private var secondaryColor: Color {
        if hasBackdropImage { return Color.white.opacity(0.80) }
        return isFullColor ? palette.secondaryText : .secondary
    }

    private var statusDotColor: Color {
        guard isFullColor else { return .primary }
        if entry.state.isNDIEnabled {
            return entry.state.isNDIStandby ? palette.warning : palette.ndiActive
        }
        return entry.state.isAudioMuted ? palette.danger : palette.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)
                    .widgetAccentable()
                Text(statusTagText)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if entry.state.isPresetLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isFullColor ? palette.warning : .primary)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.state.currentPresetTitle ?? "No Preset")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(primaryColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Text(entry.state.isAudioMuted ? "Muted · \(entry.state.audioSourceName)" : entry.state.audioSourceName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                WidgetControlButton(
                    intent: ToggleLockIntent(),
                    systemImage: entry.state.isPresetLocked ? "lock.fill" : "lock.open",
                    label: nil,
                    isActive: entry.state.isPresetLocked,
                    activeColor: palette.warning,
                    activeForeground: Color(red: 0.10, green: 0.07, blue: 0.0),
                    surfaceColor: hasBackdropImage ? Color.black.opacity(0.45) : palette.surface,
                    borderColor: hasBackdropImage ? Color.white.opacity(0.24) : palette.surfaceBorder,
                    foreground: primaryColor,
                    compact: true
                )
                WidgetControlButton(
                    intent: NextPresetIntent(),
                    systemImage: "forward.end.fill",
                    label: "Next",
                    isActive: false,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: hasBackdropImage ? Color.black.opacity(0.45) : palette.surface,
                    borderColor: hasBackdropImage ? Color.white.opacity(0.24) : palette.surfaceBorder,
                    foreground: primaryColor,
                    compact: true
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var statusTagText: String {
        if entry.state.isNDIEnabled {
            return entry.state.isNDIStandby
                ? "NDI STBY"
                : "NDI \(entry.state.ndiReceiverCount) RX"
        }
        if entry.state.isAudioMuted {
            return "MUTED"
        }
        return entry.state.isLocalVisualizerEnabled ? "LIVE" : "READY"
    }
}

// MARK: - Medium Widget

private struct AcidScopeMediumWidgetView: View {
    let entry: AcidScopeWidgetEntry
    let palette: WidgetPalette

    var body: some View {
        VStack(spacing: 10) {
            WidgetHeaderRow(entry: entry, palette: palette, thumbnailSize: CGSize(width: 96, height: 64))

            HStack(spacing: 7) {
                WidgetControlButton(
                    intent: PrevPresetIntent(),
                    systemImage: "backward.end.fill",
                    label: "Prev",
                    isActive: false,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
                WidgetControlButton(
                    intent: ToggleLockIntent(),
                    systemImage: entry.state.isPresetLocked ? "lock.fill" : "lock.open",
                    label: entry.state.isPresetLocked ? "Locked" : "Lock",
                    isActive: entry.state.isPresetLocked,
                    activeColor: palette.warning,
                    activeForeground: Color(red: 0.10, green: 0.07, blue: 0.0),
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
                WidgetControlButton(
                    intent: NextPresetIntent(),
                    systemImage: "forward.end.fill",
                    label: "Next",
                    isActive: false,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
                WidgetControlButton(
                    intent: ToggleVisualizerIntent(),
                    systemImage: entry.state.isLocalVisualizerEnabled ? "stop.fill" : "play.fill",
                    label: entry.state.isLocalVisualizerEnabled ? "Stop" : "Start",
                    isActive: entry.state.isLocalVisualizerEnabled,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Large Widget

private struct AcidScopeLargeWidgetView: View {
    let entry: AcidScopeWidgetEntry
    let palette: WidgetPalette

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WidgetHeaderRow(
                entry: entry,
                palette: palette,
                thumbnailSize: CGSize(width: 112, height: 72),
                showNDIPill: false
            )

            HStack(spacing: 7) {
                WidgetControlButton(
                    intent: PrevPresetIntent(),
                    systemImage: "backward.end.fill",
                    label: "Prev",
                    isActive: false,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
                WidgetControlButton(
                    intent: ToggleLockIntent(),
                    systemImage: entry.state.isPresetLocked ? "lock.fill" : "lock.open",
                    label: entry.state.isPresetLocked ? "Locked" : "Lock",
                    isActive: entry.state.isPresetLocked,
                    activeColor: palette.warning,
                    activeForeground: Color(red: 0.10, green: 0.07, blue: 0.0),
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
                WidgetControlButton(
                    intent: NextPresetIntent(),
                    systemImage: "forward.end.fill",
                    label: "Next",
                    isActive: false,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
                WidgetControlButton(
                    intent: ToggleVisualizerIntent(),
                    systemImage: entry.state.isLocalVisualizerEnabled ? "stop.fill" : "play.fill",
                    label: entry.state.isLocalVisualizerEnabled ? "Stop" : "Start",
                    isActive: entry.state.isLocalVisualizerEnabled,
                    activeColor: palette.accent,
                    activeForeground: palette.accentForeground,
                    surfaceColor: palette.surface,
                    borderColor: palette.surfaceBorder,
                    foreground: palette.primaryText,
                    compact: false
                )
            }

            HStack(spacing: 8) {
                Button(intent: ToggleMuteIntent()) {
                    HStack(spacing: 6) {
                        Image(systemName: entry.state.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(entry.state.isAudioMuted ? "Audio Muted" : "Audio Live")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isFullColor ? (entry.state.isAudioMuted ? Color.white : palette.primaryText) : .primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(
                                isFullColor
                                    ? (entry.state.isAudioMuted ? palette.danger : palette.surface)
                                    : Color.primary.opacity(entry.state.isAudioMuted ? 0.24 : 0.12)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(
                                isFullColor
                                    ? (entry.state.isAudioMuted ? palette.danger : palette.surfaceBorder)
                                    : Color.primary.opacity(entry.state.isAudioMuted ? 0.45 : 0.22),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)

                Button(intent: ToggleNDIIntent()) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isFullColor ? ndiIndicatorColor : .primary)
                            .frame(width: 7, height: 7)
                            .widgetAccentable()
                        Text(ndiButtonLabel)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isFullColor ? palette.primaryText : .primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(
                                isFullColor
                                    ? (entry.state.isNDIEnabled ? palette.ndiActive.opacity(0.18) : palette.surface)
                                    : Color.primary.opacity(entry.state.isNDIEnabled ? 0.24 : 0.12)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(
                                isFullColor
                                    ? (entry.state.isNDIEnabled ? palette.ndiActive.opacity(0.65) : palette.surfaceBorder)
                                    : Color.primary.opacity(entry.state.isNDIEnabled ? 0.45 : 0.22),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            Divider()
                .overlay(isFullColor ? palette.surfaceBorder.opacity(0.65) : Color.primary.opacity(0.22))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isFullColor ? palette.warning : .primary)
                    Text("FAVORITES")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(isFullColor ? palette.secondaryText : .secondary)
                    Spacer(minLength: 0)
                    if let playlist = entry.state.activePlaylistName {
                        Text(playlist)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(isFullColor ? palette.secondaryText : .secondary)
                            .lineLimit(1)
                    }
                }

                if entry.state.favoritePresets.isEmpty {
                    VStack(spacing: 4) {
                        Text("No favorite presets yet")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isFullColor ? palette.primaryText : .primary)
                        Text("Star up to 4 presets in AcidScope for one-click launch here.")
                            .font(.system(size: 10))
                            .foregroundStyle(isFullColor ? palette.secondaryText : .secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .fill(isFullColor ? palette.surface : Color.primary.opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(isFullColor ? palette.surfaceBorder : Color.primary.opacity(0.22), lineWidth: 1)
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(entry.state.favoritePresets.prefix(4)) { fav in
                            let isCurrent = fav.id == entry.state.currentPresetId
                            Button(intent: SelectFavoriteIntent(presetId: fav.id)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 4) {
                                        Image(systemName: isCurrent ? "waveform" : "star.fill")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(isFullColor ? (isCurrent ? palette.accentForeground : palette.warning) : .primary)
                                        Text(fav.title)
                                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                                            .foregroundStyle(isFullColor ? (isCurrent ? palette.accentForeground : palette.primaryText) : .primary)
                                            .lineLimit(1)
                                    }
                                    Text(fav.author ?? "Preset")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(isFullColor ? (isCurrent ? palette.accentForeground.opacity(0.82) : palette.secondaryText) : .secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 9)
                                .padding(.horizontal, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 9)
                                        .fill(
                                            isFullColor
                                                ? (isCurrent ? palette.accent : palette.surface)
                                                : Color.primary.opacity(isCurrent ? 0.24 : 0.12)
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .stroke(
                                            isFullColor
                                                ? (isCurrent ? palette.accent : palette.surfaceBorder)
                                                : Color.primary.opacity(isCurrent ? 0.45 : 0.22),
                                            lineWidth: 1
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var ndiIndicatorColor: Color {
        guard entry.state.isNDIEnabled else { return palette.secondaryText.opacity(0.6) }
        return entry.state.isNDIStandby ? palette.warning : palette.ndiActive
    }

    private var ndiButtonLabel: String {
        guard entry.state.isNDIEnabled else { return "NDI Off" }
        return entry.state.isNDIStandby
            ? "NDI Standby"
            : "NDI On · \(entry.state.ndiReceiverCount) RX"
    }
}

// MARK: - Shared Components

private struct WidgetHeaderRow: View {
    let entry: AcidScopeWidgetEntry
    let palette: WidgetPalette
    let thumbnailSize: CGSize
    var showNDIPill: Bool = true

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        HStack(spacing: 11) {
            WidgetThumbnailView(
                thumbnail: entry.thumbnail,
                palette: palette,
                size: thumbnailSize
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.state.currentPresetTitle ?? "No Preset")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(isFullColor ? palette.primaryText : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if showNDIPill {
                        Button(intent: ToggleNDIIntent()) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(isFullColor ? ndiDotColor : .primary)
                                    .frame(width: 6, height: 6)
                                    .widgetAccentable()
                                Text(ndiPillText)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isFullColor ? palette.primaryText : .primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(
                                        isFullColor
                                            ? (entry.state.isNDIEnabled ? palette.ndiActive.opacity(0.20) : palette.surface)
                                            : Color.primary.opacity(entry.state.isNDIEnabled ? 0.24 : 0.12)
                                    )
                            )
                            .overlay(
                                Capsule()
                                    .stroke(
                                        isFullColor
                                            ? (entry.state.isNDIEnabled ? palette.ndiActive.opacity(0.65) : palette.surfaceBorder)
                                            : Color.primary.opacity(entry.state.isNDIEnabled ? 0.45 : 0.22),
                                        lineWidth: 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text(entry.state.currentPresetAuthor ?? "AcidScope")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isFullColor ? palette.secondaryText : .secondary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Image(systemName: entry.state.isAudioMuted ? "speaker.slash.fill" : "waveform")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isFullColor ? (entry.state.isAudioMuted ? palette.danger : palette.accent) : .primary)
                    Text(entry.state.isAudioMuted ? "Muted" : entry.state.audioSourceName)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(isFullColor ? palette.secondaryText : .secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var ndiDotColor: Color {
        guard entry.state.isNDIEnabled else { return palette.secondaryText.opacity(0.6) }
        return entry.state.isNDIStandby ? palette.warning : palette.ndiActive
    }

    private var ndiPillText: String {
        guard entry.state.isNDIEnabled else { return "NDI OFF" }
        return entry.state.isNDIStandby ? "NDI STBY" : "NDI \(entry.state.ndiReceiverCount) RX"
    }
}

private struct WidgetThumbnailView: View {
    let thumbnail: NSImage?
    let palette: WidgetPalette
    let size: CGSize

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                if isFullColor {
                    LinearGradient(
                        colors: [palette.accent.opacity(0.35), palette.secondaryAccent.opacity(0.35)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                } else {
                    Color.primary.opacity(0.12)
                }
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle((isFullColor ? palette.primaryText : Color.primary).opacity(0.75))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isFullColor ? palette.surfaceBorder : Color.primary.opacity(0.22), lineWidth: 1)
        )
    }
}

private struct WidgetControlButton<I: AppIntent>: View {
    let intent: I
    let systemImage: String
    let label: String?
    let isActive: Bool
    let activeColor: Color
    let activeForeground: Color
    let surfaceColor: Color
    let borderColor: Color
    let foreground: Color
    let compact: Bool

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isFullColor: Bool {
        renderingMode == .fullColor
    }

    var body: some View {
        Button(intent: intent) {
            HStack(spacing: compact ? 4 : 5) {
                Image(systemName: systemImage)
                    .font(.system(size: compact ? 11 : 12, weight: .bold))
                if let label {
                    Text(label)
                        .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isFullColor ? (isActive ? activeForeground : foreground) : .primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 7 : 8)
            .padding(.horizontal, compact ? 6 : 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isFullColor ? (isActive ? activeColor : surfaceColor) : Color.primary.opacity(isActive ? 0.24 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isFullColor ? (isActive ? activeColor : borderColor) : Color.primary.opacity(isActive ? 0.45 : 0.22), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
