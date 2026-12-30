// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

@testable import GlassCore

/// Answers commands by prefix, and `cmdOk` when nothing matches. Store calls are logged between the
/// commands, and a closed store takes no commands.
actor ScriptedLink: CoreLink {
    struct StoreError: Error {}
    static let close = "store close"
    static let reopen = "store reopen"
    /// A reopen on its way to the store. Only for `hold`.
    static let reopenRequest = "store request"
    /// Commands to the staged store have this in front.
    static let staged = "staged "

    nonisolated let events = AsyncStream<CoreEvent> { $0.finish() }
    private(set) var sent: [String] = []
    private var replies: [(String, Data)]
    private var holds: [(prefix: String, hold: Hold)] = []

    private var isClosed = false
    /// Like the real store, which only `reopenStore` brings back.
    private var isPaused = false
    private var failingReopens = 0
    private var importFailures: [String: ChatFailure] = [:]

    init(_ replies: [(String, Data)] = []) {
        let network = [
            ("/network", Fixture.setting("/network", who: "L"))
        ]
        self.replies = replies + network
    }

    /// An `appSettings` reply that holds the settings of a `networkConfig` reply.
    static func settings(saved network: Data) -> Data {
        let config = try! WireReply.decode(NetworkReply.self, from: network).networkConfig
        let reply = JSONValue.object([
            "result": .object([
                "appSettings": .object(["appSettings": .object(["networkConfig": config])])
            ])
        ])
        return try! JSONEncoder().encode(reply)
    }

    func open() async throws -> CorePaths {
        if isPaused { throw StoreError() }
        if isClosed { try await reopenFiles() }
        return CorePaths(files: "/f", temporary: "/t", assets: "/w")
    }

    func closeStore() async throws {
        isPaused = true
        await log(Self.close)
        isClosed = true
    }

    func reopenStore(if isWanted: @Sendable () -> Bool) async throws {
        await pause(at: Self.reopenRequest)
        guard isWanted() else { throw CancellationError() }
        isPaused = false
        try await reopenFiles()
    }

    private func reopenFiles() async throws {
        await log(Self.reopen)
        if failingReopens > 0 {
            failingReopens -= 1
            throw StoreError()
        }
        isClosed = isPaused
    }

    func failReopens(_ count: Int) { failingReopens = count }

    /// Stops the next command with this prefix halfway.
    func hold(_ prefix: String) -> Hold {
        let hold = Hold()
        holds.append((prefix, hold))
        return hold
    }

    func prepareArchive() async throws -> URL {
        await log("archive prepare")
        return URL(filePath: "/tmp/backup.zip")
    }

    func removeArchive() async { await log("archive remove") }
    func databasePassphrase() async throws -> String { "00ff" }

    private(set) var isUnconfirmed = false
    private var failingErasures = 0
    func failErasures(_ count: Int) { failingErasures = count }
    func isMoveUnconfirmed() async throws -> Bool { isUnconfirmed }
    func setMoveUnconfirmed(_ isUnconfirmed: Bool) async throws {
        await log("move mark \(isUnconfirmed)")
        self.isUnconfirmed = isUnconfirmed
    }
    func eraseStore() async throws {
        await log("store erase")
        isUnconfirmed = false
        if failingErasures > 0 {
            failingErasures -= 1
            throw StoreError()
        }
        (isClosed, isPaused) = (false, false)
    }

    /// What `resizeImage` returns.
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D])

    func storeFile(_ data: Data, name: String) async throws -> FileSource {
        await log("store \(data.count)")
        return FileSource(name: name, key: "k", nonce: "n")
    }
    func storeFile(
        from url: URL, name: String, limit: Int64
    ) async throws -> (source: FileSource, size: Int64) {
        await log("encrypt \(url.lastPathComponent)")
        return (FileSource(name: name, key: "k", nonce: "n"), 7)
    }
    func reserveCapture(name: String) async throws -> URL { URL(filePath: "/tmp/\(name)") }
    func removeCapture(_ file: URL) async { await log("remove capture \(file.lastPathComponent)") }
    func removeFile(_ source: FileSource) async { await log("remove \(source.filePath)") }
    func readFile(_ source: FileSource) async throws -> Data { Data() }
    func exportFile(_ source: FileSource, name: String) async throws -> URL {
        URL(filePath: "/tmp/\(name)")
    }
    func removeExport(_ file: URL) async {}
    func removeExports(keepsCaptures: Bool) async {}
    func hasFiles(_ sources: [FileSource]) async throws -> Bool { true }
    func fileUsage() async throws -> FileUsage { FileUsage(count: 0, bytes: 0) }
    func removeAllFiles() async throws { await log("remove files") }
    func resizeImage(_ data: Data, limit: Int32) async throws -> Data { Self.png }
    func imageURI(_ data: Data, limit: Int32) async throws -> String {
        "data:image/jpg;base64,AAAA"
    }

    func answer(_ prefix: String, with reply: Data) { replies.insert((prefix, reply), at: 0) }

    func exchange(_ command: String) async throws -> Data {
        if isClosed { throw StoreError() }
        await log(command)
        if let reply = replies.first(where: { command.hasPrefix($0.0) })?.1 { return reply }
        // Like the core, which answers with the given defaults while nothing is saved.
        let question = "/_get app settings "
        if command.hasPrefix(question) {
            let defaults = command.dropFirst(question.count)
            return Data(#"{"result":{"appSettings":{"appSettings":\#(defaults)}}}"#.utf8)
        }
        return Data(#"{"result":{"_owsf":true,"cmdOk":{}}}"#.utf8)
    }

    /// Fails the next step of an import with this name.
    func failImport(_ step: String, with failure: ChatFailure) { importFailures[step] = failure }

    private func importStep(_ step: String) async throws {
        await log(step)
        if let failure = importFailures.removeValue(forKey: step) { throw failure }
    }

    func prepareImport(from url: URL) async throws -> ImportPlace {
        try await importStep("import prepare")
        return ImportPlace(
            archive: "/i/backup.zip", unpacked: "/i/unpacked",
            paths: CorePaths(files: "/i/f", temporary: "/i/t", assets: "/i/a"))
    }
    func openImport(passphrase: String?) async throws {
        try await importStep("import open \(passphrase ?? "own")")
    }
    func exchangeImport(_ command: String) async throws -> Data {
        await log(Self.staged + command)
        return replies.first { (Self.staged + command).hasPrefix($0.0) }?.1
            ?? Fixture.archive(command)
    }
    func closeImport() async { await log("import close") }
    func commitImport() async throws {
        try await importStep("import commit")
        (isClosed, isPaused) = (false, false)
    }
    func discardImport() async { await log("import discard") }

    private func log(_ command: String) async {
        sent.append(command)
        await pause(at: command)
    }

    private func pause(at command: String) async {
        if let index = holds.firstIndex(where: { command.hasPrefix($0.prefix) }) {
            await holds.remove(at: index).hold.pass()
        }
    }
}
