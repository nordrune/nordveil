// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import Observation
import SwiftUI
import UIKit

/// Takes what was shared and hands it to the app, which asks for the chat behind its lock. There is
/// no core and no chat in here: two cores on one store would break its encryption.
final class ShareViewController: UIViewController {
    private let progress = ShareProgress()
    private var work: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        isModalInPresentation = true
        let screen = UIHostingController(
            rootView: ShareProgressView(
                progress: progress, cancel: { [weak self] in self?.cancel() },
                done: { [weak self] in self?.finish() }))
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
    }

    /// Not earlier, because `openApp` needs the responder chain of the window.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard work == nil else { return }
        work = Task { await hand() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        work?.cancel()
    }

    private func hand() async {
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        do {
            guard let store = PendingShareStore.inAppGroup() else { throw ShareProblem.noAppGroup }
            store.sweep(at: .now)
            let id = try await ShareStager(store: store).stage(items)
            guard !Task.isCancelled else { return store.remove(id) }
            // The app also looks for it when it opens, so nothing is lost where this fails.
            if await openApp(ShareHandoff.url(for: id)) {
                finish()
            } else {
                progress.state = .ready
            }
        } catch {
            guard !Task.isCancelled else { return }
            progress.state = .failed(ShellModel.describe(error))
        }
    }

    /// `NSExtensionContext.open` does nothing in a share extension, and there is no shared
    /// application here. The one that shows this view is up the responder chain.
    private func openApp(_ url: URL) async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                return await withCheckedContinuation { continuation in
                    application.open(url, options: [:]) { continuation.resume(returning: $0) }
                }
            }
            responder = current.next
        }
        return false
    }

    private func cancel() {
        work?.cancel()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func finish() { extensionContext?.completeRequest(returningItems: nil) }
}

@MainActor
@Observable
private final class ShareProgress {
    enum State: Equatable {
        case working
        /// Complete, but iOS did not open the app.
        case ready
        case failed(String)
    }

    var state = State.working
}

private struct ShareProgressView: View {
    let progress: ShareProgress
    let cancel: () -> Void
    let done: () -> Void

    private var app: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(app)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if progress.state != .ready {
                            Button("Cancel", action: cancel)
                                .accessibilityIdentifier("shareExtension.cancel")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if progress.state == .ready {
                            Button("Done", action: done)
                                .accessibilityIdentifier("shareExtension.done")
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch progress.state {
        case .working: ProgressView("Preparing")
        case .ready:
            ContentUnavailableView(
                "Open \(app) to pick a chat", systemImage: "bubble",
                description: Text("What you shared waits there for 10 minutes."))
        case .failed(let reason):
            ContentUnavailableView(
                "Could not share this", systemImage: "exclamationmark.triangle",
                description: Text(reason))
        }
    }
}
