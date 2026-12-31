// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

extension ShellModel {
    /// The open chat, when it can be called now.
    public var callableChat: Conversation? {
        selected.flatMap { calls?.canCall($0) == true ? $0 : nil }
    }

    public func startCall(_ media: CallMedia) {
        guard let chat = callableChat else { return }
        calls?.start(chat, media: media)
    }

    /// The call needs the microphone, the speaker, and the screen.
    func makeRoomForCall() {
        // Off at once, and what was said stays, like when the phone rings.
        if let sound = stopRecorder() {
            Task { await keep(sound) }
        } else {
            cancelRecording()
        }
        stopPlayback()
        sheet = nil
    }

    // MARK: Settings

    public func loadCallSettings() async {
        await perform("Could not read the call settings") {
            self.content.callSettings = try await self.currentSheet {
                try await self.backend.callSettings()
            }
        }
    }

    /// Returns false when nothing was saved, so the form stays open.
    @discardableResult
    public func set(_ settings: CallSettings) async -> Bool {
        await work("Could not save the call settings") { generation in
            try await self.current {
                if let calls = self.calls {
                    try await calls.save(settings)
                } else {
                    try await self.backend.set(settings)
                }
            }
            try self.requireSheet(generation)
            self.content.callSettings = settings
        }
    }
}
