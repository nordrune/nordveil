// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import GlassCore
import GlassShell
import LocalAuthentication
import SwiftUI

@main
struct NordveilApp: App {
    private static let requiresUnlockKey = "requiresUnlock"
    private static let lockDelayKey = "lockDelaySeconds"
    private static let incognitoKey = "incognitoByDefault"
    private static let routingKey = "showsMessageStatus"
    private static let developerKey = "showsDeveloperOptions"
    private static let deliveryKey = "deliveryMode"
    private static let alertPreviewKey = "alertPreview"
    private static let callsKey = "callsEnabled"

    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ShellModel
    #if PERSONAL_OTA
        @State private var personalUpdater = PersonalUpdateChecker()
    #endif
    private let lifecycle: CoreLifecycle?
    private let refreshTask: RefreshTask?
    private let notifications = NotificationBridge()
    private let callVideo: CallVideo

    init() {
        let defaults = UserDefaults.standard
        let lockDelay = (defaults.object(forKey: Self.lockDelayKey) as? Int).flatMap(LockDelay.init)
        let backend: any ChatBackend
        let alerts = AlertOptions(
            mode: defaults.string(forKey: Self.deliveryKey).flatMap(DeliveryMode.init) ?? .off,
            preview: defaults.string(forKey: Self.alertPreviewKey).flatMap(PreviewMode.init)
                ?? .hidden)
        var activity: CoreActivity?
        var refresh: BackgroundRefresh?
        let audio = CallAudio()
        let engine: WebRTCCallEngine
        let calls: CallCenter
        let makeCalls = { (backend: any CallBackend, engine: WebRTCCallEngine) in
            CallCenter(
                isEnabled: defaults.object(forKey: Self.callsKey) as? Bool ?? true,
                backend: backend, engine: engine, system: CallKitBridge(audio: audio),
                ringer: AppRinger())
        }
        if UpstreamCore.isLinked {
            let host = CoreHost(makeSession: { CoreSession(transport: UpstreamCore.transport()) })
            let client = ChatClient(link: host)
            let linked = CoreActivity(client: client, latch: host.suspension)
            let round = BackgroundRefresh(
                client: client, activity: linked, router: host.router,
                post: notifications.post)
            engine = WebRTCCallEngine(audio: audio) { try await host.mediaFrames(for: $0) }
            calls = makeCalls(client, engine)
            lifecycle = CoreLifecycle(activity: linked, refresh: round, calls: calls)
            activity = linked
            refresh = round
            backend = client
        } else {
            lifecycle = nil
            let sample = SampleBackend()
            // Never a call that only looks encrypted.
            engine = WebRTCCallEngine(audio: audio) { _ in throw CoreError.invalidMediaKey }
            calls = makeCalls(sample, engine)
            backend = sample
        }
        callVideo = CallVideo(engine: engine)
        let shares = PendingShareStore.inAppGroup()
        // What was still waiting for a chat when the app ended, also while it stays locked.
        Task.detached(priority: .utility) { shares?.sweep(at: .now) }
        let model = ShellModel(
            isCoreLinked: lifecycle != nil,
            requiresAuthentication: defaults.bool(forKey: Self.requiresUnlockKey),
            lockDelay: lockDelay ?? .standard,
            incognitoByDefault: defaults.bool(forKey: Self.incognitoKey),
            showsRouting: defaults.bool(forKey: Self.routingKey),
            showsDeveloperOptions: defaults.bool(forKey: Self.developerKey),
            appearance: AppearanceOptions(defaults: defaults),
            reactionOptions: ReactionOptions(defaults: defaults),
            setAppIcon: AppIcon.set,
            alerts: alerts,
            split: SplitState(defaults: defaults),
            saveSplit: { $0.save(to: .standard) },
            // The sample chats have no store, and their drafts must not wait for real ones.
            drafts: lifecycle == nil ? nil : DraftKeychain(),
            shares: shares,
            voice: SystemVoice.tools(),
            calls: calls,
            backend: backend,
            authenticate: DeviceOwner.authenticate,
            decode: ImagePicture.decode,
            images: ImageStripper(),
            mover: NearbyMover(),
            forgetDevice: { [notifications] in
                RefreshTask.cancelAll()
                notifications.removeAll()
            },
            askForAlerts: notifications.requestPermission,
            waitForCore: { [activity] in await activity?.settled() }
        )
        // What the user has sent reaches the core before it stops.
        activity?.outgoing = model
        _model = State(initialValue: model)
        refreshTask =
            if let lifecycle, let refresh {
                RefreshTask(refresh: refresh, lifecycle: lifecycle) { model.alerts }
            } else {
                nil
            }
    }

