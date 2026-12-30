// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import AVFoundation
    import GlassCore
    import SwiftUI
    import VisionKit

    /// Live camera that reports the first QR code it is looking for, by default a connection link.
    struct CodeScanner: View {
        private enum Access {
            case unknown
            case granted
            case denied
            case unavailable
        }

        /// What to do when the camera does not start.
        var fallback = "Paste the link instead."
        var accepts: (String) -> Bool = { ConnectLink($0) != nil }
        let onCode: (String) -> Void
        @State private var access = Access.unknown

        var body: some View {
            Group {
                if !DataScannerViewController.isSupported {
                    ContentUnavailableView("No camera here", systemImage: "camera")
                } else {
                    switch access {
                    case .unknown: ProgressView()
                    case .granted:
                        Camera(accepts: accepts, onCode: onCode) { access = .unavailable }
                    case .denied:
                        ContentUnavailableView {
                            Label("Camera is off", systemImage: "camera")
                        } actions: {
                            if let settings = URL(string: UIApplication.openSettingsURLString) {
                                Link("Open Settings", destination: settings)
                            }
                        }
                    case .unavailable:
                        ContentUnavailableView(
                            "The camera did not start", systemImage: "camera",
                            description: Text(fallback))
                    }
                }
            }
            .task {
                guard DataScannerViewController.isSupported else { return }
                guard await AVCaptureDevice.requestAccess(for: .video) else {
                    access = .denied
                    return
                }
                // False before access is granted, and under Screen Time limits.
                access = DataScannerViewController.isAvailable ? .granted : .unavailable
            }
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let accepts: (String) -> Bool
        let onCode: (String) -> Void
        let onFailure: () -> Void

        func makeUIViewController(context: Context) -> ScannerHost {
            ScannerHost(accepts: accepts, onCode: onCode, onFailure: onFailure)
        }

        func updateUIViewController(_ host: ScannerHost, context: Context) {}
    }

    /// Scans only while on screen. A scanner that starts before it appears stays black.
    private final class ScannerHost: UIViewController, DataScannerViewControllerDelegate {
        private let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        private let accepts: (String) -> Bool
        private let onCode: (String) -> Void
        private let onFailure: () -> Void
        private var isDone = false

        init(
            accepts: @escaping (String) -> Bool, onCode: @escaping (String) -> Void,
            onFailure: @escaping () -> Void
        ) {
            self.accepts = accepts
            self.onCode = onCode
            self.onFailure = onFailure
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidLoad() {
            super.viewDidLoad()
            scanner.delegate = self
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !scanner.isScanning else { return }
            do {
                try scanner.startScanning()
            } catch {
                onFailure()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            scanner.stopScanning()
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
        ) {
            onFailure()
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for case .barcode(let code) in addedItems where !isDone {
                guard let text = code.payloadStringValue, accepts(text) else {
                    continue
                }
                isDone = true
                onCode(text)
            }
        }
    }
#endif
