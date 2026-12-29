// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import GlassCore
import GlassShell
import LocalAuthentication
import SwiftUI

@main
struct NordveilApp: App {
    private static let requiresUnlockKey = "requiresUnlock"

    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ShellModel
    private let lifecycle: CoreLifecycle?

    init() {
        let requiresUnlock = UserDefaults.standard.bool(forKey: Self.requiresUnlockKey)
        let backend: any ChatBackend
        var activity: CoreActivity?
        if let transport = UpstreamCore.makeTransport() {
            let host = CoreHost(session: CoreSession(transport: transport))
            let client = ChatClient(link: host)
            let linked = CoreActivity(client: client, latch: host.suspension)
            lifecycle = CoreLifecycle(activity: linked)
            activity = linked
            backend = client
        } else {
            lifecycle = nil
            backend = SampleBackend()
        }
        _model = State(
            initialValue: ShellModel(
                isCoreLinked: lifecycle != nil,
                requiresAuthentication: requiresUnlock,
                backend: backend,
                authenticate: DeviceOwner.authenticate,
                waitForCore: { [activity] in await activity?.settled() }
            ))
    }

    var body: some Scene {
        WindowGroup {
            ShellRootView(model: model)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // First, because the reload that the gate starts waits for this resume.
                    lifecycle?.enter(phase)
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