    private var root: ShellRootView {
        #if PERSONAL_OTA
            ShellRootView(
                model: model, callVideo: callVideo,
                topBanner: AnyView(PersonalUpdateBanner(checker: personalUpdater)),
                settingsAccessory: AnyView(PersonalUpdatePill(checker: personalUpdater)))
        #else
            ShellRootView(model: model, callVideo: callVideo)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            root
                .background { WindowAppearance(mode: model.shownAppearance) }
                .onChange(of: model.shownAppearance, initial: true) { _, mode in
                    WindowAppearance.apply(mode)
                }
                .onOpenURL { model.open($0) }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // First, because the reload that the gate starts waits for this resume.
                    lifecycle?.enter(phase)
                    model.send(.phase(PrivacyGate.Phase(phase), at: .now))
                    switch phase {
                    case .active:
                        notifications.removeAll()
                        WindowAppearance.apply(model.shownAppearance)
                        model.syncAppIcon(
                            AppIcon.current,
                            isSupported: UIApplication.shared.supportsAlternateIcons)
                        #if PERSONAL_OTA
                            Task { await personalUpdater.checkIfNeeded() }
                        #endif
                    case .background: refreshTask?.schedule()
                    default: break
                    }
                }
                .onChange(of: model.keepsScreenOn) { _, isOn in
                    UIApplication.shared.isIdleTimerDisabled = isOn
                }
                .onChange(of: model.alerts) { _, alerts in
                    UserDefaults.standard.set(alerts.mode.rawValue, forKey: Self.deliveryKey)
                    UserDefaults.standard.set(
                        alerts.preview.rawValue, forKey: Self.alertPreviewKey)
                    refreshTask?.schedule()
                }
                .onChange(of: model.gate.requiresAuthentication) { _, required in
                    UserDefaults.standard.set(required, forKey: Self.requiresUnlockKey)
                }
                .onChange(of: model.gate.lockDelay) { _, delay in
                    UserDefaults.standard.set(delay.rawValue, forKey: Self.lockDelayKey)
                }
                .onChange(of: model.incognitoByDefault) { _, isOn in
                    UserDefaults.standard.set(isOn, forKey: Self.incognitoKey)
                }
                .onChange(of: model.showsRouting) { _, isOn in
                    UserDefaults.standard.set(isOn, forKey: Self.routingKey)
                }
                .onChange(of: model.showsDeveloperOptions) { _, isOn in
                    UserDefaults.standard.set(isOn, forKey: Self.developerKey)
                }
                .onChange(of: model.appearance) { _, appearance in
                    appearance.save(to: .standard)
                }
                .onChange(of: model.reactionOptions) { _, options in
                    options.save(to: .standard)
                }
                .onChange(of: model.calls?.isEnabled) { _, isOn in
                    UserDefaults.standard.set(isOn ?? true, forKey: Self.callsKey)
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

/// `UIApplication` does not exist yet when the app value is made, so nothing here is read then.
@MainActor
private enum AppIcon {
    static var current: AppIconOption {
        AppIconOption(alternateIconName: UIApplication.shared.alternateIconName)
    }

    @Sendable static func set(_ option: AppIconOption) async throws {
        guard UIApplication.shared.alternateIconName != option.alternateIconName else { return }
        do {
            try await UIApplication.shared.setAlternateIconName(option.alternateIconName)
        } catch {
            // Pressing Home during the iOS icon alert throws after the icon has already changed.
            guard UIApplication.shared.alternateIconName == option.alternateIconName else {
                throw error
            }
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
