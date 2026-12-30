// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import Foundation
    import GlassCore
    import UniformTypeIdentifiers

    extension PasteType {
        static func known(_ identifier: String) -> PasteType {
            let type = UTType(identifier)
            let preferred = type?.preferredFilenameExtension.map { [$0] } ?? []
            return PasteType(
                identifier, supertypes: Set((type?.supertypes ?? []).map(\.identifier)),
                extensions: preferred + (type?.tags[.filenameExtension] ?? []))
        }
    }

    enum PasteReader {
        /// Asks for the data before it returns, while the system still knows that the user pastes.
        @MainActor
        static func read(
            _ source: PasteSource, from provider: NSItemProvider
        ) -> Task<PastedContent, any Error> {
            Task.immediate {
                switch source.kind {
                case .image:
                    let name = PasteRule.fileName(provider.suggestedName, type: source.type)
                    return try await content(
                        of: try await data(source.type, from: provider), name: name)
                case .video: return .video(try await file(source, from: provider))
                case .file: return .file(try await file(source, from: provider))
                case .link: return try await content(of: try await linkedFile(from: provider))
                }
            }
        }

        @MainActor
        private static func data(
            _ type: PasteType, from provider: NSItemProvider
        ) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) {
                    @Sendable data, error in
                    answer(continuation) {
                        guard let data else { throw error ?? ChatFailure.unreadableFile }
                        return data
                    }
                }
            }
        }

        /// The system deletes its own file when the handler returns.
        @MainActor
        private static func file(
            _ source: PasteSource, from provider: NSItemProvider
        ) async throws -> URL {
            let suggested = provider.suggestedName
            return try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: source.type.identifier) {
                    @Sendable file, error in
                    answer(continuation) {
                        guard let file else { throw error ?? ChatFailure.unreadableFile }
                        let name = suggested ?? (source.isFile ? file.lastPathComponent : nil)
                        return try Captures.keep(
                            file, name: PasteRule.fileName(name, type: source.type))
                    }
                }
            }
        }

        @MainActor
        private static func linkedFile(from provider: NSItemProvider) async throws -> URL {
            try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { @Sendable link, error in
                    answer(continuation) {
                        guard let link else { throw error ?? ChatFailure.unreadableFile }
                        return try copy(link)
                    }
                }
            }
        }

        private static func answer<Value: Sendable>(
            _ continuation: CheckedContinuation<Value, any Error>, _ work: () throws -> Value
        ) {
            do {
                continuation.resume(returning: try work())
            } catch {
                continuation.resume(throwing: error)
            }
        }

        private static func copy(_ link: URL) throws -> URL {
            guard PasteRule.isForeign(link, home: .homeDirectory) else {
                throw ChatFailure.unreadableFile
            }
            let isScoped = link.startAccessingSecurityScopedResource()
            defer { if isScoped { link.stopAccessingSecurityScopedResource() } }
            guard try link.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ChatFailure.unreadableFile
            }
            return try Captures.keep(link, name: link.lastPathComponent)
        }

        /// Animations and drawings go as files.
        @concurrent
        private static func content(of data: Data, name: String) async throws -> PastedContent {
            if let photo = try await ImageStripper.photo(data) { return .photo(photo) }
            return .file(try Captures.write(data, name: name))
        }

        /// Only its name says what a linked file is.
        @concurrent
        private static func content(of file: URL) async throws -> PastedContent {
            let type = UTType(filenameExtension: file.pathExtension)?.identifier ?? ""
            switch PasteRule.kind(of: .known(type)) {
            case .video: return .video(file)
            case .file, .link: return .file(file)
            case .image:
                do {
                    guard let photo = try await ImageStripper.photo(Data(contentsOf: file)) else {
                        return .file(file)
                    }
                    Captures.remove(file)
                    return .photo(photo)
                } catch {
                    Captures.remove(file)
                    throw error
                }
            }
        }
    }
#endif
