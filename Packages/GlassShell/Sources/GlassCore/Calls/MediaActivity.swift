// SPDX-License-Identifier: AGPL-3.0-only

/// Tells from the bytes received each second whether the other side sends something.
public struct MediaActivity: Sendable {
    /// Seconds of silence, as in upstream's app. Shorter gaps are a bad network.
    static let patience = 3

    private var last: [CallSource: Int64] = [:]
    private var quiet: [CallSource: Int] = [:]
    private var active: Set<CallSource> = []

    public init() {}

    /// Returns what has changed.
    public mutating func update(_ bytes: [CallSource: Int64]) -> [(CallSource, Bool)] {
        var changes: [(CallSource, Bool)] = []
        for source in [CallSource.microphone, .camera, .screen] {
            let total = bytes[source] ?? 0
            if total > last[source] ?? 0 {
                quiet[source] = 0
                if active.insert(source).inserted { changes.append((source, true)) }
            } else {
                quiet[source, default: 0] += 1
                if quiet[source] == Self.patience, active.remove(source) != nil {
                    changes.append((source, false))
                }
            }
            last[source] = total
        }
        return changes
    }
}
