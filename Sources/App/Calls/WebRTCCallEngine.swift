// SPDX-License-Identifier: AGPL-3.0-only
// The order of the transceivers, the codec choice, the muting of senders without a track, and the
// ICE timing follow WebRTCClient.swift of SimpleX Chat for iOS, so that both apps can call each
// other. Copyright (c) 2023 SimpleX Chat. All rights reserved. Licensed under AGPL-3.0.
import AVFoundation
import CoreBridge
import Foundation
import GlassCore
@preconcurrency import WebRTC

/// One WebRTC connection at a time. The core encrypts every frame before WebRTC sees it.
@MainActor
final class WebRTCCallEngine: CallEngine {
    typealias MakeFrames = @Sendable (CallKey) async throws -> MediaFrames

    /// The places of the four tracks in every session, in this order.
    fileprivate enum Track: String, CaseIterable {
        case microphone = "0"
        case camera = "1"
        case screenAudio = "2"
        case screen = "3"

        var type: RTCRtpMediaType {
            self == .microphone || self == .screenAudio ? .audio : .video
        }
        var stream: String {
            self == .microphone || self == .camera ? "micCamera" : "screenAudioVideo"
        }
        var source: CallSource? {
            switch self {
            case .microphone: .microphone
            case .camera: .camera
            case .screen: .screen
            case .screenAudio: nil
            }
        }
    }

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: VP8Encoders(), decoderFactory: VP8Decoders())
    }()

    private let audio: CallAudio
    private let makeFrames: MakeFrames
    private var session: Session?
    /// Views that show the other side, by what they show.
    private var remoteViews: [CallSource: [any RTCVideoRenderer]] = [:]
    private var localViews: [any RTCVideoRenderer] = []

    init(audio: CallAudio, makeFrames: @escaping MakeFrames) {
        self.audio = audio
        self.makeFrames = makeFrames
    }

    /// Everything that belongs to one call.
    @MainActor
    private final class Session {
        let id: UUID
        let report: @MainActor (CallEngineEvent) -> Void
        let audioTrack: RTCAudioTrack
        var camera: CameraFeed?
        /// What the user wants, also while iOS still asks for the camera.
        var wantsCamera: Bool
        var isMuted = false
        var usesFrontCamera = true
        var connection: RTCPeerConnection?
        /// WebRTC holds its delegate weakly.
        var observer: ConnectionObserver?
        var guards: FrameGuards?
        /// Found since they were last sent.
        var found: [IceCandidate] = []
        var trickle: Task<Void, Never>?
        var watch: Task<Void, Never>?

        init(
            id: UUID, audioTrack: RTCAudioTrack, wantsCamera: Bool,
            report: @escaping @MainActor (CallEngineEvent) -> Void
        ) {
            self.id = id
            self.audioTrack = audioTrack
            self.wantsCamera = wantsCamera
            self.report = report
        }

        func takeFound() -> [IceCandidate] {
            defer { found = [] }
            return found
        }

        func close() {
            trickle?.cancel()
            watch?.cancel()
            camera?.stop()
            connection?.delegate = nil
            connection?.close()
            (connection, observer, guards, camera) = (nil, nil, nil, nil)
        }
    }

    // MARK: Start and end

    func prepare(
        _ id: UUID, media: CallMedia, usesSystem: Bool,
        report: @escaping @MainActor (CallEngineEvent) -> Void
    ) async throws {
        session?.close()
        let source = Self.factory.audioSource(
            with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let session = Session(
            id: id, audioTrack: Self.factory.audioTrack(with: source, trackId: "audio0"),
            wantsCamera: media == .video, report: report)
        // Before iOS asks, so that the controls and the end of the call find it.
        self.session = session
        guard await AVAudioApplication.requestRecordPermission() else {
            throw VoiceFailure.microphoneOff
        }
        _ = try current(id)
        audio.open(isVideo: media == .video, usesSystem: usesSystem) { [weak session] in
            session?.report(.routes($0, current: $1))
        }
        await openCamera(session)
        _ = try current(id)
    }

    func stop(_ id: UUID) {
        guard let session, session.id == id else { return }
        self.session = nil
        session.close()
        audio.close()
    }

    /// Throws for a call that has ended while its step was waiting.
    private func current(_ id: UUID) throws -> Session {
        guard let session, session.id == id else { throw CancellationError() }
        return session
    }

    private func connected(_ id: UUID) throws -> (Session, RTCPeerConnection) {
        let session = try current(id)
        guard let connection = session.connection else { throw CallEngineProblem.notStarted }
        return (session, connection)
    }

    // MARK: Sessions

    func makeOffer(_ id: UUID, setup: CallSetup) async throws -> CallSessionData {
        let (session, connection) = try await open(id, setup)
        for track in Track.allCases {
            let options = RTCRtpTransceiverInit()
            options.streamIds = [track.stream]
            if let media = localTrack(track, of: session) {
                connection.addTransceiver(with: media, init: options)
            } else {
                connection.addTransceiver(of: track.type, init: options)
            }
        }
        silenceEmptySenders(of: connection)
        let offer = try await connection.makeLocalOffer()
        _ = try current(id)
        // The transceivers had no place to find them by until now.
        replace(.microphone, of: session)
        replace(.camera, of: session)
        session.guards?.protectSenders(of: connection)
        return (offer, try await firstCandidates(id))
    }

    func answer(
        _ id: UUID, offer: SessionDescription, candidates: [IceCandidate], setup: CallSetup
    ) async throws -> CallSessionData {
        let (session, connection) = try await open(id, setup)
        try await connection.setRemote(offer)
        _ = try current(id)
        if connection.transceivers.count > 2 {
            for transceiver in connection.transceivers {
                if let track = Track(rawValue: transceiver.mid) {
                    transceiver.sender.track = localTrack(track, of: session)
                }
                transceiver.setDirection(.sendRecv, error: nil)
            }
        } else {
            addTracksForOldApp(session, connection)
        }
        silenceEmptySenders(of: connection)
        session.guards?.protectSenders(of: connection)
        let answer = try await connection.makeLocalAnswer()
        _ = try current(id)
        // The answer can have made new senders.
        session.guards?.protectSenders(of: connection)
        connection.addRemote(candidates)
        return (answer, try await firstCandidates(id))
    }

    /// Apps from before screen sharing offer only the first two tracks. A sender without a track
    /// could not be turned on later, so the camera gets an empty one.
    private func addTracksForOldApp(_ session: Session, _ connection: RTCPeerConnection) {
        connection.add(session.audioTrack, streamIds: [Track.microphone.stream])
        let camera =
            session.camera?.track
            ?? Self.factory.videoTrack(with: Self.factory.videoSource(), trackId: "video0")
        let sender = connection.add(camera, streamIds: [Track.camera.stream])
        if session.camera == nil { sender?.track = nil }
        for transceiver in connection.transceivers {
            transceiver.setDirection(.sendRecv, error: nil)
        }
    }

    func finish(
        _ id: UUID, answer: SessionDescription, candidates: [IceCandidate]
    ) async throws {
        let (_, connection) = try connected(id)
        guard connection.signalingState == .haveLocalOffer else { return }
        try await connection.setRemote(answer)
        _ = try current(id)
        connection.addRemote(candidates)
    }

    func add(_ id: UUID, candidates: [IceCandidate]) async throws {
        try connected(id).1.addRemote(candidates)
    }

    func restart(_ id: UUID) async throws -> CallSessionData? {
        let (_, connection) = try connected(id)
        guard connection.signalingState == .stable else { return nil }
        let offer = try await connection.makeLocalOffer(restartsIce: true)
        return (offer, try await firstCandidates(id))
    }

    /// Only the side that made the first offer restarts, so two of them never collide.
    func applyRestart(
        _ id: UUID, _ description: SessionDescription, candidates: [IceCandidate]
    ) async throws -> CallSessionData? {
        let (_, connection) = try connected(id)
        switch description.type {
        case .offer where connection.localDescription?.type != .offer:
            try await connection.setRemote(description)
            let answer = try await connection.makeLocalAnswer()
            _ = try current(id)
            connection.addRemote(candidates)
            return (answer, try await firstCandidates(id))
        case .answer where connection.signalingState == .haveLocalOffer:
            try await connection.setRemote(description)
            _ = try current(id)
            connection.addRemote(candidates)
            return nil
        default:
            return nil
        }
    }

    private func open(
        _ id: UUID, _ setup: CallSetup
    ) async throws -> (Session, RTCPeerConnection) {
        // Before the connection exists, so a call never starts without its encryption.
        let guards: FrameGuards? =
            if let key = setup.key { FrameGuards(frames: try await makeFrames(key)) } else { nil }
        let session = try current(id)
        guard session.connection == nil else { throw CallEngineProblem.notStarted }
        let configuration = RTCConfiguration()
        configuration.iceServers = setup.servers.map {
            $0.isRelay
                ? RTCIceServer(
                    urlStrings: [$0.url], username: $0.username, credential: $0.credential)
                : RTCIceServer(urlStrings: [$0.url])
        }
        configuration.sdpSemantics = .unifiedPlan
        configuration.continualGatheringPolicy = .gatherContinually
        configuration.iceTransportPolicy = setup.relaysOnly ? .relay : .all
        // Their answer travels as a message, which can take a while.
        configuration.iceInactiveTimeout = 30_000
        let observer = ConnectionObserver { [weak self] change in
            Task { @MainActor [weak self] in self?.connectionDidChange(id, change) }
        }
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: ["DtlsSrtpKeyAgreement": kRTCMediaConstraintsValueTrue])
        guard
            let connection = Self.factory.peerConnection(
                with: configuration, constraints: constraints, delegate: observer)
        else { throw CallEngineProblem.notStarted }
        session.guards = guards
        session.observer = observer
        session.connection = connection
        return (session, connection)
    }

    // MARK: Candidates

    private static let firstWait = (step: Duration.milliseconds(150), count: 5)
    private static let laterWait = (step: Duration.milliseconds(1_500), count: 8)

    /// The ones that are found at once go with the session, and the others follow.
    private func firstCandidates(_ id: UUID) async throws -> [IceCandidate] {
        for _ in 0..<Self.firstWait.count {
            try await Task.sleep(for: Self.firstWait.step)
            if try connected(id).1.iceGatheringState == .complete { break }
        }
        let (session, _) = try connected(id)
        session.trickle?.cancel()
        session.trickle = Task { [weak session] in
            for _ in 0..<Self.laterWait.count {
                try? await Task.sleep(for: Self.laterWait.step)
                guard !Task.isCancelled, let session else { return }
                let found = session.takeFound()
                if !found.isEmpty { session.report(.candidates(found)) }
            }
        }
        return session.takeFound()
    }

    // MARK: What WebRTC reports

    private func connectionDidChange(_ id: UUID, _ change: ConnectionObserver.Change) {
        guard let session, session.id == id, let connection = session.connection else { return }
        switch change {
        case .candidate(let candidate): session.found.append(candidate)
        case .receiving: attachRemoteViews()
        case .ice(.checking): session.guards?.protectReceivers(of: connection)
        case .ice(.connected), .ice(.completed):
            session.report(.link(.connected))
            guard session.watch == nil else { break }
            // WebRTC sets up the audio session itself when the sound starts.
            audio.reapply()
            watch(session)
        case .ice(.disconnected): session.report(.link(.interrupted))
        case .ice(.failed): session.report(.link(.failed))
        case .ice: break
        }
    }

    /// WebRTC does not say when the other side turns something off. Its packets stop.
    private func watch(_ session: Session) {
        session.watch = Task { [weak session] in
            var activity = MediaActivity()
            var isRelayed: Bool?
            while !Task.isCancelled, let connection = session?.connection {
                let traffic = await connection.traffic()
                guard !Task.isCancelled, let session else { return }
                for (source, isActive) in activity.update(traffic.bytes) {
                    session.report(.peer(source, isActive))
                }
                if let next = traffic.isRelayed, next != isRelayed {
                    isRelayed = next
                    session.report(.isRelayed(next))
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Controls

    private func localTrack(_ track: Track, of session: Session) -> RTCMediaStreamTrack? {
        switch track {
        case .microphone: session.isMuted ? nil : session.audioTrack
        case .camera: session.camera?.track
        case .screenAudio, .screen: nil
        }
    }

    /// WebRTC starts the stream of an audio sender that has no track too, and sends the microphone
    /// on it. So only senders with a track may be active.
    private func silenceEmptySenders(of connection: RTCPeerConnection) {
        for transceiver in connection.transceivers where transceiver.mediaType == .audio {
            let sender = transceiver.sender
            let isActive = sender.track != nil
            let parameters = sender.parameters
            guard parameters.encodings.contains(where: { $0.isActive != isActive }) else {
                continue
            }
            parameters.encodings.forEach { $0.isActive = isActive }
            sender.parameters = parameters
        }
    }

    private func replace(_ track: Track, of session: Session) {
        guard let connection = session.connection else { return }
        connection.transceivers.first { $0.mid == track.rawValue }?.sender.track =
            localTrack(track, of: session)
        silenceEmptySenders(of: connection)
    }

    func setMuted(_ id: UUID, _ isMuted: Bool) {
        guard let session = try? current(id) else { return }
        session.isMuted = isMuted
        session.audioTrack.isEnabled = !isMuted
        replace(.microphone, of: session)
    }

    func setCamera(_ id: UUID, _ isOn: Bool) {
        guard let session = try? current(id) else { return }
        session.wantsCamera = isOn
        guard isOn else { return closeCamera(session) }
        Task {
            await openCamera(session)
            guard (try? current(id)) != nil else { return session.close() }
            replace(.camera, of: session)
        }
    }

    func flipCamera(_ id: UUID, toFront isFront: Bool) {
        guard let session = try? current(id), session.usesFrontCamera != isFront else { return }
        session.usesFrontCamera = isFront
        session.camera?.start(front: isFront)
    }

    func select(_ id: UUID, route: CallRoute.ID) { audio.select(route) }

    private func openCamera(_ session: Session) async {
        guard session.wantsCamera, session.camera == nil else { return }
        let isAllowed = await AVCaptureDevice.requestAccess(for: .video)
        // Turned off or opened by a later request in the meantime.
        guard self.session === session, session.wantsCamera, session.camera == nil else { return }
        let camera = CameraFeed(factory: Self.factory)
        guard isAllowed, camera.start(front: session.usesFrontCamera) else {
            session.wantsCamera = false
            return session.report(.cameraUnavailable)
        }
        session.camera = camera
        localViews.forEach(camera.track.add)
    }

    private func closeCamera(_ session: Session) {
        session.camera?.stop()
        session.camera = nil
        replace(.camera, of: session)
    }

    // MARK: Views

    func show(_ source: CallSource, in view: any RTCVideoRenderer) {
        remoteViews[source, default: []].append(view)
        remoteTrack(source)?.add(view)
    }

    func hide(_ source: CallSource, in view: any RTCVideoRenderer) {
        remoteViews[source]?.removeAll { $0 === view }
        remoteTrack(source)?.remove(view)
    }

    func showCamera(in view: any RTCVideoRenderer) {
        localViews.append(view)
        session?.camera?.track.add(view)
    }

    func hideCamera(in view: any RTCVideoRenderer) {
        localViews.removeAll { $0 === view }
        session?.camera?.track.remove(view)
    }

    private func remoteTrack(_ source: CallSource) -> RTCVideoTrack? {
        session?.connection?.transceivers
            .first { Track(rawValue: $0.mid)?.source == source }?
            .receiver.track as? RTCVideoTrack
    }

    /// Adding a view twice changes nothing.
    private func attachRemoteViews() {
        for (source, views) in remoteViews {
            guard let track = remoteTrack(source) else { continue }
            views.forEach(track.add)
        }
    }
}

enum CallEngineProblem: LocalizedError {
    case notStarted
    case refused

    var errorDescription: String? { "The call could not be connected." }
}

// MARK: - Camera

@MainActor
private final class CameraFeed {
    /// Upstream's limits: a portrait picture of 720p, and 24 pictures a second.
    private static let height: Int32 = 1_280
    private static let smallest: Int32 = 480
    private static let frameRate = 24.0

    let track: RTCVideoTrack
    private let capturer: RTCCameraVideoCapturer

    init(factory: RTCPeerConnectionFactory) {
        let source = factory.videoSource()
        track = factory.videoTrack(with: source, trackId: "video0")
        capturer = RTCCameraVideoCapturer(delegate: source)
    }

    /// False without a camera, as in the Simulator.
    @discardableResult
    func start(front: Bool) -> Bool {
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard
            let device = devices.first(where: { $0.position == (front ? .front : .back) })
                ?? devices.first
        else { return false }
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        let height = { (format: AVCaptureDevice.Format) in
            CMVideoFormatDescriptionGetDimensions(format.formatDescription).height
        }
        guard
            let format = formats.first(where: { height($0) == Self.height })
                ?? formats.first(where: { (Self.smallest..<Self.height).contains(height($0)) })
                ?? formats.first(where: { height($0) > Self.height }),
            let rate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max()
        else { return false }
        capturer.startCapture(with: device, format: format, fps: Int(min(Self.frameRate, rate)))
        return true
    }

    func stop() { capturer.stopCapture() }
}

// MARK: - WebRTC in terms of this app

/// Passes on what happens on WebRTC's own thread, as plain values.
private final class ConnectionObserver: NSObject, RTCPeerConnectionDelegate, Sendable {
    enum Change: Sendable {
        case candidate(IceCandidate)
        case ice(RTCIceConnectionState)
        case receiving
    }

    private let report: @Sendable (Change) -> Void

    init(report: @escaping @Sendable (Change) -> Void) { self.report = report }

    func peerConnection(_ connection: RTCPeerConnection, didChange state: RTCIceConnectionState) {
        report(.ice(state))
    }
    func peerConnection(_ connection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        report(
            .candidate(
                IceCandidate(
                    candidate: candidate.sdp, sdpMid: candidate.sdpMid,
                    sdpMLineIndex: Int(candidate.sdpMLineIndex))))
    }
    func peerConnection(
        _ connection: RTCPeerConnection, didStartReceivingOn transceiver: RTCRtpTransceiver
    ) { report(.receiving) }

    func peerConnection(_ connection: RTCPeerConnection, didChange state: RTCSignalingState) {}
    func peerConnection(_ connection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ connection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ connection: RTCPeerConnection) {}
    func peerConnection(_ connection: RTCPeerConnection, didChange state: RTCIceGatheringState) {}
    func peerConnection(
        _ connection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]
    ) {}
    func peerConnection(_ connection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

/// WebRTC answers on its own thread, so every handler here is `@Sendable` and only passes values on.
@MainActor
extension RTCPeerConnection {
    fileprivate struct Traffic: Sendable {
        var bytes: [CallSource: Int64] = [:]
        var isRelayed: Bool?
    }

    fileprivate func makeLocalOffer(restartsIce: Bool = false) async throws -> SessionDescription {
        let made: SessionDescription = try await withCheckedThrowingContinuation { continuation in
            offer(for: Self.constraints(restartsIce: restartsIce)) { @Sendable made, _ in
                continuation.resume(with: Self.result(made))
            }
        }
        try await setLocal(made)
        return made
    }

    fileprivate func makeLocalAnswer() async throws -> SessionDescription {
        let made: SessionDescription = try await withCheckedThrowingContinuation { continuation in
            answer(for: Self.constraints(restartsIce: false)) { @Sendable made, _ in
                continuation.resume(with: Self.result(made))
            }
        }
        try await setLocal(made)
        return made
    }

    private func setLocal(_ description: SessionDescription) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            setLocalDescription(RTCSessionDescription(description)) { @Sendable problem in
                continuation.resume(with: Self.result(problem))
            }
        }
    }

    fileprivate func setRemote(_ description: SessionDescription) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, any Error>) in
            setRemoteDescription(RTCSessionDescription(description)) { @Sendable problem in
                continuation.resume(with: Self.result(problem))
            }
        }
    }

    /// One that does not fit is skipped, because the others may do.
    fileprivate func addRemote(_ candidates: [IceCandidate]) {
        for candidate in candidates {
            add(
                RTCIceCandidate(
                    sdp: candidate.candidate,
                    sdpMLineIndex: Int32(clamping: candidate.sdpMLineIndex ?? 0),
                    sdpMid: candidate.sdpMid)
            ) { @Sendable _ in }
        }
    }

    fileprivate func traffic() async -> Traffic {
        await withCheckedContinuation { continuation in
            statistics { @Sendable report in
                continuation.resume(returning: Self.traffic(in: report))
            }
        }
    }

    /// WebRTC's errors can quote a session, so they are dropped.
    private nonisolated static func result(
        _ made: RTCSessionDescription?
    ) -> Result<SessionDescription, any Error> {
        guard let made, let kind = SessionDescription.Kind(made.type) else {
            return .failure(CallEngineProblem.refused)
        }
        return .success(SessionDescription(type: kind, sdp: made.sdp))
    }

    private nonisolated static func result(_ problem: (any Error)?) -> Result<Void, any Error> {
        problem == nil ? .success(()) : .failure(CallEngineProblem.refused)
    }

    private static func constraints(restartsIce: Bool) -> RTCMediaConstraints {
        var wanted = [
            kRTCMediaConstraintsOfferToReceiveAudio: kRTCMediaConstraintsValueTrue,
            kRTCMediaConstraintsOfferToReceiveVideo: kRTCMediaConstraintsValueTrue,
        ]
        if restartsIce { wanted[kRTCMediaConstraintsIceRestart] = kRTCMediaConstraintsValueTrue }
        return RTCMediaConstraints(mandatoryConstraints: wanted, optionalConstraints: nil)
    }

    private nonisolated static func traffic(in report: RTCStatisticsReport) -> Traffic {
        var traffic = Traffic()
        for entry in report.statistics.values {
            switch entry.type {
            case "inbound-rtp":
                guard let mid = entry.values["mid"] as? String,
                    let source = WebRTCCallEngine.Track(rawValue: mid)?.source,
                    let bytes = entry.values["bytesReceived"] as? NSNumber
                else { continue }
                traffic.bytes[source, default: 0] += bytes.int64Value
            case "transport":
                guard let id = entry.values["selectedCandidatePairId"] as? String,
                    let pair = report.statistics[id]
                else { continue }
                let types = ["localCandidateId", "remoteCandidateId"].compactMap {
                    (pair.values[$0] as? String).flatMap { report.statistics[$0] }?
                        .values["candidateType"] as? String
                }
                if types.count == 2 { traffic.isRelayed = types.contains("relay") }
            default: break
            }
        }
        return traffic
    }
}

