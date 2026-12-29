import AcidScopeControl
import AcidScopeProtocol
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct RemoteControlPanelView: View {
    @Bindable var controller: AcidScopeAppController
    var embedded: Bool = false
    @Environment(\.acidScopePalette) private var palette

    @State private var draftServerName: String = ""
    @State private var draftPort: String = ""
    @State private var draftLocalhostOnly: Bool = false
    @State private var draftBonjourEnabled: Bool = true
    @State private var didCopyURL: Bool = false
    @State private var cachedQRURI: String = ""
    @State private var cachedQRImage: NSImage?

    private static let ciContext = CIContext()

    private var activePairingURI: AcidScopePairingURL? {
        controller.pairingURL(for: controller.activePairingSession)
    }

    var body: some View {
        let pairingURIString = activePairingURI?.url.absoluteString ?? ""

        Group {
            if embedded {
                cardsStack
            } else {
                ScrollView {
                    cardsStack
                        .padding(16)
                }
            }
        }
        .onAppear {
            syncDrafts()
            updateCachedQRCode(for: pairingURIString)
        }
        .onChange(of: controller.remoteControlSettings) { _, _ in
            syncDrafts()
        }
        .onChange(of: pairingURIString) { _, newValue in
            updateCachedQRCode(for: newValue)
        }
    }

    private var cardsStack: some View {
        VStack(alignment: .leading, spacing: 16) {
            serverCard
            pairingCard
            clientsCard
        }
    }

    private func syncDrafts() {
        let settings = controller.remoteControlSettings
        draftServerName = settings.serverName
        draftPort = String(settings.port)
        draftLocalhostOnly = settings.localhostOnly
        draftBonjourEnabled = settings.bonjourEnabled
    }

    private func updateCachedQRCode(for uriString: String) {
        guard uriString != cachedQRURI else { return }
        cachedQRURI = uriString
        if uriString.isEmpty {
            cachedQRImage = nil
        } else {
            cachedQRImage = generateQRCodeImage(from: uriString)
        }
    }

    // MARK: - Card 1: API Server & Discovery

    private var serverCard: some View {
        GroupBox("API Server & Bonjour Discovery") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    statusPill(
                        label: controller.isControlServerRunning ? "ONLINE" : "OFFLINE",
                        color: controller.isControlServerRunning ? palette.accent : palette.secondaryText
                    )

                    if controller.isControlServerRunning {
                        Text(controller.apiDisplayURL)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                            .textSelection(.enabled)

                        Button(didCopyURL ? "Copied" : "Copy URL") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(controller.apiDisplayURL, forType: .string)
                            didCopyURL = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                didCopyURL = false
                            }
                        }
                        .controlSize(.small)
                    }

                    Spacer()

                    Toggle("Enable API", isOn: Binding(
                        get: { controller.remoteControlSettings.enabled },
                        set: { enabled in
                            var updated = controller.remoteControlSettings
                            updated.enabled = enabled
                            controller.updateRemoteControlSettings(updated)
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if let error = controller.controlServerError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.warning)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.danger.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(controller.isBonjourAdvertising ? palette.accent : palette.secondaryText.opacity(0.5))
                            .frame(width: 7, height: 7)
                        Text("Bonjour: \(AcidScopeBonjourConstants.serviceType)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.primaryText)
                        if let name = controller.bonjourRegisteredName, controller.isBonjourAdvertising {
                            Text("(\(name))")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    Text("WebSockets: \(controller.activeWebSocketCount)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }

                if let bonjourError = controller.bonjourError {
                    Text("Bonjour error: \(bonjourError)")
                        .font(.caption)
                        .foregroundStyle(palette.warning)
                }

                Divider()
                    .overlay(palette.bezel.opacity(0.5))

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Server Name")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                        TextField("AcidScope", text: $draftServerName)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Port")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                        TextField("8765", text: $draftPort)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 84)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    Spacer()

                    Button("Apply & Restart") {
                        let parsedPort = UInt16(draftPort.trimmingCharacters(in: .whitespacesAndNewlines))
                            ?? controller.remoteControlSettings.port
                        let updated = RemoteControlSettings(
                            enabled: controller.remoteControlSettings.enabled,
                            port: parsedPort == 0 ? AcidScopeBonjourConstants.defaultPort : parsedPort,
                            localhostOnly: draftLocalhostOnly,
                            bonjourEnabled: draftBonjourEnabled,
                            serverName: draftServerName
                        )
                        controller.updateRemoteControlSettings(updated)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .foregroundStyle(palette.accentForeground)
                }

                HStack(spacing: 20) {
                    Toggle("Localhost Only (127.0.0.1)", isOn: $draftLocalhostOnly)
                        .font(.caption)
                    Toggle("Advertise via Bonjour", isOn: $draftBonjourEnabled)
                        .font(.caption)
                        .disabled(draftLocalhostOnly)
                    Spacer()
                }

                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                    Text("Local CLI token: \(controller.localTokenPath)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            .padding(8)
        }
    }

    // MARK: - Card 2: Pair New Device

    private var pairingCard: some View {
        GroupBox("Pair New Device (iOS / Remote CLI)") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button(controller.activePairingSession == nil ? "Generate Pairing PIN" : "Regenerate PIN") {
                        controller.startPairingSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .foregroundStyle(palette.accentForeground)
                    .controlSize(.small)
                    .disabled(!controller.isControlServerRunning)

                    if controller.activePairingSession != nil {
                        Button("Cancel") {
                            controller.cancelPairingSession()
                        }
                        .controlSize(.small)
                    }

                    Spacer()

                    if !controller.isControlServerRunning {
                        Text("Start API server to pair devices")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                    }
                }

                if controller.remoteControlSettings.localhostOnly {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.warning)
                        Text("Localhost Only (127.0.0.1) is enabled. Remote LAN and iOS devices cannot reach the pairing QR code or manual host until you disable Localhost Only and click Apply & Restart.")
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.warning.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }

                if let session = controller.activePairingSession {
                    let pairingURI = activePairingURI

                    HStack(alignment: .center, spacing: 20) {
                        // Cached QR image stays outside the 1-second countdown TimelineView.
                        if let qrImage = cachedQRImage {
                            Image(nsImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 140, height: 140)
                                .padding(8)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(palette.bezel, lineWidth: 1)
                                )
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("6-DIGIT PAIRING PIN")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.secondaryText)

                            Text(formatPIN(session.pin))
                                .font(.system(size: 32, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.lcdBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(palette.lcdBorder, lineWidth: 1)
                                )
                                .textSelection(.enabled)

                            HStack(spacing: 12) {
                                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                    let remaining = max(0, Int(session.expiresAt.timeIntervalSince(context.date).rounded(.up)))
                                    Text("Expires in \(remaining)s")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(remaining <= 20 ? palette.warning : palette.secondaryText)
                                }

                                Text("Attempts left: \(session.remainingAttempts)/\(session.maxFailedAttempts)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.secondaryText)
                            }

                            if let host = pairingURI?.host, let port = pairingURI?.port {
                                Text("Manual host: \(host):\(port)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.secondaryText)
                                    .textSelection(.enabled)
                            }
                        }
                        Spacer()
                    }
                    .padding(.top, 4)
                } else {
                    Text("Generate a temporary 6-digit PIN and QR code to pair AcidScope iOS or a remote CLI client. Tokens are stored as SHA-256 hashes and can be revoked individually.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            .padding(8)
        }
    }

    // MARK: - Card 3: Paired Clients

    private var clientsCard: some View {
        GroupBox("Paired Clients (\(controller.pairedClients.count))") {
            VStack(alignment: .leading, spacing: 8) {
                if controller.pairedClients.isEmpty {
                    Text("No paired remote clients yet.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                        .padding(.vertical, 6)
                } else {
                    ForEach(controller.pairedClients) { client in
                        HStack(spacing: 10) {
                            Image(systemName: icon(for: client.clientType))
                                .frame(width: 20)
                                .foregroundStyle(palette.accent)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(client.clientName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.primaryText)
                                Text("\(client.clientType.rawValue.uppercased()) • Paired \(client.createdAt.formatted(date: .abbreviated, time: .shortened)) • Last seen \(client.lastSeenAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                            }

                            Spacer()

                            Button("Revoke", role: .destructive) {
                                controller.revokePairedClient(id: client.clientId)
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(palette.controlFill)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(8)
        }
    }

    private func statusPill(label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(color.opacity(0.45), lineWidth: 1))
    }

    private func formatPIN(_ pin: String) -> String {
        guard pin.count == 6 else { return pin }
        let idx = pin.index(pin.startIndex, offsetBy: 3)
        return "\(pin[..<idx]) \(pin[idx...])"
    }

    private func icon(for type: ClientType) -> String {
        switch type {
        case .ios: return "iphone"
        case .cli: return "terminal"
        case .widget: return "square.grid.2x2"
        case .mac: return "desktopcomputer"
        }
    }

    private func generateQRCodeImage(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let transform = CGAffineTransform(scaleX: 8, y: 8)
        let scaled = outputImage.transformed(by: transform)
        guard let cgImage = Self.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
