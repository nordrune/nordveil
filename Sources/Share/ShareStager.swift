// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GlassCore
import UIKit
import UniformTypeIdentifiers

enum ShareProblem: LocalizedError {
    case noAppGroup
    case nothing
    case unreadable
    case textTooLong

    var errorDescription: String? {
        switch self {
        case .noAppGroup: "This build was not signed correctly, so it cannot take anything."
        case .nothing: "There is nothing here that can be shared."
        case .unreadable: "This could not be read. Check your connection and free space."
        case .textTooLong: "This text is too long to share."
        }
    }
}

/// Copies what another app has shared into the folder that the app reads. Files go from disk to
/// disk, because iOS ends an extension that takes too much memory. One comes after the other for the
/// same reason.
@MainActor
struct ShareStager {
    let store: PendingShareStore

    func stage(_ items: [NSExtensionItem]) async throws -> UUID {
        let providers = items.flatMap { $0.attachments ?? [] }
        let plan = SharePlan(
            providers.map { $0.registeredTypeIdentifiers.map(PasteType.known) })
        let id = try store.begin()
        do {
            var texts: [String] = []
            var files: [PendingShare.Item] = []
            var skipped = plan.skipped
            var failure: (any Error)?
            for part in plan.parts {
                try Task.checkCancellation()
                do {
                    switch part {
                    case .text(let index): texts.append(try await text(from: providers[index]))
                    case .attachment(let source):
                        files.append(try await file(source, from: providers[source.item], in: id))
                    }
                } catch {
                    try Task.checkCancellation()
                    skipped += 1
                    failure = failure ?? (error is ChatFailure ? error : ShareProblem.unreadable)
                }
            }
            if texts.isEmpty, files.isEmpty {
                texts = items.compactMap { $0.attributedContentText?.string }
            }
            let text = SharePlan.joined(texts)
            guard text != nil || !files.isEmpty else { throw failure ?? ShareProblem.nothing }
            guard (text?.utf8.count ?? 0) <= PendingShare.textLimit else {
                throw ShareProblem.textTooLong
            }
            try Task.checkCancellation()
            try store.finish(id, PendingShare(text: text, items: files, skipped: skipped))
            return id
        } catch {
            store.remove(id)
            throw error
        }
    }

    private func text(from provider: NSItemProvider) async throws -> String {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            return try await link(from: provider).absoluteString
        }
        return try await PasteLoad.value { load in
            provider.loadObject(ofClass: String.self) { @Sendable text, error in
                load.answer {
                    guard let text else { throw error ?? ShareProblem.nothing }
                    return text
                }
            }
        }
    }

    private func link(from provider: NSItemProvider) async throws -> URL {
        try await PasteLoad.value { load in
            provider.loadObject(ofClass: URL.self) { @Sendable link, error in
                load.answer {
                    guard let link else { throw error ?? ShareProblem.nothing }
                    return link
                }
            }
        }
    }

    private func file(
        _ source: PasteSource, from provider: NSItemProvider, in id: UUID
    ) async throws -> PendingShare.Item {
        if source.kind == .link {
            return try await linkedFile(try await link(from: provider), in: id)
        }
        let suggested = provider.suggestedName
        let store = store
        let kind = Self.kind(source.kind)
        return try await PasteLoad.value { load in
            // The system deletes its own file when the handler returns.
            provider.loadFileRepresentation(forTypeIdentifier: source.type.identifier) {
                @Sendable file, error in
                load.answer {
                    guard let file else { throw error ?? ShareProblem.nothing }
                    let name = PasteRule.fileName(
                        suggested ?? file.lastPathComponent, type: source.type)
                    return PendingShare.Item(
                        kind: kind, name: try store.keep(file, name: name, in: id))
                }
            }
        }
    }

    private nonisolated static func kind(_ kind: PasteSource.Kind) -> PendingShare.Kind {
        switch kind {
        case .image: .photo
        case .video: .video
        case .file, .link: .file
        }
    }

    /// Another app can name any path, also one of ours. The coordinator blocks its thread while a
    /// cloud provider fetches the file, until the share is given up.
    private func linkedFile(_ link: URL, in id: UUID) async throws -> PendingShare.Item {
        let own = Self.ownFolders
        let store = store
        // Apple lets any thread cancel a coordinator.
        nonisolated(unsafe) let coordinator = NSFileCoordinator()
        return try await PasteLoad.value { load in
            let progress = Progress(totalUnitCount: 1)
            progress.cancellationHandler = { coordinator.cancel() }
            DispatchQueue.global(qos: .userInitiated).async {
                let isScoped = link.startAccessingSecurityScopedResource()
                defer { if isScoped { link.stopAccessingSecurityScopedResource() } }
                guard PasteRule.isForeign(link, own: own) else {
                    return load.answer { throw ShareProblem.nothing }
                }
                var problem: NSError?
                coordinator.coordinate(readingItemAt: link, error: &problem) { file in
                    load.answer {
                        guard PasteRule.isForeign(file, own: own) else {
                            throw ShareProblem.nothing
                        }
                        let type = UTType(filenameExtension: file.pathExtension)?.identifier
                        return PendingShare.Item(
                            kind: Self.kind(PasteRule.kind(of: .known(type ?? ""))),
                            name: try store.keep(file, name: file.lastPathComponent, in: id))
                    }
                }
                load.answer { throw problem ?? ShareProblem.nothing }
            }
            return progress
        }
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
}
