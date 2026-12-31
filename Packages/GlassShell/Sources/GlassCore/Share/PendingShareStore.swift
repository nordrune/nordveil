// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The folder in the App Group where the share extension leaves what was shared until the user has
/// picked a chat. Each share has a folder of its own. Its manifest is written last, so a share
/// without one is not complete.
public struct PendingShareStore: Sendable {
    static let folder = "PendingShare"
    /// Seconds after which nobody comes for a share any more.
    static let lifetime: TimeInterval = 600
    private static let manifest = "share.json"
    private static let manifestLimit: Int64 = 2_000_000

    private let root: URL
    /// Nil only in tests, where the system has no file protection.
    private let protection: [FileAttributeKey: any Sendable]?

    public init(root: URL, protection: [FileAttributeKey: any Sendable]?) {
        self.root = root
        self.protection = protection
    }

    #if canImport(Darwin)
        /// The same place for the app and its extension. Nil in a build without the App Group.
        public static func inAppGroup(of bundle: Bundle = .main) -> PendingShareStore? {
            let group = bundle.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
            let container = group.flatMap {
                FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
            }
            return container.map {
                PendingShareStore(
                    root: $0.appending(path: folder),
                    protection: [.protectionKey: FileProtectionType.complete])
            }
        }
    #endif

    private func folder(of id: UUID) -> URL { root.appending(path: id.uuidString) }
    private func files(of id: UUID) -> URL { folder(of: id).appending(path: "files") }

    // MARK: Extension

    public func begin() throws -> UUID {
        let id = UUID()
        try FileManager.default.createDirectory(
            at: files(of: id), withIntermediateDirectories: true, attributes: protection)
        #if canImport(Darwin)
            var (place, values) = (root, URLResourceValues())
            values.isExcludedFromBackup = true
            try place.setResourceValues(values)
        #endif
        return id
    }

    /// A protected copy of a file the system only lends. Returns the name it has here.
    public func keep(_ lent: URL, name: String, in id: UUID) throws -> String {
        let size = try Self.size(of: lent)
        guard size <= MessageFile.sizeLimit else { throw ChatFailure.fileTooLarge }
        let folder = files(of: id)
        let free = FileName.unique(FileName.safe(name)) {
            FileManager.default.fileExists(
                atPath: folder.appending(path: $0).path(percentEncoded: false))
        }
        let file = folder.appending(path: free)
        do {
            try FileManager.default.copyItem(at: lent, to: file)
            try protect(file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return free
    }

    public func finish(_ id: UUID, _ share: PendingShare) throws {
        guard share.isValid else { throw ChatFailure.unreadableFile }
        let file = folder(of: id).appending(path: Self.manifest)
        try JSONEncoder().encode(share).write(to: file, options: .atomic)
        try protect(file)
    }

    // MARK: App

    /// Throws for a share that is gone, incomplete, or not one of ours.
    func read(_ id: UUID) throws -> PendingShare {
        let file = folder(of: id).appending(path: Self.manifest)
        guard try Self.size(of: file) <= Self.manifestLimit else {
            throw ChatFailure.unreadableFile
        }
        let share = try JSONDecoder().decode(PendingShare.self, from: Data(contentsOf: file))
        guard share.isValid else { throw ChatFailure.unreadableFile }
        for item in share.items {
            _ = try Self.size(of: files(of: id).appending(path: item.name))
        }
        return share
    }

    /// Moves a file to the place of an empty one that the app has reserved.
    func move(_ item: PendingShare.Item, of id: UUID, to reserved: URL) throws {
        try? FileManager.default.removeItem(at: reserved)
        try FileManager.default.moveItem(
            at: files(of: id).appending(path: item.name), to: reserved)
        try protect(reserved)
    }

    /// The last complete share that somebody may still come for.
    func newest(at now: Date) -> UUID? {
        shares().filter { !isStale($0, at: now) }
            .filter { id in
                (try? Self.size(of: folder(of: id).appending(path: Self.manifest))) != nil
            }
            .max { changed($0) < changed($1) }
    }

    // MARK: Both

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(of: id))
    }

    /// Deletes what an ended app or extension has left. A share that is being written or handed over
    /// at this moment is younger, and stays.
    public func sweep(at now: Date) {
        for id in shares() where isStale(id, at: now) { remove(id) }
    }

    private func shares() -> [UUID] {
        let names = try? FileManager.default.contentsOfDirectory(
            atPath: root.path(percentEncoded: false))
        return (names ?? []).compactMap(UUID.init)
    }

    /// Also after the clock was set back, which would keep a share for as long as that.
    private func isStale(_ id: UUID, at now: Date) -> Bool {
        abs(now.timeIntervalSince(changed(id))) > Self.lifetime
    }

    private func changed(_ id: UUID) -> Date {
        [folder(of: id), files(of: id)].compactMap { place in
            let path = place.path(percentEncoded: false)
            return (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate]
                as? Date
        }.max() ?? .distantPast
    }

    private func protect(_ file: URL) throws {
        guard let protection else { return }
        try FileManager.default.setAttributes(
            protection, ofItemAtPath: file.path(percentEncoded: false))
    }

    /// Throws for a folder and for a link, which could lead anywhere.
    private static func size(of file: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(
            atPath: file.path(percentEncoded: false))
        guard attributes[.type] as? FileAttributeType == .typeRegular,
            let size = attributes[.size] as? NSNumber
        else { throw ChatFailure.unreadableFile }
        return size.int64Value
    }
}
