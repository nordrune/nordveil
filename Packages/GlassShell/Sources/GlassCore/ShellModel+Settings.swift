// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// The user's own profiles, defaults, servers, and backup.

extension ShellModel {
    public func version() async -> String? { try? await backend.version() }

    // MARK: Profiles

    /// Throws `ChatFailure`, which the form shows beside the field.
    public func createProfile(displayName: String, fullName: String) async throws {
        let created = try await current {
            try await self.backend.createProfile(displayName: displayName, fullName: fullName)
        }
        sheet = nil
        await adopt(created)
    }

    /// Reads them back from the database, where the active one is always up to date.
    public func loadProfiles() async {
        await perform("Could not read your profiles") { try await self.readProfiles() }
    }

    private func readProfiles() async throws {
        content.profiles = try await current { try await self.backend.profiles() }
        if let active = content.profiles.first(where: { $0.userID == profile?.userID }) {
            profile = active
        }
    }

    public func switchProfile(to id: Int64) async {
        guard id != profile?.userID else { return }
        var next: ChatProfile?
        await work("Could not switch the profile") {
            next = try await self.current { try await self.backend.switchProfile(to: id) }
        }
        guard let next else { return }
        sheet = nil
        await adopt(next)
    }

    /// Moves to another profile first, because the core only deletes the active one when it is the
    /// last. Without any left, the shell asks for a new one.
    public func deleteProfile(_ id: Int64) async {
        await work("Could not delete the profile") {
            if id == self.profile?.userID {
                let others = try await self.current { try await self.backend.profiles() }
                    .filter { $0.userID != id }
                guard let next = others.first else {
                    try await self.current { try await self.backend.deleteProfile(id) }
                    self.sheet = nil
                    return await self.adopt(nil)
                }
                let active = try await self.current {
                    try await self.backend.switchProfile(to: next.userID)
                }
                await self.adopt(active)
            }
            try await self.current { try await self.backend.deleteProfile(id) }
            try await self.readProfiles()
        }
    }

    public func muteProfile(_ id: Int64, _ isMuted: Bool) async {
        await work("Could not change the profile") {
            try await self.current { try await self.backend.muteProfile(id, isMuted) }
            try await self.readProfiles()
        }
    }

    /// Throws `ChatFailure`, which the form shows beside the field.
    public func rename(_ names: ProfileNames) async throws {
        try await current { try await self.backend.rename(names) }
        try await readProfiles()
    }

    @discardableResult
    public func set(_ preferences: ChatPreferences) async -> Bool {
        await work("Could not save the preferences") {
            try await self.current { try await self.backend.set(preferences) }
            try await self.readProfiles()
        }
    }

    public func set(_ option: ChatProfile.Option, _ isOn: Bool) async {
        await work("Could not change the setting") {
            try await self.current { try await self.backend.set(option, isOn) }
            try await self.readProfiles()
        }
    }

    // MARK: Backup

    /// The passphrase opens every chat, so the owner has to confirm each export, even with the app
    /// lock turned off.
    public func exportArchive() async {
        await work("Could not export") {
            guard await self.authenticate() else { throw ExportFailure.notConfirmed }
            do {
                self.content.archive = try await self.current {
                    try await self.backend.exportArchive()
                }
            } catch is CancellationError {
                // The sheet closed or the app was locked meanwhile, so nobody will ask for the file.
                await self.backend.removeArchive()
                throw CancellationError()
            }
        }
    }

    public func discardArchive() async {
        content.archive = nil
        await backend.removeArchive()
    }

    private enum ExportFailure: LocalizedError {
        case notConfirmed

        var errorDescription: String? {
            "Confirm with Face ID or your passcode. This iPhone needs a passcode for that."
        }
    }

    // MARK: Network

    public func loadNetwork() async {
        await perform("Could not read the network settings") {
            self.content.network = try await self.current { try await self.backend.network() }
        }
    }

    @discardableResult
    public func set(_ network: NetworkConfig) async -> Bool {
        await work("Could not save the network settings") {
            try await self.current { try await self.backend.set(network) }
            self.content.network = network
        }
    }

    public func reconnect() async {
        await work("Could not reconnect") {
            try await self.current { try await self.backend.reconnect() }
        }
    }

    public func loadServers() async {
        await perform("Could not read the servers") { try await self.readServers() }
    }

    /// Saved servers get their IDs from the core, so both lists are read again after a change.
    private func readServers() async throws {
        content.operators = try await current { try await self.backend.operators() }
        content.servers = try await current { try await self.backend.servers() }
    }

    public func set(_ changed: ServerOperator) async {
        await work("Could not save the operator") {
            let operators = self.content.operators.map { $0.id == changed.id ? changed : $0 }
            try await self.current { try await self.backend.set(operators) }
            try await self.readServers()
        }
    }

    @discardableResult
    public func set(_ servers: ServerList) async -> Bool {
        await work("Could not save the servers") {
            try await self.current { try await self.backend.set(servers) }
            try await self.readServers()
        }
    }

    /// Nil when the test itself could not run. The alert says why.
    public func test(_ server: ServerAddress) async -> ServerTest? {
        var result: ServerTest?
        await work("Could not test the server") {
            result = try await self.current { try await self.backend.test(server) }
        }
        return result
    }
}
