// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import CoreBridge

private actor ScriptedTransport: CoreTransport {
    var migration = CoreMigration(json: Data(#"{"ok":{}}"#.utf8))
    private(set) var sent: [String] = []
    private(set) var storeCalls: [String] = []
    private var isOpen = false
    private var isInCall = false
    private(set) var overlapped = false
    private var failsNextReopen = false

    init(migration json: String = #"{"ok":{}}"#) {
        migration = CoreMigration(json: Data(json.utf8))
    }

    func open(_ store: CoreStore) async throws -> CoreMigration {
        guard !isOpen else { throw CoreError.alreadyOpen }
        await storeCall("open")
        if case .ready = migration { isOpen = true }
        return migration
    }

    func send(_ command: String) async throws -> Data {
        sent.append(command)
        return Data(#"{"result":{"_owsf":true,"chatRunning":{}}}"#.utf8)
    }

    func nextEvent(timeoutMicroseconds: Int32) async throws -> Data? {
        Data(#"{"result":{"_owsf":true,"chatSuspended":{}}}"#.utf8)
    }

    func closeStore() async throws { await storeCall("closeStore") }

    func reopenStore() async throws {
        await storeCall("reopenStore")
        if failsNextReopen {
            failsNextReopen = false
            throw CoreError.reopenFailed("no key")
        }
    }

    func close() async throws { isOpen = false }

    func failNextReopen() { failsNextReopen = true }

    private func storeCall(_ name: String) async {
        if isInCall { overlapped = true }
        isInCall = true
        storeCalls.append(name)
        for _ in 0..<20 { await Task.yield() }
        isInCall = false
    }
}

private let store = CoreStore(path: "/tmp/unused", key: DatabaseKey("hunter2"))

@Test(arguments: [
    (#"{"result":{"_owsf":true,"activeUser":{"user":{}}}}"#, "activeUser"),
    (#"{"result":{"chatStarted":{}}}"#, "chatStarted"),
])
func resultKeepsTagAndBytes(json: String, tag: String) {
    let data = Data(json.utf8)
    #expect(CoreReply(json: data) == .result(tag: tag, json: data))
    #expect(CoreReply(json: data).json == data)
}

@Test func errorsAndGarbageStayDistinct() {
    let failure = Data(#"{"error":{"_owsf":true,"errorStore":{}}}"#.utf8)
    #expect(CoreReply(json: failure) == .failure(tag: "errorStore", json: failure))
    for garbage in ["", "[]", "{}", #"{"result":{}}"#, #"{"result":{"a":1,"b":2}}"#] {
        let data = Data(garbage.utf8)
        #expect(CoreReply(json: data) == .malformed(json: data))
    }
}

@Test func sessionForwardsCommandsVerbatim() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    await #expect(throws: CoreError.notOpen) { try await session.send("/_start") }
    try await session.open(store)
    #expect(try await session.send("/_start").isResult(tagged: "chatRunning"))
    #expect(await transport.sent == ["/_start"])
    try await session.close()
    await #expect(throws: CoreError.notOpen) { try await session.send("/_start") }
}

@Test func blockedMigrationLeavesSessionClosed() async throws {
    let session = CoreSession(
        transport: ScriptedTransport(migration: #"{"errorNotADatabase":{"dbFile":"x"}}"#)
    )
    await #expect(throws: CoreError.migrationBlocked(tag: "errorNotADatabase")) {
        try await session.open(store)
    }
    await #expect(throws: CoreError.notOpen) { try await session.send("/_start") }
}

@Test func failedSetUpClosesTheStoreSoOpenCanBeRepeated() async throws {
    struct SetUpFailure: Error {}
    let session = CoreSession(transport: ScriptedTransport())
    await #expect(throws: SetUpFailure.self) {
        try await session.open(store) { throw SetUpFailure() }
    }
    await #expect(throws: CoreError.notOpen) { try await session.send("/_start") }
    try await session.open(store)
    #expect(try await session.send("/_start").isResult(tagged: "chatRunning"))
}

@Test func closedStoreKeepsEventsAndReopens() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    try await session.closeStore()
    await #expect(throws: CoreError.notOpen) { try await session.send("/u") }
    await #expect(throws: CoreError.notOpen) { try await session.ensureStoreIsOpen() }
    #expect(try await session.nextEvent()?.isResult(tagged: "chatSuspended") == true)
    try await session.reopenStore()
    #expect(try await session.send("/u").isResult(tagged: "chatRunning"))
    #expect(await transport.storeCalls == ["open", "closeStore", "reopenStore"])
}

@Test func failedReopenCanBeRepeated() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    try await session.closeStore()
    await transport.failNextReopen()
    await #expect(throws: CoreError.reopenFailed("no key")) { try await session.reopenStore() }
    await #expect(throws: CoreError.notOpen) { try await session.send("/u") }
    try await session.ensureStoreIsOpen()
    #expect(try await session.send("/u").isResult(tagged: "chatRunning"))
}

@Test func pausedSessionDoesNotOpen() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.closeStore()
    await #expect(throws: CoreError.notOpen) { try await session.open(store) }
    #expect(await transport.storeCalls.isEmpty)
    try await session.reopenStore()
    try await session.open(store)
    #expect(await transport.storeCalls == ["open"])
}

@Test func closingDuringTheOpenClosesRightAfter() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    let opening = Task { try await session.open(store) }
    while await transport.storeCalls.isEmpty { await Task.yield() }
    try await session.closeStore()
    try await opening.value
    #expect(await transport.storeCalls == ["open", "closeStore"])
    await #expect(throws: CoreError.notOpen) { try await session.send("/_start") }
}

@Test func storeCallsNeverOverlap() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    await withTaskGroup(of: Void.self) { group in
        for index in 0..<20 {
            group.addTask {
                if index.isMultiple(of: 2) {
                    try? await session.closeStore()
                } else {
                    try? await session.reopenStore()
                }
            }
        }
    }
    #expect(await !transport.overlapped)
    try await session.closeStore()
    #expect(await transport.storeCalls.last == "closeStore")
}

@Test func fullCloseEndsAPausedSession() async throws {
    let session = CoreSession(transport: ScriptedTransport())
    try await session.open(store)
    try await session.closeStore()
    try await session.close()
    await #expect(throws: CoreError.notOpen) { try await session.nextEvent() }
}

@Test func closeFailureDoesNotShowTheCoreMessage() {
    let error = CoreError.closeFailed("/private/path is locked")
    #expect(error.localizedDescription == "The chat database could not be closed.")
}

@Test func databaseKeyNeverPrints() {
    var dumped = ""
    dump(store, to: &dumped)
    for text in ["\(store)", String(reflecting: store), dumped] {
        #expect(!text.contains("hunter2"))
    }
}

extension CoreReply {
    fileprivate func isResult(tagged expected: String) -> Bool {
        if case .result(let tag, _) = self { tag == expected } else { false }
    }
}
