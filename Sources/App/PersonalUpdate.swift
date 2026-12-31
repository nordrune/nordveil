// SPDX-License-Identifier: AGPL-3.0-only
#if PERSONAL_OTA
    import Foundation
    import GlassCore
    import GlassShell
    import Observation
    import SwiftUI

    /// `meta.json` of `scripts/mac-ota.sh`. Only builds that their owner signs and hosts have this.
    struct PersonalUpdate: Decodable, Equatable {
        private static let session = URLSession(configuration: .ephemeral)

        let version: String
        let build: String
        let commit: String
        let manifestUrl: URL
        let sizeBytes: Int?

        /// Names one build, also when another commit has the same number.
        var release: String { "\(version)-\(build)-\(commit)" }

        var size: String? {
            guard let sizeBytes, sizeBytes > 0 else { return nil }
            return String(format: "%.1f MB", Double(sizeBytes) / 1_048_576)
        }

        /// A build from another commit can have the same number, when both branches are as long.
        func isNewer(thanBuild current: String, commit currentCommit: String) -> Bool {
            guard let next = Int(build), let current = Int(current) else { return false }
            return next > current
                || next == current && !currentCommit.isEmpty && commit != currentCommit
        }

        /// Nil unless the manifest is on the page that named it.
        func installer(from page: URL) -> URL? {
            guard manifestUrl.scheme == "https", manifestUrl.host() == page.host() else {
                return nil
            }
            var link = URLComponents()
            link.scheme = "itms-services"
            link.host = ""
            link.queryItems = [
                URLQueryItem(name: "action", value: "download-manifest"),
                URLQueryItem(name: "url", value: manifestUrl.absoluteString),
            ]
            return link.url
        }

        /// Nil when there is nothing newer. Throws when the page does not answer.
        static func find(
            in info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        ) async throws -> (update: PersonalUpdate, installer: URL)? {
            guard let page = (info["OTA_META_URL"] as? String).flatMap(URL.init(string:)),
                page.scheme == "https"
            else { return nil }
            let request = URLRequest(
                url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            let (data, response) = try await Self.session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let update = try JSONDecoder().decode(PersonalUpdate.self, from: data)
            guard
                update.isNewer(
                    thanBuild: info["CFBundleVersion"] as? String ?? "",
                    commit: info["OTA_COMMIT"] as? String ?? ""),
                let installer = update.installer(from: page)
            else { return nil }
            return (update, installer)
        }
    }

    /// Asks the page for a newer build. The banner and the settings share one, and it stays silent
    /// when the page cannot be reached, because that only means the VPN is off.
    @MainActor
    @Observable
    final class PersonalUpdateChecker {
        private static let dismissedKey = "personalUpdateDismissed"
        private static let minimumCheckInterval = Duration.seconds(60)
        private static let failureBackoffInterval = Duration.seconds(120)

        private(set) var availableUpdate: (update: PersonalUpdate, installer: URL)?
        /// The build whose banner was closed. The next one shows it again.
        private var dismissedRelease: String?
        @ObservationIgnored private var isChecking = false
        @ObservationIgnored private var nextCheck: ContinuousClock.Instant?
        @ObservationIgnored private let defaults: UserDefaults
        @ObservationIgnored private let respectSimulatorGuard: Bool

        init(defaults: UserDefaults = .standard, respectSimulatorGuard: Bool = true) {
            self.defaults = defaults
            self.respectSimulatorGuard = respectSimulatorGuard
            dismissedRelease = defaults.string(forKey: Self.dismissedKey)
        }

        var isBannerDismissed: Bool {
            availableUpdate.map { $0.update.release == dismissedRelease } ?? false
        }

        var showsBanner: Bool { availableUpdate != nil && !isBannerDismissed }

        func checkIfNeeded(force: Bool = false) async {
            #if targetEnvironment(simulator)
                if respectSimulatorGuard { return }
            #endif
            guard !isChecking else { return }
            if !force, let nextCheck, .now < nextCheck { return }
            isChecking = true
            defer { isChecking = false }
            do {
                availableUpdate = try await PersonalUpdate.find()
                nextCheck = .now + Self.minimumCheckInterval
            } catch {
                // Closing the settings cancels their check, which says nothing about the page.
                guard !Task.isCancelled else { return }
                nextCheck = .now + Self.failureBackoffInterval
            }
        }

        /// The settings still offer the build.
        func dismissBanner() {
            guard let release = availableUpdate?.update.release else { return }
            defaults.set(release, forKey: Self.dismissedKey)
            dismissedRelease = release
        }
    }

    struct PersonalUpdateBanner: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.openURL) private var openURL
        let checker: PersonalUpdateChecker

        var body: some View {
            if checker.showsBanner, let found = checker.availableUpdate {
                HStack(spacing: Space.sm) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text("Update ready").font(.subheadline.weight(.semibold))
                        detail(found.update)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                    install(found.installer)
                    dismiss
                }
                .padding(.leading, Space.md)
                .padding(.trailing, Space.xs)
                .padding(.vertical, Space.xs)
                .shellGlassSurface(in: .capsule, interactive: true)
                // One line has no room for more, and the settings offer the same at every size.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("ota.banner")
            }
        }

        /// Without the size where the screen is narrow.
        private func detail(_ update: PersonalUpdate) -> some View {
            let build = "\(update.version) (\(update.build))"
            return ViewThatFits(in: .horizontal) {
                if let size = update.size { Text("\(build) · \(size)") }
                Text(build)
            }
        }

        private func install(_ installer: URL) -> some View {
            Button {
                openURL(installer)
            } label: {
                Text("Install")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.black : .white)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.sm)
                    .background(.tint, in: .capsule)
                    .frame(minHeight: Space.touch)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityIdentifier("ota.install")
        }

        private var dismiss: some View {
            Button {
                withAnimation(reduceMotion ? nil : .default) { checker.dismissBanner() }
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Space.touch, height: Space.touch)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss update")
            .accessibilityIdentifier("ota.dismiss")
        }
    }

    struct PersonalUpdatePill: View {
        @Environment(\.openURL) private var openURL
        let checker: PersonalUpdateChecker

        var body: some View {
            VStack(spacing: 0) {
                if let found = checker.availableUpdate {
                    Button {
                        openURL(found.installer)
                    } label: {
                        Label(
                            "Install \(found.update.version) (\(found.update.build))",
                            systemImage: "arrow.down.circle"
                        )
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, Space.lg)
                        .frame(minHeight: Space.touch)
                        .shellGlassSurface(in: .capsule, interactive: true)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, Space.sm)
                    .accessibilityIdentifier("settings.update")
                }
            }
            .frame(maxWidth: .infinity)
            .task { await checker.checkIfNeeded(force: true) }
        }
    }
#endif
