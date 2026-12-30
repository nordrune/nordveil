// SPDX-License-Identifier: AGPL-3.0-only
import AVFoundation
import GlassCore
import UIKit
@preconcurrency import WebRTC

/// The microphone, the earpiece, the speaker, and whatever is connected to this iPhone.
@MainActor
final class CallAudio {
    /// Turning the session on and off blocks its thread, so both happen here, in order.
    private nonisolated static let queue = DispatchQueue(
        label: "call.audio", qos: .userInitiated)
    private nonisolated static let speakerID = "speaker"
    private nonisolated static let receiverID = "receiver"

    private var observer: (any NSObjectProtocol)?
    private var report: (([CallRoute], CallRoute.ID?) -> Void)?
    private var isVideo = false
    private var wantsSpeaker = false
    /// The user asked for the speaker, so it also wins over headphones.
    private var isSpeakerChosen = false
    /// CallKit can turn the session on before the call has opened its microphone.
    private var isSystemActive = false

    /// With `usesSystem`, CallKit turns the session on and says when.
    func open(
        isVideo: Bool, usesSystem: Bool, report: @escaping ([CallRoute], CallRoute.ID?) -> Void
    ) {
        self.report = report
        self.isVideo = isVideo
        wantsSpeaker = isVideo
        isSpeakerChosen = false
        // In the queue, so that closing the call before cannot undo it.
        Self.queue.async { [isEnabled = !usesSystem || isSystemActive] in
            let session = RTCAudioSession.sharedInstance()
            session.useManualAudio = usesSystem
            session.isAudioEnabled = isEnabled
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportRoutes() }
        }
        configure(activates: !usesSystem)
        reportRoutes()
    }

    /// After someone else has changed the session.
    func reapply() {
        guard report != nil else { return }
        configure(activates: false)
    }

    func close() {
        guard report != nil else { return }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        (observer, report) = (nil, nil)
        UIDevice.current.isProximityMonitoringEnabled = false
        Self.queue.async {
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            let isManual = session.useManualAudio
            session.isAudioEnabled = false
            session.useManualAudio = false
            try? session.overrideOutputAudioPort(.none)
            // CallKit turns off what it has turned on.
            if !isManual { try? session.setActive(false) }
        }
    }

    // MARK: CallKit

    /// The session is on now. The speaker can only be chosen from here on.
    func systemDidActivate(_ session: AVAudioSession) {
        isSystemActive = true
        RTCAudioSession.sharedInstance().audioSessionDidActivate(session)
        Self.queue.async { RTCAudioSession.sharedInstance().isAudioEnabled = true }
        configure(activates: false)
        reportRoutes()
    }

    func systemDidDeactivate(_ session: AVAudioSession) {
        isSystemActive = false
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(session)
        Self.queue.async { RTCAudioSession.sharedInstance().isAudioEnabled = false }
    }

    // MARK: Routes

    func select(_ route: CallRoute.ID) {
        wantsSpeaker = route == Self.speakerID
        isSpeakerChosen = wantsSpeaker
        Self.queue.async { [wantsSpeaker] in
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.overrideOutputAudioPort(wantsSpeaker ? .speaker : .none)
            guard !wantsSpeaker,
                let input = session.session.availableInputs?.first(where: {
                    route == Self.receiverID ? $0.portType == .builtInMic : $0.uid == route
                })
            else { return }
            try? session.setPreferredInput(input)
        }
    }

    private func configure(activates: Bool) {
        // Headphones win over the speaker that a video call would use.
        let usesSpeaker = wantsSpeaker && (isSpeakerChosen || Self.externalInput == nil)
        Self.queue.async { [isVideo] in
            let session = RTCAudioSession.sharedInstance()
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            try? session.setCategory(
                .playAndRecord, mode: isVideo ? .videoChat : .voiceChat,
                options: [.allowBluetoothHFP, .allowBluetoothA2DP, .allowAirPlay])
            if activates { try? session.setActive(true) }
            try? session.overrideOutputAudioPort(usesSpeaker ? .speaker : .none)
        }
    }

    private static var externalInput: AVAudioSessionPortDescription? {
        AVAudioSession.sharedInstance().availableInputs?.last { $0.portType != .builtInMic }
    }

    private func reportRoutes() {
        let session = AVAudioSession.sharedInstance()
        let others = (session.availableInputs ?? []).filter { $0.portType != .builtInMic }
        // An iPad has no earpiece, and headphones with a cable take its place.
        var routes = others.map {
            CallRoute(id: $0.uid, kind: Self.kind($0.portType), name: $0.portName)
        }
        if !others.contains(where: { $0.portType == .headsetMic }) {
            routes.insert(
                CallRoute(id: Self.receiverID, kind: .receiver, name: "This device"), at: 0)
        }
        routes.append(CallRoute(id: Self.speakerID, kind: .speaker, name: "Speaker"))
        let output = session.currentRoute.outputs.first
        let current: CallRoute.ID? =
            switch output?.portType {
            case .builtInSpeaker?: Self.speakerID
            case .builtInReceiver?: Self.receiverID
            case nil: nil
            default: session.currentRoute.inputs.first?.uid ?? output?.uid
            }
        // The screen turns off at the ear.
        UIDevice.current.isProximityMonitoringEnabled = current == Self.receiverID && !isVideo
        report?(routes, current)
    }

    private static func kind(_ port: AVAudioSession.Port) -> CallRoute.Kind {
        switch port {
        case .bluetoothHFP, .bluetoothLE, .bluetoothA2DP: .bluetooth
        case .headsetMic, .headphones, .usbAudio: .headphones
        case .carAudio: .car
        default: .other
        }
    }
}
