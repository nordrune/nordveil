// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore
import GlassShell
import LocalAuthentication
import SwiftUI

@main
struct GlassClientApp: App {
    private static let requiresUnlockKey = "requiresUnlock"

    @Environment(\.scenePhase) private var scenePhase
    @State private var model = ShellModel(
        isCoreLinked: UpstreamCore.makeTransport() != nil,
        requiresAuthentication: UserDefaults.standard.bool(
            forKey: GlassClientApp.requiresUnlockKey),
        load: SampleData.load,
        authenticate: DeviceOwner.authenticate
    )

    var body: some Scene {
        WindowGroup {
            ShellRootView(model: model)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.send(.phase(PrivacyGate.Phase(phase), at: .now))
                }
                .onChange(of: model.gate.requiresAuthentication) { _, required in
                    UserDefaults.standard.set(required, forKey: Self.requiresUnlockKey)
                }
        }
    }
}

extension PrivacyGate.Phase {
    fileprivate init(_ phase: ScenePhase) {
        switch phase {
        case .active: self = .active
        case .background: self = .background
        default: self = .inactive
        }
    }
}

private enum DeviceOwner {
    @Sendable static func authenticate() async -> Bool {
        let reason = "Unlock your conversations"
        return
            (try? await LAContext().evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
