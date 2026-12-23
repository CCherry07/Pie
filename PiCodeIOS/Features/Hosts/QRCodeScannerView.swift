//
//  QRCodeScannerView.swift
//  PiCodeIOS
//
//  Native AVFoundation QR scanner for `pie-pair://v1` URIs with graceful
//  fallback on iOS Simulator or when camera access is unavailable.
//

@preconcurrency import AVFoundation
import SwiftUI
import UIKit

struct QRCodeScannerView: View {
    var onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var cameraError: String?

    var body: some View {
        let _ = locale
        NavigationStack {
            ZStack {
                if let cameraError {
                    ContentUnavailableView {
                        Label("Camera Unavailable", systemImage: "camera.fill")
                    } description: {
                        Text(cameraError)
                    } actions: {
                        Button("Close") { dismiss() }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    QRScannerRepresentable(
                        onCodeScanned: { code in
                            let generator = UINotificationFeedbackGenerator()
                            generator.notificationOccurred(.success)
                            onScanned(code)
                            dismiss()
                        },
                        onFailure: { message in
                            cameraError = message
                        }
                    )
                    .ignoresSafeArea()

                    VStack {
                        Spacer()
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(.white.opacity(0.9), lineWidth: 2.5)
                            .frame(width: 240, height: 240)
                            .background(.clear)
                        Spacer()
                        Text("Point at the QR code from `pi daemon pair --device`")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.65), in: Capsule())
                            .padding(.bottom, 36)
                    }
                }
            }
            .navigationTitle("Scan Pairing QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    var onCodeScanned: (String) -> Void
    var onFailure: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let controller = QRScannerViewController()
        controller.onCodeScanned = onCodeScanned
        controller.onFailure = onFailure
        return controller
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRMetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let onCode: @Sendable (String) -> Void

    init(onCode: @escaping @Sendable (String) -> Void) {
        self.onCode = onCode
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = first.stringValue,
              !value.isEmpty else {
            return
        }
        onCode(value)
    }
}

private final class SendableCaptureSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
}

private final class QRScannerViewController: UIViewController {
    var onCodeScanned: ((String) -> Void)?
    var onFailure: ((String) -> Void)?

    private let sessionBox = SendableCaptureSessionBox()
    private let sessionQueue = DispatchQueue(label: "com.pi-rs.pie.qr-capture")
    private var metadataRelay: QRMetadataRelay?
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasDeliveredCode = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureCaptureSession()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopCaptureSession()
    }

    private func stopCaptureSession() {
        let box = sessionBox
        sessionQueue.async {
            if box.session.isRunning {
                box.session.stopRunning()
            }
        }
    }

    private func configureCaptureSession() {
        #if targetEnvironment(simulator)
        onFailure?(IOSL10n.string("Camera scanning requires a physical iPhone or iPad. Paste a `pie-pair://v1` URI or enter the host URL and 6-digit code instead."))
        return
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if granted {
                        self?.startSession()
                    } else {
                        self?.onFailure?(IOSL10n.string("Camera permission was denied. Enable camera access in Settings or paste the pairing URI manually."))
                    }
                }
            }
        default:
            onFailure?(IOSL10n.string("Camera permission is disabled in Settings. Paste the `pie-pair://v1` URI or enter the 6-digit code manually."))
        }
        #endif
    }

    private func startSession() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            onFailure?(IOSL10n.string("No camera is available on this device."))
            return
        }
        do {
            let session = sessionBox.session
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                onFailure?(IOSL10n.string("Unable to initialize camera input."))
                return
            }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                onFailure?(IOSL10n.string("Unable to attach QR metadata output."))
                return
            }
            session.addOutput(output)

            let relay = QRMetadataRelay { [weak self] code in
                Task { @MainActor [weak self] in
                    self?.handleDetectedCode(code)
                }
            }
            self.metadataRelay = relay
            output.setMetadataObjectsDelegate(relay, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            self.previewLayer = preview

            let box = sessionBox
            sessionQueue.async {
                box.session.startRunning()
            }
        } catch {
            onFailure?(error.localizedDescription)
        }
    }

    private func handleDetectedCode(_ code: String) {
        guard !hasDeliveredCode else { return }
        hasDeliveredCode = true
        stopCaptureSession()
        onCodeScanned?(code)
    }
}
