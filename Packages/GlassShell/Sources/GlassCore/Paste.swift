// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization

/// One form in which the pasteboard holds an item. The app looks up what the system knows about it,
/// because this package has no type database.
public struct PasteType: Equatable, Sendable {
    public let identifier: String
    let supertypes: Set<String>
    /// The preferred one first.
    let extensions: [String]

    public init(_ identifier: String, supertypes: Set<String> = [], extensions: [String] = []) {
        self.identifier = identifier
        self.supertypes = supertypes
        self.extensions = extensions
    }

    func conforms(to other: String) -> Bool { identifier == other || supertypes.contains(other) }
}

/// The form of a pasteboard item that goes into the composer.
public struct PasteSource: Equatable, Sendable {
    public enum Kind: Sendable {
        case image
        case video
        case file
        /// Only the place of a file. What it is shows when it is read.
        case link
    }

    public let kind: Kind
    /// Its place on the pasteboard.
    public let item: Int
    public let type: PasteType
    /// It was copied as a file, so the name that comes with it is its own.
    public let isFile: Bool
}

public enum PasteChoice: Equatable, Sendable {
    case text
    case attachment(PasteSource)
}

/// What a paste has read. The files are copies in the capture folder.
public enum PastedContent: Equatable, Sendable {
    /// JPEG or PNG, the two formats the core reads.
    case photo(Data)
    case video(URL)
    case file(URL)

    var file: URL? {
        switch self {
        case .photo: nil
        case .video(let file), .file(let file): file
        }
    }
}

/// Decides from the types alone, so that nothing is read before the user pastes.
public enum PasteRule {
    private static let fileURL = "public.file-url"

    /// Not by conformance: source code and contact cards are text too, and go as files.
    private static let strings: Set = [
        "public.text", "public.plain-text", "public.utf8-plain-text", "public.utf16-plain-text",
        "public.utf16-external-plain-text", "com.apple.traditional-mac-plain-text",
    ]
    private static let richText = ["public.rtf", "com.apple.rtfd", "com.apple.flat-rtfd"]
    /// These can hold an animation, which the still copy beside them has lost.
    private static let animated: Set = [
        "com.compuserve.gif", "org.webmproject.webp", "public.heics", "public.avis",
    ]
    /// Worth more than the title or link beside them. A web archive beside a text is only its style.
    private static let beatsText = [
        "public.audio", "public.audiovisual-content", "com.adobe.pdf", "public.archive",
    ]

    /// Nil when there is nothing to paste. The composer holds one attachment, so the first item that
    /// can be one wins, also over text.
    public static func choice(_ items: [[PasteType]], canAttach: Bool) -> PasteChoice? {
        if canAttach {
            for (index, item) in items.enumerated() {
                if let source = source(of: item, at: index) { return .attachment(source) }
            }
        }
        return items.contains(where: hasText) ? .text : nil
    }

    public static func kind(of type: PasteType) -> PasteSource.Kind {
        if type.conforms(to: "public.image") { return .image }
        return type.conforms(to: "public.movie") ? .video : .file
    }

    /// The text beside a file is its name or its path, and nobody means to paste that.
    private static func hasText(_ item: [PasteType]) -> Bool {
        !item.contains { $0.conforms(to: fileURL) }
            && item.contains { strings.contains($0.identifier) || $0.conforms(to: "public.url") }
    }

    private static func source(of item: [PasteType], at index: Int) -> PasteSource? {
        func source(_ type: PasteType, isFile: Bool = false) -> PasteSource {
            PasteSource(kind: kind(of: type), item: index, type: type, isFile: isFile)
        }
        if let link = item.first(where: { $0.conforms(to: fileURL) }) {
            // The Finder adds the icon.
            let own = item.filter {
                isDocument($0) && !$0.extensions.isEmpty && $0.identifier != "com.apple.icns"
            }
            return (own.first { animated.contains($0.identifier) } ?? own.first)
                .map { source($0, isFile: true) }
                ?? PasteSource(kind: .link, item: index, type: link, isFile: true)
        }
        let hasText = hasText(item)
        // Word processors and spreadsheets add a picture of the text.
        if hasText, item.contains(where: { type in richText.contains(where: type.conforms) }) {
            return nil
        }
        let images = item.filter { kind(of: $0) == .image }
        let image =
            images.first { animated.contains($0.identifier) }
            ?? images.first { !$0.extensions.isEmpty } ?? images.first
        // A live photo has both, and goes as a photo.
        if let media = image ?? item.first(where: { kind(of: $0) == .video }) {
            return source(media)
        }
        let files = item.filter { type in
            isDocument(type) && (!hasText || beatsText.contains(where: type.conforms))
        }
        return (files.first { !$0.extensions.isEmpty } ?? files.first).map { source($0) }
    }

    private static func isDocument(_ type: PasteType) -> Bool {
        !strings.contains(type.identifier) && !type.conforms(to: "public.url")
            && (!type.extensions.isEmpty || type.conforms(to: "public.data"))
    }

    /// One plain name with an extension that fits the type, as far as the type has one.
    public static func fileName(_ suggested: String?, type: PasteType) -> String {
        let name = FileName.safe(suggested ?? "")
        let kinds = type.extensions.map { $0.lowercased() }.filter { kind in
            !kind.isEmpty && kind.count <= 16
                && kind.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        let own = name.lastIndex(of: ".").map { name[name.index(after: $0)...].lowercased() }
        guard let preferred = kinds.first, !kinds.contains(own ?? "") else { return name }
        return "\(name).\(preferred)"
    }

    /// Another app can name any path. A file of this app, such as a decrypted copy, is not one that
    /// the user copied. `own` are the folders of this app.
    public static func isForeign(_ file: URL, own: [URL]) -> Bool {
        func parts(_ url: URL) -> [String] {
            let parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return parts.starts(with: ["/", "private"]) ? ["/"] + parts.dropFirst(2) : parts
        }
        let place = parts(file)
        return file.isFileURL && !own.contains { place.starts(with: parts($0)) }
    }
}

/// One load from the pasteboard or the photo library. The system answers it or it is given up,
/// whichever is first.
public final class PasteLoad<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, any Error>?
        var progress: Progress?
        var isCancelled = false
    }
    private let state = Mutex(State())

    private init() {}

    /// `start` runs where the caller does.
    public static func value(
        isolation: isolated (any Actor)? = #isolation, _ start: (PasteLoad) -> Progress
    ) async throws -> Value {
        let load = PasteLoad()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isTooLate = load.state.withLock { state in
                    if !state.isCancelled { state.continuation = continuation }
                    return state.isCancelled
                }
                if isTooLate { return continuation.resume(throwing: CancellationError()) }
                let progress = start(load)
                let isCancelled = load.state.withLock { state in
                    state.progress = progress
                    return state.isCancelled
                }
                if isCancelled { progress.cancel() }
            }
        } onCancel: {
            load.cancel()
        }
    }

    /// Does not run `work` once the paste is given up, because nobody would delete its copy.
    public func answer(_ work: () throws -> Value) {
        let continuation = state.withLock { $0.continuation.take() }
        continuation?.resume(with: Result(catching: work))
    }

    /// Both calls are outside the lock, because the system can answer from within them.
    private func cancel() {
        let (continuation, progress) = state.withLock { state in
            state.isCancelled = true
            return (state.continuation.take(), state.progress)
        }
        progress?.cancel()
        continuation?.resume(throwing: CancellationError())
    }
}
