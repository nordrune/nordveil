// SPDX-License-Identifier: AGPL-3.0-only

/// `versionInfo`: the core, and the messaging library inside it.
public struct VersionInfo: Equatable, Sendable {
    public let core: String
    public let simplexmq: String?

    public init(core: String, simplexmq: String? = nil) {
        self.core = core
        self.simplexmq = simplexmq?.isEmpty == true ? nil : simplexmq
    }
}

/// What a bug report has to say about an installation, and nothing that tells two devices apart.
public struct AppVersion: Equatable, Sendable {
    public let version: String
    public let build: String

    public init(version: String, build: String) {
        self.version = version
        self.build = build
    }

    public var label: String { "\(version) (\(build))" }

    public func report(core: VersionInfo?, system: String) -> String {
        "Nordveil \(label) / Core \(core?.core ?? "not linked") / iOS \(system)"
    }
}

/// One command of the developer console with the answer as the core gave it.
public struct ConsoleEntry: Identifiable, Equatable, Sendable {
    static let limit = 50
    /// A long answer would block the screen. Copying gives all of it.
    static let previewLimit = 4_000

    public let id: Int
    public let command: String
    public let output: String

    public var preview: String {
        let start = output.prefix(Self.previewLimit)
        return start.endIndex == output.endIndex ? output : start + "..."
    }
}
