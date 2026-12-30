// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// The user's own profiles, defaults, servers, and backup.

extension ShellModel {
    public func version() async -> VersionInfo? { try? await backend.version() }

    // MARK: Developer

    /// The answer goes into the log of the sheet, and so does a refusal.
    public func runConsole(_ text: String) async {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        await work("Could not run the command") { _ in
            let output: String
            do {
                output = try await self.currentSheet {
                    try await self.backend.runRawCommand(command)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                output = Self.describe(error)
            }
            let id = (self.content.console.last?.id ?? 0) + 1
            self.content.console.append(ConsoleEntry(id: id, command: command, output: output))
            self.content.console.removeFirst(
                max(0, self.content.console.count - ConsoleEntry.limit))
        }
    }

    public func clearConsole() { content.console = [] }

    // MARK: Profiles

    /// Throws `ChatFailure`, which the form shows beside the field.
    public func createProfile(displayName: String, fullName: String) async throws {
        try await current { await self.drainOutgoing() }
        let created = try await current {
            try await self.backend.createProfile(displayName: displayName, fullName: fullName)
        }
        sheet = nil
        await adopt(created)
    }

    /// Reads them back from the database, where the active one is always up to date.
    public func loadProfiles() async {
        await perform("Could not read your profiles") {
            try await self.readProfiles(for: self.sheetGeneration)
        }
    }

    /// The active profile is updated even when the sheet that changed it is gone.
    private func readProfiles(for generation: Int) async throws {
        let profiles: [ChatProfile]
        do {
            profiles = try await current { try await self.backend.profiles() }
        } catch {
            try requireSheet(generation)
            throw error
        }
        if let active = profiles.first(where: { $0.userID == profile?.userID }) {
            profile = active
        }
        try requireSheet(generation)
        content.profiles = profiles
    }

    public func switchProfile(to id: Int64) async {
        guard id != profile?.userID else { return }
        var next: ChatProfile?
        await work("Could not switch the profile") { _ in
            // The core sends as the active profile.
            try await self.current { await self.drainOutgoing() }
            next = try await self.current { try await self.backend.switchProfile(to: id) }
        }
        guard let next else { return }
        sheet = nil
        await adopt(next)
    }

    /// Moves to another profile first, because the core only deletes the active one when it is the
    /// last. Without any left, the shell asks for a new one.
    public func deleteProfile(_ id: Int64) async {
        await work("Could not delete the profile") { generation in
            if id == self.profile?.userID {
                try await self.current { await self.drainOutgoing() }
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
            try await self.readProfiles(for: generation)
        }
    }

    public func muteProfile(_ id: Int64, _ isMuted: Bool) async {
        await work("Could not change the profile") { generation in
            try await self.current { try await self.backend.muteProfile(id, isMuted) }
            try await self.readProfiles(for: generation)
        }
    }

    /// Throws `ChatFailure`, which the form shows beside the field.
    public func rename(_ names: ProfileNames) async throws {
        let generation = sheetGeneration
        try await current { try await self.backend.rename(names) }
        try await readProfiles(for: generation)
    }

    /// `read` gets the bytes from the picker. Nil removes the picture.
    public func setImage(_ read: (@Sendable () async throws -> Data)?) async {
        await work("Could not change the picture") { generation in
            let image = try await self.profileImage(read)
            try await self.current { try await self.backend.set(image) }
            try await self.readProfiles(for: generation)
        }
    }

    func profileImage(
        _ read: (@Sendable () async throws -> Data)?
    ) async throws -> ProfileImage? {
        guard let read else { return nil }
        return try await current { try await self.backend.profileImage(from: read()) }
    }

    @discardableResult
    public func set(_ preferences: ChatPreferences) async -> Bool {
        await work("Could not save the preferences") { generation in
            try await self.current { try await self.backend.set(preferences) }
            try await self.readProfiles(for: generation)
        }
    }

    public func set(_ option: ChatProfile.Option, _ isOn: Bool) async {
        await work("Could not change the setting") { generation in
            try await self.current { try await self.backend.set(option, isOn) }
            try await self.readProfiles(for: generation)
        }
    }

    // MARK: Backup

    /// The passphrase opens every chat, so the owner has to confirm each export, even with the app
    /// lock turned off. An export that nobody waits for any more leaves neither file nor passphrase.
    public func exportArchive() async {
        let request = archiveGeneration
        await work("Could not export") { _ in
            let isConfirmed = await self.authenticate()
            try self.requireArchive(request)
            guard isConfirmed else { throw NotConfirmed() }
            // The core takes no messages meanwhile.
            await self.drainOutgoing()
            try await self.startExport(for: request).value
        }
    }

    /// One after the other, so an abandoned export never removes the file of the next.
    private func startExport(for request: Int) -> Task<Void, any Error> {
        let previous = lastExport
        let export = Task {
            _ = await previous?.result
            try requireArchive(request)
            let result: Result<ArchiveExport, any Error>
            do {
                result = .success(try await backend.exportArchive())
            } catch {
                result = .failure(error)
            }
            guard request == archiveGeneration else {
                await backend.removeArchive()
                throw CancellationError()
            }
            content.archive = try result.get()
        }
        lastExport = export
        return export
    }

    private func requireArchive(_ request: Int) throws {
        guard request == archiveGeneration else { throw CancellationError() }
    }

    public func discardArchive() async {
        archiveGeneration += 1
        content.archive = nil
        await backend.removeArchive()
    }

    // MARK: Network

    public func loadNetwork() async {
        await perform("Could not read the network settings") {
            self.content.network = try await self.currentSheet { try await self.backend.network() }
        }
    }

    @discardableResult
    public func set(_ network: NetworkConfig) async -> Bool {
        await work("Could not save the network settings") { _ in
            try await self.currentSheet { try await self.backend.set(network) }
            self.content.network = network
        }
    }

    public func reconnect() async {
        await work("Could not reconnect") { _ in
            try await self.current { try await self.backend.reconnect() }
        }
    }

    public func loadServers() async {
        await perform("Could not read the servers") {
            try await self.readServers(for: self.sheetGeneration)
        }
    }

    /// Saved servers get their IDs from the core, so both lists are read again after a change.
    private func readServers(for generation: Int) async throws {
        try requireSheet(generation)
        content.operators = try await currentSheet { try await self.backend.operators() }
        content.servers = try await currentSheet { try await self.backend.servers() }
    }

    public func set(_ changed: ServerOperator) async {
        await work("Could not save the operator") { generation in
            let operators = self.content.operators.map { $0.id == changed.id ? changed : $0 }
            try await self.current { try await self.backend.set(operators) }
            try await self.readServers(for: generation)
        }
    }

    @discardableResult
    public func set(_ servers: ServerList) async -> Bool {
        await work("Could not save the servers") { generation in
            try await self.current { try await self.backend.set(servers) }
            try await self.readServers(for: generation)
        }
    }

    /// Nil when the test itself could not run. The alert says why.
    public func test(_ server: ServerAddress) async -> ServerTest? {
        var result: ServerTest?
        await work("Could not test the server") { _ in
            result = try await self.currentSheet { try await self.backend.test(server) }
        }
        return result
    }
}
