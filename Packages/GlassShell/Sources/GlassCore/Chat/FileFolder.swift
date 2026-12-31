// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How much the encrypted attachments take on this device, of all profiles together.
public struct FileUsage: Equatable, Sendable {
    public let count: Int
    public let bytes: Int64

    public init(count: Int, bytes: Int64) {
        self.count = count
        self.bytes = bytes
    }

    public var detail: String {
        guard count > 0 else { return "None" }
        let size = bytes.formatted(.byteCount(style: .file))
        return "\(count.formatted()) \(count == 1 ? "file" : "files"), \(size)"
    }
}

/// The core's folder of encrypted attachments. The folder itself always stays, because the core
/// writes into it without making it again.
public struct FileFolder: Sendable {
    private let root: URL

    public init(root: URL) { self.root = root }

    public func usage() -> FileUsage {
        let sizes = files().map { $0.size }
        return FileUsage(count: sizes.count, bytes: sizes.reduce(0, +))
    }

    /// One file that cannot be deleted does not stop the others, but it is reported.
    public func removeAll() throws {
        var failure: (any Error)?
        for file in files() {
            do { try FileManager.default.removeItem(at: file.url) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private func files() -> [(url: URL, size: Int64)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let found =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: Array(keys))) ?? []
        return found.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                values.isRegularFile == true
            else { return nil }
            return (url, Int64(values.fileSize ?? 0))
        }
    }
}
