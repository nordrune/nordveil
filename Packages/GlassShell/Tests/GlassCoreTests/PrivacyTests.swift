// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let start = ContinuousClock.now

@Test func leavingTheForegroundCoversThenPurges() {
    var gate = PrivacyGate(requiresAuthentication: false)
    #expect(!gate.showsContent)
    #expect(gate.reduce(.phase(.active, at: start)) == [.load])
    #expect(gate.showsContent)
    #expect(gate.reduce(.phase(.inactive, at: start)) == [])
    #expect(!gate.showsContent)
    #expect(gate.reduce(.phase(.background, at: start)) == [.purgePlaintext])
    #expect(gate.reduce(.phase(.active, at: start)) == [.load])
}

@Test func failedScanNeverPromptsInALoop() {
    var gate = PrivacyGate(requiresAuthentication: true)
    #expect(gate.reduce(.phase(.active, at: start)) == [.authenticate])
    #expect(gate.reduce(.phase(.inactive, at: start)) == [])
    #expect(gate.reduce(.authenticated(false)) == [])
    #expect(gate.reduce(.phase(.active, at: start)) == [])
    #expect(!gate.showsContent)
    #expect(gate.reduce(.unlockTapped) == [.authenticate])
    #expect(gate.reduce(.authenticated(true)) == [.load])
    #expect(gate.showsContent)
}

@Test(arguments: [(Duration.seconds(29), false), (.seconds(30), true)])
func relocksAfterTheGracePeriod(away: Duration, locks: Bool) {
    var gate = PrivacyGate(requiresAuthentication: true)
    _ = gate.reduce(.phase(.active, at: start))
    _ = gate.reduce(.authenticated(true))
    _ = gate.reduce(.phase(.background, at: start))
    _ = gate.reduce(.phase(.active, at: start.advanced(by: away)))
    #expect(gate.isLocked == locks)
}

@Test func lateScanCannotUnlockInTheBackground() {
    var gate = PrivacyGate(requiresAuthentication: true)
    _ = gate.reduce(.phase(.active, at: start))
    _ = gate.reduce(.phase(.background, at: start))
    #expect(gate.reduce(.authenticated(true)) == [])
    #expect(gate.isLocked)
}

@Test func lockedAppCannotDropItsLock() {
    var gate = PrivacyGate(requiresAuthentication: true)
    _ = gate.reduce(.requirementChanged(false))
    #expect(gate.requiresAuthentication)
}

@MainActor
@Test func loadThatFinishesAfterPurgeIsDropped() async {
    let (started, startedSignal) = AsyncStream<Void>.makeStream()
    let (release, releaseSignal) = AsyncStream<Void>.makeStream()
    let model = ShellModel(
        isCoreLinked: false,
        requiresAuthentication: false,
        load: {
            startedSignal.yield()
            for await _ in release { break }
            return [Conversation(id: "1", name: "A", messages: [])]
        },
        authenticate: { true }
    )
    let load = model.send(.phase(.active, at: start))
    for await _ in started { break }
    model.send(.phase(.background, at: start))
    releaseSignal.yield()
    await load?.value
    #expect(model.conversations.isEmpty)
}

@MainActor
@Test(arguments: [true, false])
func lockTurnsOnOnlyWhenTheOwnerCanAuthenticate(succeeds: Bool) async {
    let model = ShellModel(
        isCoreLinked: false, requiresAuthentication: false, load: { [] },
        authenticate: { succeeds }
    )
    await model.setRequiresAuthentication(true).value
    #expect(model.gate.requiresAuthentication == succeeds)
}

@Test func instantDeliveryNeedsOurOwnPushServer() {
    #expect(!DeliveryMode.available(hasOwnPushServer: false).contains(.instant))
    #expect(DeliveryMode.available(hasOwnPushServer: true).contains(.instant))
}

@Test func previewModeLimitsWhatReachesTheSystem() {
    let hidden = AlertContent(sender: "Ann", text: "secret", preview: .hidden)
    #expect(!"\(hidden)".contains("Ann") && !"\(hidden)".contains("secret"))
    let contact = AlertContent(sender: "Ann", text: "secret", preview: .contact)
    #expect(contact.title == "Ann" && contact.body.isEmpty)
    #expect(AlertContent(sender: "Ann", text: "hi", preview: .message).body == "hi")
}
