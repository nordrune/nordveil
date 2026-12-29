// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import AVFoundation
    import GlassCore
    import SwiftUI
    import VisionKit

    /// Live camera that reports the first QR code holding a connection link.
    struct CodeScanner: View {
        private enum Access {
            case unknown
            case granted
            case denied
        }

        let onLink: (String) -> Void
        @State private var access = Access.unknown

        var body: some View {
            Group {
                if !DataScannerViewController.isSupported {
                    ContentUnavailableView("No camera here", systemImage: "camera")
                } else {
                    switch access {
                    case .unknown: ProgressView()
                    case .granted: Camera(onLink: onLink)
                    case .denied:
                        ContentUnavailableView {
                            Label("Camera is off", systemImage: "camera")
                        } actions: {
                            if let settings = URL(string: UIApplication.openSettingsURLString) {
                                Link("Open Settings", destination: settings)
                            }
                        }
                    }
                }
            }
            .task {
                access = await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
            }
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let onLink: (String) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(onLink: onLink) }

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let scanner = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
            scanner.delegate = context.coordinator
            return scanner
        }

        func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
            if !scanner.isScanning { try? scanner.startScanning() }
        }

        static func dismantleUIViewController(
            _ scanner: DataScannerViewController, coordinator: Coordinator
        ) {
            scanner.stopScanning()
        }

        @MainActor
        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            private let onLink: (String) -> Void
            private var isDone = false

            init(onLink: @escaping (String) -> Void) {
                self.onLink = onLink
            }

            func dataScanner(
                _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                allItems: [RecognizedItem]
            ) {
                for case .barcode(let code) in addedItems where !isDone {
                    guard let text = code.payloadStringValue, ConnectLink(text) != nil else {
                        continue
                    }
                    isDone = true
                    onLink(text)
                }
            }
        }
    }
#endif