extension RTCSessionDescription {
    fileprivate convenience init(_ description: SessionDescription) {
        let type: RTCSdpType =
            switch description.type {
            case .offer: .offer
            case .answer: .answer
            case .pranswer: .prAnswer
            case .rollback: .rollback
            }
        self.init(type: type, sdp: description.sdp)
    }
}

extension SessionDescription.Kind {
    fileprivate init?(_ type: RTCSdpType) {
        switch type {
        case .offer: self = .offer
        case .answer: self = .answer
        case .prAnswer: self = .pranswer
        case .rollback: self = .rollback
        default: return nil
        }
    }
}

/// The frame encryption leaves only the header of VP8 readable, so no other codec can be used.
private final class VP8Encoders: NSObject, RTCVideoEncoderFactory {
    func createEncoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoEncoder)? {
        RTCVideoEncoderVP8.vp8Encoder()
    }
    func supportedCodecs() -> [RTCVideoCodecInfo] { RTCVideoEncoderVP8.supportedCodecs() }
}

private final class VP8Decoders: NSObject, RTCVideoDecoderFactory {
    func createDecoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoDecoder)? {
        RTCVideoDecoderVP8.vp8Decoder()
    }
    func supportedCodecs() -> [RTCVideoCodecInfo] { RTCVideoDecoderVP8.supportedCodecs() }
}
