import AVFoundation
import SwiftUI
import UIKit

/// The camera reading one QR code (AVFoundation's own reading, no library):
/// what the approvals screen scans another device's pairing code with.
/// The text read is handed on as it is; what it means is the core's.
struct QRScanner: UIViewControllerRepresentable {
    /// Whether this device has a camera to scan with: false on the
    /// simulator, where the button is not shown and a code is pasted.
    static var isAvailable: Bool {
        AVCaptureDevice.default(for: .video) != nil
    }

    /// The text of the first code read, or nil when the camera could not
    /// be used (refused, or none).
    let found: (String?) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        ScannerController(found: found)
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let found: (String?) -> Void
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "nl.deappje.app.qr-scanner")
        private var preview: AVCaptureVideoPreviewLayer?
        private var done = false

        init(found: @escaping (String?) -> Void) {
            self.found = found
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("made in code")
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted, self.configure() {
                        self.queue.async { self.session.startRunning() }
                    } else {
                        self.finish(nil)
                    }
                }
            }
        }

        /// The camera into the session, QR codes out of it.
        private func configure() -> Bool {
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return false }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
            output.metadataObjectTypes = [.qr]
            output.setMetadataObjectsDelegate(self, queue: .main)
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            return true
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            queue.async { [session] in
                if session.isRunning {
                    session.stopRunning()
                }
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = metadataObjects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            finish(text)
        }

        /// One answer, once.
        private func finish(_ text: String?) {
            guard !done else { return }
            done = true
            queue.async { [session] in
                if session.isRunning {
                    session.stopRunning()
                }
            }
            found(text)
        }
    }
}
