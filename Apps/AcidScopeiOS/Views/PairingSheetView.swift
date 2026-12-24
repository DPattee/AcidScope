import AcidScopeProtocol
import SwiftUI
import UIKit

enum PairingInitialTarget: Identifiable, Equatable {
    case discovered(DiscoveredHost)
    case manual
    case qrPayload(AcidScopePairingURL)

    var id: String {
        switch self {
        case .discovered(let host):
            return "discovered:\(host.id)"
        case .manual:
            return "manual"
        case .qrPayload(let payload):
            return "qr:\(payload.serverId):\(payload.pin)"
        }
    }
}

struct PairingSheetView: View {
    let target: PairingInitialTarget
    let manager: RemoteConnectionManager
    let settings: RemoteSettingsStore
    let onPaired: (PairedHost) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var hostInput: String = ""
    @State private var pinInput: String = ""
    @State private var deviceName: String = UIDevice.current.name
    @State private var isTestingConnection: Bool = false
    @State private var testedHealth: HealthResponse?
    @State private var isPairing: Bool = false
    @State private var errorMessage: String?

    private var palette: AcidScopeiOSPalette {
        AcidScopeiOSTheme.palette(
            for: settings.themeMode,
            appearance: settings.appearanceMode,
            system: systemColorScheme
        )
    }

    private var isManualEntry: Bool {
        if case .manual = target { return true }
        return false
    }

    private var cleanedPin: String {
        String(pinInput.filter(\.isNumber).prefix(6))
    }

    private var resolvedEndpoint: ParsedHostEndpoint? {
        ManualHostParser.parse(hostInput)
    }

    private var canPair: Bool {
        resolvedEndpoint?.baseURL != nil
            && cleanedPin.count == 6
            && !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isPairing
    }

    var body: some View {
        NavigationStack {
            Form {
                targetSection
                credentialsSection

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(palette.danger)
                    }
                }

                Section {
                    Button {
                        Task { await submitPairing() }
                    } label: {
                        HStack {
                            Spacer()
                            if isPairing {
                                ProgressView()
                                    .tint(palette.accentForeground)
                                    .padding(.trailing, 6)
                            }
                            Text(isPairing ? "Pairing…" : "Pair Mac")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .listRowBackground(canPair ? palette.accent : palette.controlFill)
                    .foregroundStyle(canPair ? palette.accentForeground : palette.secondaryText)
                    .disabled(!canPair)
                } footer: {
                    Text("Open AcidScope on your Mac → Network tab → \"Generate Pairing PIN\" to view the 6-digit PIN or QR code.")
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear {
                populateInitialFields()
            }
        }
        .tint(palette.accent)
        .preferredColorScheme(settings.appearanceMode.preferredColorScheme)
    }

    private var navigationTitle: String {
        switch target {
        case .discovered(let host):
            return "Pair \(host.serviceName)"
        case .manual:
            return "Add Host Manually"
        case .qrPayload:
            return "Confirm QR Pairing"
        }
    }

    @ViewBuilder
    private var targetSection: some View {
        Section("Mac Host") {
            TextField("192.168.1.42:8765 or mac.ts.net", text: $hostInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.system(.body, design: .monospaced))
                .disabled(!isManualEntry && !hostInput.isEmpty)

            if let endpoint = resolvedEndpoint {
                HStack {
                    Text("Endpoint")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(endpoint.scheme)://\(endpoint.displayAddress)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                Task { await testConnection() }
            } label: {
                HStack {
                    if isTestingConnection {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: testedHealth != nil ? "checkmark.circle.fill" : "network")
                            .foregroundStyle(testedHealth != nil ? palette.accent : palette.primaryText)
                    }
                    Text(testedHealth.map { "Reachable: \($0.serverName)" } ?? "Test Connection")
                }
            }
            .disabled(resolvedEndpoint?.baseURL == nil || isTestingConnection)
        }
    }

    private var credentialsSection: some View {
        Section("Pairing Details") {
            VStack(alignment: .leading, spacing: 6) {
                Text("6-Digit PIN")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextField("123456", text: $pinInput)
                    .keyboardType(.numberPad)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 8)
                    .background(palette.lcdBackground, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(palette.lcdBorder, lineWidth: 1)
                    )
                    .onChange(of: pinInput) { _, newValue in
                        let digits = String(newValue.filter(\.isNumber).prefix(6))
                        if digits != newValue {
                            pinInput = digits
                        }
                    }
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

            LabeledContent("Device Name") {
                TextField("iPhone", text: $deviceName)
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private func populateInitialFields() {
        switch target {
        case .discovered(let host):
            if let address = host.displayAddress {
                hostInput = address
            } else {
                hostInput = host.serviceName
            }
            Task { await testConnection() }
        case .manual:
            break
        case .qrPayload(let payload):
            hostInput = "\(payload.host):\(payload.port)"
            pinInput = payload.pin
            Task { await testConnection() }
        }
    }

    private func testConnection() async {
        guard let url = resolvedEndpoint?.baseURL else {
            errorMessage = "Enter a valid host or IP address (e.g. 192.168.1.42:8765)."
            return
        }
        isTestingConnection = true
        errorMessage = nil
        defer { isTestingConnection = false }

        do {
            let health = try await manager.probeHealth(baseURL: url)
            testedHealth = health
        } catch {
            testedHealth = nil
            errorMessage = friendlyReachabilityError(error)
        }
    }

    private func submitPairing() async {
        guard let url = resolvedEndpoint?.baseURL else {
            errorMessage = "Enter a valid host or IP address."
            return
        }
        isPairing = true
        errorMessage = nil
        defer { isPairing = false }

        do {
            let paired = try await manager.pair(
                baseURL: url,
                pin: cleanedPin,
                clientName: deviceName,
                isManual: isManualEntry
            )
            onPaired(paired)
            dismiss()
        } catch let clientError as AcidScopeClientError {
            switch clientError {
            case .unauthorized(let response):
                errorMessage = response?.message ?? "Invalid or expired pairing PIN."
            case .rateLimited(let response):
                errorMessage = response?.message ?? "Too many failed attempts. Generate a new PIN on your Mac."
            case .httpError(let status, let response):
                errorMessage = response?.message ?? "Pairing failed (HTTP \(status))."
            default:
                errorMessage = friendlyReachabilityError(clientError)
            }
        } catch {
            errorMessage = friendlyReachabilityError(error)
        }
    }

    private func friendlyReachabilityError(_ error: Error) -> String {
        "Cannot reach Mac (\(error.localizedDescription)). Confirm AcidScope is running, \"Localhost Only\" is disabled in its Network tab, and both devices are on the same network or VPN."
    }
}
