@preconcurrency import AVFoundation
import os
import SwiftUI
import UIKit

struct QRScannerView: View {
    let onScan: (String) -> Void
    let title: String
    let deniedMessage: String
    let unavailableMessage: String
    let manualButtonTitle: String
    @Environment(\.dismiss) private var dismiss
    @State private var cameraPermission: AVAuthorizationStatus = .notDetermined
    /// Camera permission granted but the capture session could not be built
    /// (no device/input/output — Simulator, hardware fault, MDM policy).
    /// Without this the sheet stayed a silent black screen (#95).
    @State private var cameraSetupFailed = false

    init(
        title: String = L10n.tr("Scan QR Code"),
        deniedMessage: String = L10n.tr("VaultSync needs camera access to scan Syncthing Device ID QR codes. Please enable it in Settings."),
        unavailableMessage: String = L10n.tr("The camera could not be started on this device. Enter the Device ID manually instead — in Syncthing on your computer, choose Actions → Show ID."),
        manualButtonTitle: String = L10n.tr("Enter Device ID Manually"),
        onScan: @escaping (String) -> Void
    ) {
        self.title = title
        self.deniedMessage = deniedMessage
        self.unavailableMessage = unavailableMessage
        self.manualButtonTitle = manualButtonTitle
        self.onScan = onScan
    }

    var body: some View {
        NavigationStack {
            Group {
                switch cameraPermission {
                case .authorized:
                    if cameraSetupFailed {
                        cameraUnavailableView
                    } else {
                        CameraPreview(
                            onScan: { code in
                                onScan(code)
                                dismiss()
                            },
                            onSetupFailure: {
                                cameraSetupFailed = true
                            }
                        )
                        .ignoresSafeArea()
                    }
                case .denied, .restricted:
                    permissionDeniedView
                default:
                    requestingAccessView
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            checkPermission()
        }
    }

    @ViewBuilder
    private var requestingAccessView: some View {
        switch DesignRevision.current {
        case .classic:
            ProgressView(L10n.tr("Requesting camera access…"))
        case .next:
            ProgressView {
                Text(L10n.tr("Requesting camera access…"))
                    .foregroundStyle(Color.vaultSecondaryLabel)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.vaultBackground.ignoresSafeArea())
        }
    }

    @ViewBuilder
    private var permissionDeniedView: some View {
        switch DesignRevision.current {
        case .classic:
            classicPermissionDeniedView
        case .next:
            fallback(
                systemImage: "camera", title: Text(L10n.tr("Camera Access Required")), message: deniedMessage,
                button: openSettingsButton
            )
        }
    }

    @ViewBuilder
    private var cameraUnavailableView: some View {
        switch DesignRevision.current {
        case .classic:
            classicCameraUnavailableView
        case .next:
            fallback(
                systemImage: "video.slash", title: Text(L10n.tr("Camera Unavailable")), message: unavailableMessage,
                button: manualButton
            )
        }
    }

    // Both looks show these two. The kit's primary pair (#353): the system's
    // prominent style draws white on the lifted dark-mode teal, 2.2:1.
    private var openSettingsButton: some View {
        Button(L10n.tr("Open Settings")) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        .buttonStyle(.vault(.primary))
    }

    private var manualButton: some View {
        Button(manualButtonTitle) {
            dismiss()
        }
        .buttonStyle(.vault(.primary))
    }

    private var classicPermissionDeniedView: some View {
        VStack(spacing: VaultSpacing.l) {
            Image(systemName: "camera.fill")
                .font(.largeTitle)
                .imageScale(.large)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(L10n.tr("Camera Access Required"))
                .font(.title3.bold())

            Text(deniedMessage)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, VaultSpacing.xl)

            openSettingsButton
                .padding(.horizontal, VaultSpacing.xl)
        }
        .accessibilityElement(children: .contain)
    }

    private var classicCameraUnavailableView: some View {
        VStack(spacing: VaultSpacing.l) {
            Image(systemName: "video.slash.fill")
                .font(.largeTitle)
                .imageScale(.large)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(L10n.tr("Camera Unavailable"))
                .font(.title3.bold())

            Text(unavailableMessage)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, VaultSpacing.xl)

            manualButton
                .padding(.horizontal, VaultSpacing.xl)
        }
        .accessibilityElement(children: .contain)
    }

    /// The redesign's page for a scanner without a picture: like the other
    /// steps on the page's margin, with its one action below.
    private func fallback(
        systemImage: String, title: Text, message: String, button: some View
    ) -> some View {
        VaultPage {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(Color.vaultSecondaryLabel)
                .accessibilityHidden(true)
                .padding(.top, VaultSpacing.l)
            title
                .font(.vaultSectionHeader)
                .foregroundStyle(Color.vaultLabel)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.callout)
                .foregroundStyle(Color.vaultSecondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            button
                .padding(.top, VaultSpacing.s)
        }
        .accessibilityElement(children: .contain)
    }

    private func checkPermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    cameraPermission = granted ? .authorized : .denied
                }
            }
        } else {
            cameraPermission = status
        }
    }
}

// MARK: - Camera Preview (UIViewRepresentable)

private struct CameraPreview: UIViewRepresentable {
    let onScan: (String) -> Void
    let onSetupFailure: () -> Void

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView(onScan: onScan, onSetupFailure: onSetupFailure)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {}

}

private final class ScannerCoordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let onScan: (String) -> Void
    private let captureSession: AVCaptureSession
    private let didScan = OSAllocatedUnfairLock(initialState: false)

    init(onScan: @escaping (String) -> Void, captureSession: AVCaptureSession) {
        self.onScan = onScan
        self.captureSession = captureSession
        super.init()
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue,
              !value.isEmpty else { return }
        let shouldHandle = didScan.withLock { scanned -> Bool in
            if scanned { return false }
            scanned = true
            return true
        }
        guard shouldHandle else { return }

        captureSession.stopRunning()
        DispatchQueue.main.async { [onScan] in
            onScan(value)
        }
    }
}

private final class CameraPreviewUIView: UIView {
    private nonisolated(unsafe) let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "eu.vaultsync.qr-scanner", qos: .userInitiated)
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var coordinator: ScannerCoordinator?

    private let onSetupFailure: () -> Void

    init(onScan: @escaping (String) -> Void, onSetupFailure: @escaping () -> Void) {
        self.onSetupFailure = onSetupFailure
        super.init(frame: .zero)
        coordinator = ScannerCoordinator(onScan: onScan, captureSession: captureSession)
        setupCamera()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func setupCamera() {
        // Report asynchronously: setupCamera runs inside makeUIView, and the
        // callback mutates SwiftUI @State — mutating state mid-view-update is
        // undefined, so the failure surfaces on the next runloop turn.
        func reportFailure() {
            DispatchQueue.main.async { [onSetupFailure] in onSetupFailure() }
        }

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            reportFailure()
            return
        }
        captureSession.addInput(input)

        let metadataOutput = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(metadataOutput) else {
            reportFailure()
            return
        }
        captureSession.addOutput(metadataOutput)
        metadataOutput.setMetadataObjectsDelegate(coordinator, queue: sessionQueue)
        metadataOutput.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: captureSession)
        preview.videoGravity = .resizeAspectFill
        layer.addSublayer(preview)
        previewLayer = preview

        sessionQueue.async { [captureSession] in
            captureSession.startRunning()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer?.frame = bounds
    }

    deinit {
        let session = captureSession
        if session.isRunning {
            session.stopRunning()
        }
    }
}
