// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import Foundation
    import GlassCore
    import UniformTypeIdentifiers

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
            try await PasteLoad.value { load in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) {
                    @Sendable data, error in
                    load.answer {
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
            return try await PasteLoad.value { load in
                provider.loadFileRepresentation(forTypeIdentifier: source.type.identifier) {
                    @Sendable file, error in
                    load.answer {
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
            let link = try await PasteLoad.value { load in
                provider.loadObject(ofClass: URL.self) { @Sendable link, error in
                    load.answer {
                        guard let link else { throw error ?? ChatFailure.unreadableFile }
                        return link
                    }
                }
            }
            return try await copy(link)
        }

        /// The databases and attachments are in the App Group, outside the home folder.
        private static var ownFolders: [URL] {
            let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
            let shared = group.flatMap {
                FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
            }
            return [.homeDirectory, .temporaryDirectory, Bundle.main.bundleURL]
                + (shared.map { [$0] } ?? [])
        }

        /// The coordinator blocks its thread while a cloud provider fetches the file, until the paste
        /// is given up. Links inside a folder of another app resolve only while it is open to this one.
        @MainActor
        private static func copy(_ link: URL) async throws -> URL {
            let own = ownFolders
            // Apple lets any thread cancel a coordinator.
            nonisolated(unsafe) let coordinator = NSFileCoordinator()
            return try await PasteLoad.value { load in
                let progress = Progress(totalUnitCount: 1)
                progress.cancellationHandler = { coordinator.cancel() }
                DispatchQueue.global(qos: .userInitiated).async {
                    let isScoped = link.startAccessingSecurityScopedResource()
                    defer { if isScoped { link.stopAccessingSecurityScopedResource() } }
                    guard PasteRule.isForeign(link, own: own) else {
                        return load.answer { throw ChatFailure.unreadableFile }
                    }
                    var problem: NSError?
                    coordinator.coordinate(readingItemAt: link, error: &problem) { file in
                        load.answer {
                            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
                            guard PasteRule.isForeign(file, own: own), values.isRegularFile == true
                            else { throw ChatFailure.unreadableFile }
                            return try Captures.keep(file, name: file.lastPathComponent)
                        }
                    }
                    load.answer { throw problem ?? ChatFailure.unreadableFile }
                }
                return progress
            }
        }

        /// Animations and drawings go as files.
        @concurrent
        private static func content(of data: Data, name: String) async throws -> PastedContent {
            if ImageStripper.isPhoto(data) { return .photo(data) }
            return .file(try Captures.write(data, name: name))
        }

        /// Leaves the file where it is, because the model deletes it.
        @concurrent
        static func content(
            ofShared file: URL, kind: PendingShare.Kind
        ) async throws -> PastedContent {
            switch kind {
            case .video: return .video(file)
            case .file: return .file(file)
            case .photo:
                guard ImageStripper.isPhoto(at: file) else { return .file(file) }
                return .photo(try Data(contentsOf: file))
            }
        }

        /// Only its name says what a linked file is.
        @concurrent
        private static func content(of file: URL) async throws -> PastedContent {
            let type = UTType(filenameExtension: file.pathExtension)?.identifier ?? ""
            switch PasteRule.kind(of: .known(type)) {
            case .video: return .video(file)
            case .file, .link: return .file(file)
            case .image:
                guard ImageStripper.isPhoto(at: file) else { return .file(file) }
                do {
                    let data = try Data(contentsOf: file)
                    Captures.remove(file)
                    return .photo(data)
                } catch {
                    Captures.remove(file)
                    throw error
                }
            }
        }
    }
#endif
