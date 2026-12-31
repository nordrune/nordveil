// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization

/// Writes a file that arrives in pieces, on whatever queue they come. Pieces that come after the end
/// are ignored, because a request that was given up can still deliver some.
public final class ChunkWriter: Sendable {
    private struct State {
        var handle: FileHandle?
        var failure: (any Error)?
    }
    private let state: Mutex<State>

    /// The file is there already, so that it is protected before anything is in it.
    public init(to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        state = Mutex(State(handle: handle))
    }

    /// False once it takes no more, because a write failed or the file is closed.
    public func append(_ data: Data) -> Bool {
        state.withLock { state in
            guard let handle = state.handle else { return false }
            do {
                try handle.write(contentsOf: data)
                return true
            } catch {
                state.failure = error
                state.handle = nil
                try? handle.close()
                return false
            }
        }
    }

    /// Closes the file, and throws when not all of it was written.
    public func finish() throws {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            try state.handle.take()?.close()
        }
    }

    public func close() {
        state.withLock { state in try? state.handle.take()?.close() }
    }
}
