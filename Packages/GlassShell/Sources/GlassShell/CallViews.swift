// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// The pictures of a call. The app makes them, because this package has no WebRTC.
    public struct CallVideo {
        let remote: @MainActor (_ source: CallSource, _ fills: Bool) -> AnyView
        let local: @MainActor () -> AnyView

        public init(
            remote: @escaping @MainActor (_ source: CallSource, _ fills: Bool) -> AnyView,
            local: @escaping @MainActor () -> AnyView
        ) {
            self.remote = remote
            self.local = local
        }
    }

    extension View {
        /// The running call over everything, or its pill over the chats, and whoever calls.
        func callLayer(_ model: ShellModel, video: CallVideo?) -> some View {
            modifier(CallLayer(model: model, video: video))
        }

        /// Every sheet needs its own, because an overlay on the root view stays below sheets.
        func incomingCalls(_ model: ShellModel) -> some View {
            overlay(alignment: .top) { IncomingCallBanner(model: model) }
        }
    }

    private struct CallLayer: ViewModifier {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let model: ShellModel
        let video: CallVideo?

        func body(content: Content) -> some View {
            content
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let calls = model.calls, let call = calls.active, calls.isMinimized,
                        !model.gate.isCovered
                    {
                        CallPill(calls: calls, call: call)
                    }
                }
                .overlay {
                    if let calls = model.calls, let call = calls.active, !calls.isMinimized {
                        CallScreen(model: model, calls: calls, call: call, video: video)
                            .environment(\.colorScheme, .dark)
                            .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .default, value: model.calls?.active?.id)
                .animation(reduceMotion ? nil : .default, value: model.calls?.isMinimized)
                .incomingCalls(model)
        }
    }

    // MARK: Incoming

    private struct IncomingCallBanner: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel

        var body: some View {
            VStack(spacing: Space.sm) {
                if let calls = model.calls, !model.gate.isCovered {
                    ForEach(calls.ringingHere) { panel($0, calls) }
                }
            }
            .padding(.horizontal, metrics.gutter)
            .padding(.vertical, Space.sm)
            .animation(.default, value: model.calls?.ringingHere)
        }

        private func panel(_ call: IncomingCall, _ calls: CallCenter) -> some View {
            ReflowingStack(spacing: Space.md) {
                HStack(spacing: Space.md) {
                    if !isAnonymous {
                        Avatar(model: model, peer: call.peer)
                    }
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(isAnonymous ? "Incoming call" : call.peer.name)
                            .font(.headline)
                            .growingLineLimit(1)
                            .privacySensitive()
                        Text(detail(call)).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                HStack(spacing: Space.md) { answers(call, calls) }
            }
            .padding(Space.md)
            .shellGlassSurface(in: .rect(cornerRadius: Radius.panel))
            .frame(maxWidth: metrics.readableWidth)
            .transition(
                reduceMotion ? AnyTransition.opacity : .move(edge: .top).combined(with: .opacity)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("call.incoming")
        }

        @ViewBuilder
        private func answers(_ call: IncomingCall, _ calls: CallCenter) -> some View {
            CallButton("Decline", symbol: "phone.down.fill", fill: .red, id: "decline") {
                calls.decline(call.id)
            }
            if offersCamera(call) {
                CallButton(
                    "Accept without camera", symbol: "phone.fill", id: "acceptAudio"
                ) {
                    calls.accept(call.id, withCamera: false)
                }
            }
            CallButton(
                "Accept", symbol: offersCamera(call) ? "video.fill" : "phone.fill",
                fill: .green, id: "accept"
            ) {
                calls.accept(call.id, withCamera: offersCamera(call))
            }
        }

        private var isAnonymous: Bool { model.gate.isLocked }

        private func offersCamera(_ call: IncomingCall) -> Bool {
            call.media == .video && !model.gate.isLocked
        }

        private func detail(_ call: IncomingCall) -> String {
            let kind = call.media == .video ? "Video call" : "Voice call"
            return call.isEncrypted ? kind : kind + ", not end-to-end encrypted"
        }
    }

    // MARK: Minimized

    private struct CallPill: View {
        let calls: CallCenter
        let call: ActiveCall

        var body: some View {
            Button {
                calls.isMinimized = false
            } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: call.isMuted ? "mic.slash.fill" : "phone.fill")
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    CallStatusText(call: call)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, Space.lg)
                .frame(minHeight: Space.touch)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .shellGlassSurface(in: .capsule, interactive: true)
            .padding(.vertical, Space.xs)
            .accessibilityHint("Shows the call")
            .accessibilityIdentifier("call.pill")
        }
    }

    // MARK: Active

    private struct CallScreen: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        let calls: CallCenter
        let call: ActiveCall
        let video: CallVideo?
        /// The whole picture, or one that covers the screen.
        @State private var fills = true

        var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()
                if model.gate.isCovered {
                    EmptyView()
                } else {
                    stage
                    if call.isCameraOn, showsPictures, let video {
                        CameraPreview(video: video, isMirrored: call.usesFrontCamera)
                    }
                    VStack(spacing: Space.md) {
                        header
                        Spacer(minLength: 0)
                        if call.phase == .confirming, !model.gate.isLocked { question }
                        if !call.isOver {
                            CallControls(calls: calls, call: call, isLocked: model.gate.isLocked)
                        }
                    }
                    .padding(.horizontal, metrics.gutter)
                    .padding(.vertical, Space.md)
                }
            }
            .onAppear(perform: hideKeyboard)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("call.screen")
        }

        /// Whoever finds a locked app can end the call, but not see who it is with.
        private var showsPictures: Bool { !model.gate.isLocked }

        @ViewBuilder
        private var stage: some View {
            if showsPictures, !call.isOver, call.hasPeerVideo, let video {
                let isScreen = call.peerSources.contains(.screen)
                video.remote(isScreen ? .screen : .camera, fills && !isScreen)
                    .ignoresSafeArea()
                    .onTapGesture { fills.toggle() }
                    .accessibilityLabel("Video of the other side")
                    .accessibilityIdentifier("call.remoteVideo")
            } else {
                VStack(spacing: Space.lg) {
                    if showsPictures {
                        Avatar(model: model, peer: call.peer, size: CallSize.avatar)
                    }
                    Text(name).font(.title2.weight(.semibold)).privacySensitive()
                    CallStatusText(call: call)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, metrics.gutter)
                .accessibilityElement(children: .combine)
            }
        }

        private var name: String { showsPictures ? call.peer.name : "Call" }

        private var header: some View {
            GlassEffectContainer(spacing: Space.sm) {
                HStack(spacing: Space.sm) {
                    Button("Back to chats", systemImage: "chevron.down") {
                        calls.isMinimized = true
                    }
                    .labelStyle(.iconOnly)
                    .controlSize(.large)
                    .shellGlassButton()
                    .barButton()
                    .accessibilityIdentifier("call.minimize")
                    Spacer(minLength: 0)
                    if let privacy = call.privacyLabel {
                        HStack(spacing: Space.xs) {
                            Image(
                                systemName: call.encryption == .endToEnd
                                    ? "lock.fill" : "lock.open.fill")
                            if call.hasPeerVideo { CallStatusText(call: call) }
                            Text(privacy)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(
                            call.encryption == .endToEnd
                                ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange)
                        )
                        .padding(.horizontal, Space.md)
                        .frame(minHeight: Space.touch)
                        .shellGlassSurface(in: .capsule)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("call.privacy")
                    }
                }
            }
        }

        private var question: some View {
            VStack(spacing: Space.md) {
                Text(
                    "Their app does not encrypt this call end to end. The connection is still "
                        + "encrypted between both devices."
                )
                .font(.subheadline)
                .multilineTextAlignment(.center)
                Button("Continue anyway") { calls.confirmUnencrypted(true) }
                    .rowButton(prominent: true)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("call.continue")
            }
            .padding(Space.lg)
            .frame(maxWidth: metrics.readableWidth)
            .shellGlassSurface(in: .rect(cornerRadius: Radius.panel))
        }
    }

    /// The state, and the length of the call once there is one. Only this view changes each second.
    private struct CallStatusText: View {
        let call: ActiveCall

        var body: some View {
            if call.phase == .connected, let start = call.connectedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text(CallClock.text(call.seconds(at: context.date)))
                        .monospacedDigit()
                        .accessibilityLabel("Call time")
                }
                .accessibilityIdentifier("call.duration")
            } else {
                Text(call.statusLabel).accessibilityIdentifier("call.status")
            }
        }
    }

    /// One capsule of glass. The buttons in it are not glass themselves.
    private struct CallControls: View {
        let calls: CallCenter
        let call: ActiveCall
        /// The camera can only be turned off then, because its picture is hidden.
        let isLocked: Bool

        var body: some View {
            HStack(spacing: Space.sm) {
                CallButton(
                    call.isMuted ? "Unmute" : "Mute",
                    symbol: call.isMuted ? "mic.slash.fill" : "mic.fill", isOn: call.isMuted,
                    size: CallSize.control, id: "mute"
                ) {
                    calls.setMuted(!call.isMuted)
                }
                if call.isCameraOn || !isLocked {
                    CallButton(
                        call.isCameraOn ? "Turn camera off" : "Turn camera on",
                        symbol: call.isCameraOn ? "video.fill" : "video.slash.fill",
                        isOn: call.isCameraOn, size: CallSize.control, id: "camera"
                    ) {
                        calls.setCamera(!call.isCameraOn)
                    }
                }
                if call.isCameraOn, !isLocked {
                    CallButton(
                        "Flip camera", symbol: "arrow.triangle.2.circlepath.camera.fill",
                        size: CallSize.control, id: "flip", action: calls.flipCamera)
                }
                RouteButton(calls: calls, call: call)
                CallButton(
                    "End call", symbol: "phone.down.fill", fill: .red, size: CallSize.control,
                    id: "end", action: calls.hangUp)
            }
            .padding(Space.sm)
            .shellGlassSurface(in: .capsule)
            .accessibilityElement(children: .contain)
        }
    }

    /// Turns the speaker on and off, or offers a choice when something else is connected.
    private struct RouteButton: View {
        let calls: CallCenter
        let call: ActiveCall

        var body: some View {
            if call.routes.count > 2 {
                Menu {
                    ForEach(call.routes) { route in
                        Button {
                            calls.select(route)
                        } label: {
                            Label(route.name, systemImage: route.symbol)
                            if route.id == call.route { Text("In use") }
                        }
                    }
                } label: {
                    CallSymbol(
                        name: call.currentRoute?.symbol ?? "speaker.wave.2.fill",
                        size: CallSize.control)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sound output")
                .accessibilityValue(call.currentRoute?.name ?? "")
                .accessibilityIdentifier("call.route")
            } else {
                let isOn = call.currentRoute?.kind == .speaker
                CallButton(
                    isOn ? "Turn speaker off" : "Turn speaker on", symbol: "speaker.wave.2.fill",
                    isOn: isOn, size: CallSize.control, id: "speaker"
                ) {
                    if let next = call.routes.first(where: { ($0.kind == .speaker) != isOn }) {
                        calls.select(next)
                    }
                }
                .disabled(call.routes.count < 2)
            }
        }
    }

    private struct CallSymbol: View {
        let name: String
        var fill: Color?
        var isOn = false
        var size = Space.touch

        var body: some View {
            Image(systemName: name)
                .font((size > Space.touch ? Font.title2 : .headline).weight(.semibold))
                .fixedSymbol()
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .background(background, in: .circle)
                .contentShape(.circle)
        }

        private var foreground: AnyShapeStyle {
            if fill != nil { return AnyShapeStyle(.white) }
            return isOn ? AnyShapeStyle(.canvas) : AnyShapeStyle(.primary)
        }

        private var background: AnyShapeStyle {
            if let fill { return AnyShapeStyle(fill) }
            return isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)
        }
    }

    private struct CallButton: View {
        let title: String
        let symbol: CallSymbol
        let id: String
        let action: () -> Void

        init(
            _ title: String, symbol: String, fill: Color? = nil, isOn: Bool = false,
            size: CGFloat = Space.touch, id: String, action: @escaping () -> Void
        ) {
            self.title = title
            self.symbol = CallSymbol(name: symbol, fill: fill, isOn: isOn, size: size)
            self.id = id
            self.action = action
        }

        var body: some View {
            Button(action: action) { symbol }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityIdentifier("call.\(id)")
        }
    }

    /// The camera of this device. It rests in a corner and follows the finger to another one.
    private struct CameraPreview: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let video: CallVideo
        let isMirrored: Bool
        @State private var corner = PreviewCorner.topTrailing
        @GestureState private var drag = CGSize.zero

        var body: some View {
            GeometryReader { proxy in
                let picture = metrics.callPreviewSize
                let rest = corner.center(of: picture, in: proxy.size, margin: Space.lg)
                video.local()
                    .scaleEffect(x: isMirrored ? -1 : 1)
                    .frame(width: picture.width, height: picture.height)
                    .clipShape(.rect(cornerRadius: Radius.card))
                    .position(x: rest.x + drag.width, y: rest.y + drag.height)
                    .gesture(
                        DragGesture()
                            .updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                let end = CGPoint(
                                    x: rest.x + value.predictedEndTranslation.width,
                                    y: rest.y + value.predictedEndTranslation.height)
                                corner = .nearest(to: end, in: proxy.size)
                            }
                    )
                    .animation(reduceMotion ? nil : .snappy, value: corner)
                    .animation(reduceMotion ? nil : .snappy, value: drag == .zero)
            }
            // The finger moves the picture, so left stays left in every language.
            .environment(\.layoutDirection, .leftToRight)
            // Clear of the bars above and below.
            .padding(.vertical, CallSize.control + Space.xl)
            .accessibilityLabel("Your camera")
            .accessibilityIdentifier("call.localVideo")
        }
    }

    // MARK: In the chat

    struct CallRow: View {
        let message: Message
        let record: CallRecord

        var body: some View {
            FittingStack(spacing: Space.sm) {
                Image(systemName: record.symbol(isOutgoing: message.isOutgoing))
                    .accessibilityHidden(true)
                Text(message.summary)
                Text(message.sentAt, format: .dateTime.hour().minute())
                    .foregroundStyle(.secondary)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(
                record.isMissed(isOutgoing: message.isOutgoing)
                    ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)
            )
            .padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("call.row.\(message.id)")
        }
    }
#endif
