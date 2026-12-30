import AcidScopeProtocol
import AVFoundation
import SwiftUI
import UIKit

struct QRCodeScannerSheet: View {
    let onScanned: (AcidScopePairingURL) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var authorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var hasCamera: Bool = AVCaptureDevice.default(for: .video) != nil
    @State private var isTorchOn: Bool = false
    @State private var invalidToast: String?
    @State private var pastedURI: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                if !hasCamera {
                    noCameraFallbackView
                } else {
                    switch authorizationStatus {
                    case .authorized:
                        cameraScannerContent
                    case .notDetermined:
                        permissionPromptView
                    case .denied, .restricted:
                        permissionDeniedView
                    @unknown default:
                        noCameraFallbackView
                    }
                }
            }
            .navigationTitle("Scan Pairing QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if hasCamera && authorizationStatus == .authorized && deviceHasTorch {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            toggleTorch()
                        } label: {
                            Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                        .accessibilityLabel("Toggle Flashlight")
                    }
                }
            }
            .task {
                if hasCamera && authorizationStatus == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    authorizationStatus = granted ? .authorized : .denied
                }
            }
            .onDisappear {
                if isTorchOn {
                    setTorch(on: false)
                }
            }
        }
    }

    private var deviceHasTorch: Bool {
        AVCaptureDevice.default(for: .video)?.hasTorch == true
    }

    private var cameraScannerContent: some View {
        ZStack {
            QRCameraPreviewRepresentable(
                onCodeDetected: { rawValue in
                    handleDetectedCode(rawValue)
                }
            )
            .ignoresSafeArea()

            // Reticle overlay
            VStack(spacing: 24) {
                Spacer()
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.white.opacity(0.85), lineWidth: 3)
                    .frame(width: 240, height: 240)
                    .shadow(color: .black.opacity(0.5), radius: 8)

                Text("Point at the QR code shown in AcidScope on your Mac (Network tab).")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(.horizontal, 24)

                if let invalidToast {
                    Text(invalidToast)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.red.opacity(0.88), in: Capsule())
                        .transition(.opacity)
                }
                Spacer()
            }
        }
    }

    private var permissionPromptView: some View {
        ContentUnavailableView(
            "Camera Access Needed",
            systemImage: "camera.viewfinder",
            description: Text("Allow camera access to scan the AcidScope pairing QR code from your Mac.")
        )
    }

    private var permissionDeniedView: some View {
        VStack(spacing: 20) {
            ContentUnavailableView(
                "Camera Permission Denied",
                systemImage: "camera.fill",
                description: Text("Enable Camera access in Settings to scan QR codes, or paste a pairing link below.")
            )

            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)

            pasteURISection
                .padding(.horizontal)
        }
    }

    private var noCameraFallbackView: some View {
        ScrollView {
            VStack(spacing: 20) {
                ContentUnavailableView(
                    "Camera Unavailable",
                    systemImage: "qrcode.viewfinder",
                    description: Text("No camera was detected on this device. Paste an AcidScope pairing URI (acidscope://pair?…) to continue.")
                )
                pasteURISection
            }
            .padding()
        }
    }

    private var pasteURISection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pairing Link")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("acidscope://pair?id=…&host=…&port=8765&pin=…", text: $pastedURI)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.footnote, design: .monospaced))

            Button("Use Pasted QR Link") {
                handleDetectedCode(pastedURI)
            }
            .buttonStyle(.borderedProminent)
            .disabled(pastedURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if let invalidToast {
                Text(invalidToast)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func handleDetectedCode(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pairingURL = AcidScopePairingURL.parse(trimmed) else {
            withAnimation {
                invalidToast = "Not a valid AcidScope pairing QR code."
            }
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if invalidToast != nil {
                    withAnimation { invalidToast = nil }
                }
            }
            return
        }
        invalidToast = nil
        onScanned(pairingURL)
        dismiss()
    }

    private func toggleTorch() {
        let next = !isTorchOn
        setTorch(on: next)
        isTorchOn = next
    }

    private func setTorch(on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
        } catch {
            // Ignore torch errors on transient capture state
        }
    }
}

private struct QRCameraPreviewRepresentable: UIViewControllerRepresentable {
    let onCodeDetected: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onCodeDetected = onCodeDetected
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {
        uiViewController.onCodeDetected = onCodeDetected
    }
}

private final class CaptureSessionController: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.acidscope.ios.qr-session")

    private struct DelegateBox: @unchecked Sendable {
        let delegate: AVCaptureMetadataOutputObjectsDelegate
    }

    func configure(delegate: AVCaptureMetadataOutputObjectsDelegate) {
        let box = DelegateBox(delegate: delegate)
        queue.async { [self] in
            self.session.beginConfiguration()
            defer { self.session.commitConfiguration() }

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                return
            }
            self.session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard self.session.canAddOutput(output) else { return }
            self.session.addOutput(output)
            output.setMetadataObjectsDelegate(box.delegate, queue: .main)
            if output.availableMetadataObjectTypes.contains(.qr) {
                output.metadataObjectTypes = [.qr]
            }
        }
    }

    func start() {
        queue.async { [self] in
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeDetected: ((String) -> Void)?

    private let sessionController = CaptureSessionController()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var lastInvalidReportAt: Date = .distantPast
    private var hasSucceeded: Bool = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let layer = AVCaptureVideoPreviewLayer(session: sessionController.session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        sessionController.configure(delegate: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasSucceeded = false
        sessionController.start()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionController.stop()
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              readable.type == .qr,
              let value = readable.stringValue else {
            return
        }

        Task { @MainActor [weak self] in
            guard let self, !self.hasSucceeded else { return }
            if AcidScopePairingURL.parse(value) != nil {
                self.hasSucceeded = true
                self.onCodeDetected?(value)
            } else {
                let now = Date()
                if now.timeIntervalSince(self.lastInvalidReportAt) > 1.5 {
                    self.lastInvalidReportAt = now
                    self.onCodeDetected?(value)
                }
            }
        }
    }
}
