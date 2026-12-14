//
//  QRScannerView.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import AVFoundation
import SwiftUI

/// Reads a scan link from a QR code with the camera, or from a pasted link. Shared by both roles: it only reads
/// the link (`ScanLink.parse`); what happens next is up to the screen using it.
///
/// The camera asks for permission the first time. If it's refused, the screen says so and offers a button to the
/// app's page in the Settings app; with no camera (the Simulator) only pasting is offered.
struct QRScannerView: View {
    /// One or two sentences above the camera, e.g. "Scan the QR code your doctor shows you."
    let instructions: String
    let onLink: (ScanLink) -> Void

    @State private var pasted = ""
    @State private var invalidMessage: String?
    @State private var cameraState = CameraState.current
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text(instructions)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                camera
                pasteSection
            }
            .padding(Theme.Spacing.m)
        }
        .background(Theme.background)
        .task {
            if cameraState == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                cameraState = .current
            }
        }
        // Coming back from the Settings app, camera access may have been turned on.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { cameraState = .current }
        }
    }

    // MARK: Camera

    @ViewBuilder
    private var camera: some View {
        switch cameraState {
        case .ready:
            QRCameraView { code in read(code) }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
                .overlay(alignment: .bottom) {
                    Text("Point the camera at the QR code")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, Theme.Spacing.m)
                        .padding(.vertical, Theme.Spacing.s)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(Theme.Spacing.m)
                }
                .accessibilityElement()
                .accessibilityLabel("Camera. Point it at the QR code.")
        case .notDetermined:
            ProgressView("Asking to use the camera…")
                .frame(maxWidth: .infinity, minHeight: 200)
        case .denied:
            ContentUnavailableView {
                Label("Camera access is off", systemImage: "camera")
            } description: {
                Text("To scan QR codes, turn on Camera for HoloRepository in the Settings app. Or paste the link below.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Opens HoloRepository's page in the Settings app, to turn on the camera.")
            }
            .cardStyle()
        case .unavailable:
            cameraNote("No camera", systemImage: "camera",
                       text: "This device has no camera (the Simulator doesn't). Paste the link below instead.")
        case .notConfigured:
            cameraNote("Camera not set up", systemImage: "camera",
                       text: "This build has no camera usage description (NSCameraUsageDescription), so it can't scan. Paste the link below instead.")
        }
    }

    private func cameraNote(_ title: String, systemImage: String, text: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(text)
        }
        .cardStyle()
    }

    // MARK: Paste

    private var pasteSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Or paste a link")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Link or scan ID", text: $pasted, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { read(pasted) }
                .accessibilityLabel("Link or scan ID")
            HStack(spacing: Theme.Spacing.s) {
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    pasted = text
                    read(text)
                }
                Spacer()
                Button("Open") { read(pasted) }
                    .buttonStyle(.borderedProminent)
                    .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .frame(minHeight: 44)
            }
            if let invalidMessage {
                Label(invalidMessage, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
            }
            Text("A link looks like holorepository://record/… or the server's address followed by /records/… .")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private func read(_ text: String) {
        guard let link = ScanLink.parse(text) else {
            invalidMessage = "That isn't a HoloRepository scan link."
            return
        }
        invalidMessage = nil
        onLink(link)
    }
}

/// Whether the camera can be used for scanning.
enum CameraState: Equatable {
    case ready, notDetermined, denied, unavailable, notConfigured

    static var current: CameraState {
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else { return .notConfigured }
        guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .ready
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }
}

// MARK: - Camera preview

/// The camera feed, reporting each QR code it reads. A code held in view is reported once; moving it away for a
/// few seconds lets it be scanned again (e.g. after the server couldn't be reached).
private struct QRCameraView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraController {
        let controller = QRCameraController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: QRCameraController, context: Context) {
        controller.onCode = onCode
    }
}

private final class QRCameraController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?

    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var lastCode: String?
    private var lastCodeTime = Date.distantPast

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        previewLayer = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        lastCode = nil
        let session = session
        DispatchQueue.global(qos: .userInitiated).async {
            if !session.isRunning { session.startRunning() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let session = session
        DispatchQueue.global(qos: .userInitiated).async {
            if session.isRunning { session.stopRunning() }
        }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        let code = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }.first
        MainActor.assumeIsolated {
            guard let code else { return }
            // While the same code stays in view it's reported once; after 3 s out of view it's read again.
            let isRepeat = code == lastCode && Date.now.timeIntervalSince(lastCodeTime) < 3
            lastCode = code
            lastCodeTime = .now
            guard !isRepeat else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCode?(code)
        }
    }
}

#Preview {
    NavigationStack {
        QRScannerView(instructions: "Scan the QR code your doctor shows you.") { _ in }
            .navigationTitle("Scan QR")
    }
    .tint(Theme.doctorAccent)
}
