// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import GlassShell
import SwiftUI
@preconcurrency import WebRTC

extension CallVideo {
    /// Pictures of the running call, which only WebRTC can draw.
    @MainActor
    init(engine: WebRTCCallEngine) {
        self.init(
            remote: { source, fills in
                AnyView(VideoSurface(engine: engine, source: source, fills: fills).id(source))
            },
            local: { AnyView(VideoSurface(engine: engine, source: nil, fills: true)) })
    }
}

/// Nil shows the camera of this device.
private struct VideoSurface: UIViewRepresentable {
    let engine: WebRTCCallEngine
    let source: CallSource?
    let fills: Bool

    func makeCoordinator() -> Coordinator { Coordinator(engine: engine, source: source) }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.backgroundColor = .black
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {
        view.videoContentMode = fills ? .scaleAspectFill : .scaleAspectFit
    }

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: Coordinator) {
        coordinator.detach(view)
    }

    @MainActor
    final class Coordinator {
        private let engine: WebRTCCallEngine
        private let source: CallSource?

        init(engine: WebRTCCallEngine, source: CallSource?) {
            self.engine = engine
            self.source = source
        }

        func attach(_ view: RTCMTLVideoView) {
            if let source { engine.show(source, in: view) } else { engine.showCamera(in: view) }
        }

        func detach(_ view: RTCMTLVideoView) {
            if let source { engine.hide(source, in: view) } else { engine.hideCamera(in: view) }
        }
    }
}
