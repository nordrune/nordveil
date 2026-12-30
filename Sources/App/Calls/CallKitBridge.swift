// SPDX-License-Identifier: AGPL-3.0-only
import AVFoundation
import AudioToolbox
import CallKit
import GlassCore
import StoreKit

/// Shows calls on the system's own call screen. Nothing of them goes into the list of recent calls.
@MainActor
final class CallKitBridge: NSObject, CallSystem {
    var perform: (@MainActor (CallSystemAction) -> Bool)?
    /// False in China, where apps must not use CallKit. Without an App Store account there is no
    /// storefront to forbid it.
    var isAvailable: Bool { get async { await storefront.value } }

    private let storefront = Task { await Storefront.current?.countryCode != "CHN" }
    private let audio: CallAudio
    private let controller = CXCallController()
    private lazy var provider: CXProvider = {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        let provider = CXProvider(configuration: configuration)
        provider.setDelegate(self, queue: nil)
        return provider
    }()
    /// Fulfilled when the call connects. Earlier, a locked iPhone would stay silent.
    private var answer: CXAnswerCallAction?
    /// The system is ending this one, so it needs no report.
    private var ending: UUID?

    init(audio: CallAudio) {
        self.audio = audio
        super.init()
    }

    func ring(_ call: IncomingCall, name: String?) async -> Bool {
        let update = Self.update(
            contact: name == nil ? nil : call.peer.contactID, name: name, media: call.media)
        return await withCheckedContinuation { continuation in
            provider.reportNewIncomingCall(with: call.id, update: update) {
                @Sendable problem in continuation.resume(returning: problem == nil)
            }
        }
    }

    func start(_ id: UUID, contact: Int64, name: String?, media: CallMedia) async -> Bool {
        // Made here at the latest, because the system refuses the calls of an app without one.
        let provider = provider
        let update = Self.update(contact: name == nil ? nil : contact, name: name, media: media)
        let action = CXStartCallAction(
            call: id, handle: update.remoteHandle ?? CXHandle(type: .generic, value: ""))
        action.isVideo = media == .video
        guard await submit(action) else { return false }
        provider.reportCall(with: id, updated: update)
        return true
    }

    func request(_ action: CallSystemAction) async -> Bool {
        let wanted: CXCallAction
        switch action {
        case .answer(let id): wanted = CXAnswerCallAction(call: id)
        case .end(let id): wanted = CXEndCallAction(call: id)
        case .mute(let id, let isMuted): wanted = CXSetMutedCallAction(call: id, muted: isMuted)
        case .reset: return false
        }
        return await submit(wanted)
    }

    private func submit(_ action: CXCallAction) async -> Bool {
        await withCheckedContinuation { continuation in
            controller.request(CXTransaction(action: action)) { @Sendable problem in
                continuation.resume(returning: problem == nil)
            }
        }
    }

    func didConnect(_ id: UUID) {
        if let answer, answer.callUUID == id {
            answer.fulfill()
            self.answer = nil
        } else {
            provider.reportOutgoingCall(with: id, connectedAt: nil)
        }
    }

    func didEnd(_ id: UUID, reason: CallEndReason) {
        if let answer, answer.callUUID == id {
            answer.fail()
            self.answer = nil
        }
        guard ending != id else { return }
        let reason: CXCallEndedReason =
            switch reason {
            case .hungUp, .remoteEnded: .remoteEnded
            case .noAnswer: .unanswered
            case .replaced: .remoteEnded
            case .notConnected, .connectionLost, .failed: .failed
            }
        provider.reportCall(with: id, endedAt: nil, reason: reason)
    }

    /// Without a name, the system does not learn that two calls are from the same person either.
    private static func update(contact: Int64?, name: String?, media: CallMedia) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: contact.map { "@\($0)" } ?? "call")
        update.localizedCallerName = name ?? "Private call"
        update.hasVideo = media == .video
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }
}

/// Without a queue, the provider calls its delegate on the main one.
extension CallKitBridge: @preconcurrency CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        answer = nil
        _ = perform?(.reset)
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        action.fulfill()
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        answer = action
        guard perform?(.answer(action.callUUID)) != true else { return }
        // The caller gave up in the meantime.
        answer = nil
        action.fail()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        ending = action.callUUID
        _ = perform?(.end(action.callUUID))
        ending = nil
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        _ = perform?(.mute(action.callUUID, action.isMuted))
        action.fulfill()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        if action === answer { answer = nil }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        audio.systemDidActivate(audioSession)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        audio.systemDidDeactivate(audioSession)
    }
}

/// Rings inside the app with the sounds of iOS, which follow the mute switch.
@MainActor
final class AppRinger: CallRinger {
    /// "Calendar alert", one of the system's own sounds.
    private static let sound: SystemSoundID = 1005
    private static let pause = Duration.seconds(3)
    private var ringing: Task<Void, Never>?

    func startRinging() {
        guard ringing == nil else { return }
        ringing = Task {
            while !Task.isCancelled {
                AudioServicesPlayAlertSoundWithCompletion(Self.sound, nil)
                try? await Task.sleep(for: Self.pause)
            }
        }
    }

    func stopRinging() {
        ringing?.cancel()
        ringing = nil
    }
}
