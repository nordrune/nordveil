// SPDX-License-Identifier: AGPL-3.0-only
#if PERSONAL_OTA
    import Foundation
    import GlassCore
    import GlassShell
    import SwiftUI

    /// `meta.json` of `scripts/mac-ota.sh`. Only builds that their owner signs and hosts have this.
    struct PersonalUpdate: Decodable, Equatable {
        private static let session = URLSession(configuration: .ephemeral)

        let version: String
        let build: String
        let commit: String
        let manifestUrl: URL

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

        /// Nil when there is nothing newer, and when the page does not answer.
        static func find(
            in info: [String: Any] = Bundle.main.infoDictionary ?? [:]
        ) async -> (update: PersonalUpdate, installer: URL)? {
            guard let page = (info["OTA_META_URL"] as? String).flatMap(URL.init(string:)),
                page.scheme == "https"
            else { return nil }
            let request = URLRequest(
                url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            guard
                let (data, response) = try? await Self.session.data(for: request),
                (response as? HTTPURLResponse)?.statusCode == 200,
                let update = try? JSONDecoder().decode(PersonalUpdate.self, from: data),
                update.isNewer(
                    thanBuild: info["CFBundleVersion"] as? String ?? "",
                    commit: info["OTA_COMMIT"] as? String ?? ""),
                let installer = update.installer(from: page)
            else { return nil }
            return (update, installer)
        }
    }

    struct PersonalUpdatePill: View {
        @Environment(\.openURL) private var openURL
        @State private var found: (update: PersonalUpdate, installer: URL)?

        var body: some View {
            VStack(spacing: 0) {
                if let found {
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
            .task { found = await PersonalUpdate.find() }
        }
    }
#endif
