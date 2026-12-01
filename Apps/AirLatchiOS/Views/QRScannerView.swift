@preconcurrency import AVFoundation
import SwiftUI
import UIKit

private final class MetadataDelegateProxy: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let onCodeDetected: @MainActor @Sendable (String) -> Void
    private var didEmit = false

    init(onCodeDetected: @escaping @MainActor @Sendable (String) -> Void) {
        self.onCodeDetected = onCodeDetected
        super.init()
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !didEmit,
              let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              readable.type == .qr,
              let value = readable.stringValue,
              !value.isEmpty
        else {
            return
        }
        didEmit = true
        Task { @MainActor [onCodeDetected] in
            onCodeDetected(value)
        }
    }
}

/// Native AVFoundation QR code scanner with fallback messaging when camera access is unavailable.
struct QRScannerView: UIViewControllerRepresentable {
    let onScanned: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        QRScannerViewController(onScanned: onScanned, onCancel: onCancel)
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

@MainActor
final class QRScannerViewController: UIViewController {
    private let onScanned: (String) -> Void
    private let onCancel: () -> Void

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "app.sthfun.airlatch.ios.qrscanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var delegateProxy: MetadataDelegateProxy?

    init(onScanned: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.onScanned = onScanned
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureNavigationBar()
        checkCameraAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    private func configureNavigationBar() {
        title = String(localized: "Scan Mac QR Code")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(handleCancelTapped)
        )
    }

    @objc private func handleCancelTapped() {
        stopSession()
        onCancel()
    }

    private func checkCameraAndStart() {
        guard AVCaptureDevice.default(for: .video) != nil else {
            showFallbackMessage(String(localized: "Camera hardware is unavailable on this device. Paste the pairing link manually instead."))
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startCaptureSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if granted {
                        self.startCaptureSession()
                    } else {
                        self.showFallbackMessage(String(localized: "Camera permission was denied. Paste the pairing link manually or enable Camera in Settings."))
                    }
                }
            }
        case .denied, .restricted:
            showFallbackMessage(String(localized: "Camera permission is denied. Paste the pairing link manually or enable Camera in Settings."))
        @unknown default:
            showFallbackMessage(String(localized: "Camera is unavailable."))
        }
    }

    private func startCaptureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else {
            showFallbackMessage(String(localized: "Unable to access the camera input."))
            return
        }

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            showFallbackMessage(String(localized: "Unable to configure QR metadata scanner."))
            return
        }

        let proxy = MetadataDelegateProxy { [weak self] code in
            self?.stopSession()
            self?.onScanned(code)
        }
        delegateProxy = proxy

        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(proxy, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview

        let captureSession = session
        sessionQueue.async {
            captureSession.startRunning()
        }
    }

    private func stopSession() {
        let captureSession = session
        sessionQueue.async {
            if captureSession.isRunning {
                captureSession.stopRunning()
            }
        }
    }

    private func showFallbackMessage(_ text: String) {
        let label = UILabel()
        label.text = text
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }
}
