// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    public struct ShellRootView: View {
        @Bindable private var model: ShellModel
        @State private var metrics = LayoutMetrics.initial

        public init(model: ShellModel) {
            self.model = model
        }

        public var body: some View {
            AdaptiveSplitView {
                NavigationStack {
                    ConversationListView(model: model)
                        .navigationDestination(item: pushedSelection) { _ in
                            ThreadView(model: model)
                        }
                }
            } detail: {
                NavigationStack {
                    ThreadView(model: model)
                }
            }
            .environment(\.layoutMetrics, metrics)
            .onLayoutMetricsChange { metrics = $0 }
            .background(.black)
            .shellAlert(model, isActive: model.sheet == nil)
            .privacyShield(model)
            .sheet(item: $model.sheet) { sheet in
                sheetContent(sheet)
                    .environment(\.layoutMetrics, metrics)
                    .shellAlert(model, isActive: true)
                    .privacyShield(model)
            }
            .sheet(isPresented: needsProfile) {
                OnboardingView(model: model)
                    .environment(\.layoutMetrics, metrics)
                    .interactiveDismissDisabled()
                    .privacyShield(model)
            }
        }

        @ViewBuilder
        private func sheetContent(_ sheet: ShellModel.Sheet) -> some View {
            switch sheet {
            case .connect: ConnectSheet(model: model)
            case .newGroup: NewGroupSheet(model: model)
            case .settings: SettingsSheet(model: model)
            case .contact(let id): ContactSheet(model: model, contactID: id)
            case .group(let id): GroupSheet(model: model, groupID: id)
            }
        }

        private var needsProfile: Binding<Bool> {
            Binding {
                // UIKit drops a sheet that is presented over another one.
                model.stage == .needsProfile && model.sheet == nil
            } set: { _ in
            }
        }

        /// The split posture shows the thread in its own pane, so nothing is pushed there and
        /// folding turns the open thread into a push.
        private var pushedSelection: Binding<Conversation.ID?> {
            Binding {
                metrics.allowsSplit ? nil : model.selection
            } set: { next in
                if !metrics.allowsSplit { model.select(next) }
            }
        }
    }

    extension View {
        /// Covers this layer while the gate hides content. Every sheet needs its own, because an
        /// overlay on the root view stays below sheets.
        func privacyShield(_ model: ShellModel) -> some View {
            overlay {
                if !model.gate.showsContent {
                    PrivacyShield(isLocked: model.gate.isLocked && !model.gate.isCovered) {
                        model.send(.unlockTapped)
                    }
                }
            }
        }

        func shellAlert(_ model: ShellModel, isActive: Bool) -> some View {
            alert(
                model.alert?.title ?? "",
                isPresented: Binding {
                    isActive && model.alert != nil && model.gate.showsContent
                } set: { shown in
                    if !shown, isActive { model.alert = nil }
                }
            ) {
                Button("OK") {}
            } message: {
                Text(model.alert?.message ?? "")
            }
        }
    }

    struct PrivacyShield: View {
        let isLocked: Bool
        let unlock: () -> Void

        var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()
                if isLocked {
                    Button("Unlock", systemImage: "faceid", action: unlock)
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .accessibilityIdentifier("shell.unlock")
                }
            }
        }
    }
#endif
