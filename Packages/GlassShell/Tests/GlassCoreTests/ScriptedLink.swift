// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

@testable import GlassCore

/// Answers commands by prefix, and `cmdOk` when nothing matches.
actor ScriptedLink: CoreLink {
    nonisolated let events = AsyncStream<ChatEvent> { $0.finish() }
    private(set) var sent: [String] = []
    private var replies: [(String, Data)]
    private var holds: [(prefix: String, hold: Hold)] = []

    init(_ replies: [(String, Data)] = []) {
        self.replies = replies
    }

    func open() async throws -> CorePaths {
        CorePaths(files: "/f", temporary: "/t", assets: "/w")
    }

    /// Stops the next command with this prefix halfway.
    func hold(_ prefix: String) -> Hold {
        let hold = Hold()
        holds.append((prefix, hold))
        return hold
    }

    func answer(_ prefix: String, with reply: Data) { replies.insert((prefix, reply), at: 0) }

    func exchange(_ command: String) async throws -> Data {
        sent.append(command)
        if let index = holds.firstIndex(where: { command.hasPrefix($0.prefix) }) {
            await holds.remove(at: index).hold.pass()
        }
        return replies.first { command.hasPrefix($0.0) }?.1
            ?? Data(#"{"result":{"_owsf":true,"cmdOk":{}}}"#.utf8)
    }
}
