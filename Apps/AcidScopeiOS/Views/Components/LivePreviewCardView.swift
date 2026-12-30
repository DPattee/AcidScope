import AcidScopeProtocol
import SwiftUI
import UIKit

struct LivePreviewCardView: View {
    let imageData: Data?
    let previewEnabled: Bool
    let previewIdle: Bool
    let connectionStatus: ConnectionStatus
    let snapshot: AppStateSnapshot?
    let palette: AcidScopeiOSPalette
    let onTogglePreview: () -> Void
    let onRefreshTap: () -> Void
    let onStartVisualizer: () -> Void

    private var isVisualizerRunning: Bool {
        guard let video = snapshot?.video else { return false }
        return video.local.enabled || video.ndi.enabled
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(palette.lcdBackground)

            contentLayer
                .clipShape(RoundedRectangle(cornerRadius: 12))

            // Top overlay badges
            VStack {
                HStack(spacing: 8) {
                    if let snapshot, connectionStatus.isConnected {
                        statusBadge(
                            text: String(format: "%.0f FPS", snapshot.metrics.renderFps),
                            color: palette.accent
                        )

                        if snapshot.video.ndi.enabled {
                            statusBadge(
                                text: "NDI \(snapshot.video.ndi.receiverCount)",
                                color: snapshot.video.ndi.receiverCount > 0 ? palette.tertiaryAccent : palette.warning
                            )
                        }
                    }

                    Spacer()

                    Button(action: onTogglePreview) {
                        Image(systemName: previewEnabled ? "eye.fill" : "eye.slash.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(7)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                    .accessibilityLabel(previewEnabled ? "Pause live preview" : "Resume live preview")
                }
                .padding(10)

                Spacer()
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(palette.lcdBorder, lineWidth: 1.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture {
            if previewEnabled && connectionStatus.isConnected {
                onRefreshTap()
            }
        }
    }

    @ViewBuilder
    private var contentLayer: some View {
        if !previewEnabled {
            placeholder(
                icon: "battery.100percent",
                title: "Preview Paused",
                subtitle: "Tap the eye icon to resume live snapshots."
            )
        } else if !connectionStatus.isConnected {
            placeholder(
                icon: connectionStatus == .unauthorized ? "lock.trianglebadge.exclamationmark" : "wifi.slash",
                title: connectionStatus.label,
                subtitle: connectionStatus == .unauthorized
                    ? "Re-pair this Mac to restore remote control."
                    : "Waiting for connection to AcidScope on your Mac."
            )
        } else if previewIdle || !isVisualizerRunning {
            VStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.secondaryAccent)
                Text("Visualizer Idle")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.primaryText)
                Button("Start Visualizer", action: onStartVisualizer)
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .foregroundStyle(palette.accentForeground)
                    .controlSize(.small)
            }
            .padding()
        } else if let imageData, let uiImage = UIImage(data: imageData) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            VStack(spacing: 8) {
                ProgressView()
                    .tint(palette.accent)
                Text("Loading preview…")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    private func placeholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(palette.secondaryText)
            Text(title)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.primaryText)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.85), in: Capsule())
    }
}
