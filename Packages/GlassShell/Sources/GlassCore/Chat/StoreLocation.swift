// SPDX-License-Identifier: AGPL-3.0-only

/// Where the database and its passphrase live. The App Group lets an extension share both later.
public enum StoreLocation: Equatable, Sendable {
    case appGroup
    /// Simulator builds without entitlements only.
    case sandbox
    /// A device build without its App Group is signed wrong. Another place would split the data.
    case missingAppGroup
    /// The sandbox holds a database that the App Group would hide.
    case strayDatabase

    public init(hasAppGroup: Bool, isSimulator: Bool, sandboxHasDatabase: Bool) {
        self =
            if hasAppGroup {
                sandboxHasDatabase ? .strayDatabase : .appGroup
            } else {
                isSimulator ? .sandbox : .missingAppGroup
            }
    }
}
