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

    func writeFile(_ data: Data, to path: String) async throws -> FileKey { Self.fileKey }
    func encryptFile(from source: String, to path: String) async throws -> FileKey { Self.fileKey }
    func readFile(at path: String, key: FileKey) async throws -> Data { Data(path.utf8) }
    func decryptFile(at path: String, key: FileKey, to target: String) async throws {}
    func resizeImage(_ data: Data, limit: Int32) async throws -> Data { data }
    func imageURI(_ data: Data, limit: Int32) async throws -> String { "data:" }
    func mediaCipher(for key: MediaKey) async throws -> any MediaCipher { FakeCipher() }

    private static let fileKey = FileKey(key: "k", nonce: "n")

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

@Test func unwantedReopenLeavesTheStoreClosed() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    try await session.closeStore()
    await #expect(throws: CancellationError.self) { try await session.reopenStore { false } }
    await #expect(throws: CoreError.notOpen) { try await session.ensureStoreIsOpen() }
    #expect(await transport.storeCalls == ["open", "closeStore"])
}

@Test func closedStoreIsNotClosedAgain() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    async let first: Void = session.closeStore()
    async let second: Void = session.closeStore()
    _ = try await (first, second)
    #expect(await transport.storeCalls == ["open", "closeStore"])
}

/// The files are open again by the time it is the turn of the close.
@Test func closingDuringTheReopenClosesRightAfter() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    try await session.closeStore()
    let reopening = Task { try await session.reopenStore() }
    while await transport.storeCalls.count < 3 { await Task.yield() }
    try await session.closeStore()
    try await reopening.value
    #expect(await transport.storeCalls == ["open", "closeStore", "reopenStore", "closeStore"])
    await #expect(throws: CoreError.notOpen) { try await session.send("/u") }
}

/// A reopen that failed may have opened some of the files.
@Test func failedReopenIsStillClosed() async throws {
    let transport = ScriptedTransport()
    let session = CoreSession(transport: transport)
    try await session.open(store)
    try await session.closeStore()
    await transport.failNextReopen()
    await #expect(throws: CoreError.reopenFailed("no key")) { try await session.reopenStore() }
    try await session.closeStore()
    #expect(await transport.storeCalls.last == "closeStore")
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

@Test func filesNeedAnOpenStore() async throws {
    let session = CoreSession(transport: ScriptedTransport())
    let key = FileKey(key: "k", nonce: "n")
    await #expect(throws: CoreError.notOpen) { try await session.readFile(at: "/f", key: key) }
    try await session.open(store)
    #expect(try await session.readFile(at: "/f", key: key) == Data("/f".utf8))
    #expect(try await session.writeFile(Data(), to: "/f") == key)
    try await session.closeStore()
    await #expect(throws: CoreError.notOpen) { try await session.writeFile(Data(), to: "/f") }
    try await session.reopenStore()
    #expect(try await session.encryptFile(from: "/a", to: "/b") == key)
}

@Test func fileKeyIsReadAndNeverPrinted() throws {
    let key = try CoreFileReply.key(
        from: Data(
            #"{"_owsf":true,"result":{"cryptoArgs":{"fileKey":"sEcret=","fileNonce":"n0nce"}}}"#
                .utf8))
    #expect(key == FileKey(key: "sEcret=", nonce: "n0nce"))
    #expect(!"\(key) \(String(reflecting: key)) \([key])".contains("sEcret"))
    let refusal = Data(
        #"{"_owsf":true,"error":{"writeError":"/private/path: does not exist"}}"#.utf8)
    #expect(throws: CoreError.fileFailed) { try CoreFileReply.key(from: refusal) }
    #expect(throws: CoreError.fileFailed) { try CoreFileReply.key(from: nil) }
}

@Test(arguments: [0, 1, 70_000])
func fileContentsFollowTheirLength(count: Int) throws {
    let contents = Data(repeating: 7, count: count)
    var buffer = Data([0])
    withUnsafeBytes(of: UInt32(count)) { buffer.append(contentsOf: $0) }
    buffer.append(contents)
    buffer.append(contentsOf: [9, 9])
    #expect(
        try buffer.withUnsafeBytes { try CoreFileReply.contents(at: $0.baseAddress) } == contents)
}

@Test func unreadableFileIsAnError() {
    let buffer = Data([1]) + Data("/private/path: does not exist\0".utf8)
    #expect(throws: CoreError.fileFailed) {
        try buffer.withUnsafeBytes { try CoreFileReply.contents(at: $0.baseAddress) }
    }
    #expect(throws: CoreError.fileFailed) { try CoreFileReply.contents(at: nil) }
}
