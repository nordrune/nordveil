// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    public struct ShellRootView: View {
        private let model: ShellModel
        @State private var metrics = LayoutMetrics.initial
        /// Stays true until a closing sheet is gone, because UIKit drops an alert over one.
        @State private var isCovered = false
        #if os(iOS)
            /// Here, because each posture has a composer of its own.
            @State private var recents = RecentMedia()
        #endif
        private let topBanner: AnyView?
        private let settingsAccessory: AnyView?
        private let callVideo: CallVideo?

        /// `topBanner` sits above the bars of the chats and brings its own margins, so it takes no
        /// room while it is empty. `settingsAccessory` floats over the end of the settings.
        public init(
            model: ShellModel, callVideo: CallVideo? = nil, topBanner: AnyView? = nil,
            settingsAccessory: AnyView? = nil
        ) {
            self.model = model
            self.callVideo = callVideo
            self.topBanner = topBanner
            self.settingsAccessory = settingsAccessory
        }

        public var body: some View {
            // A stack and no safe area inset, which does not move the navigation bars of the panes.
            VStack(spacing: 0) {
                // Keeps its room while hidden, so the chats do not jump when a sheet closes.
                topBanner
                    .opacity(showsTopBanner ? 1 : 0)
                    .allowsHitTesting(showsTopBanner)
                    .accessibilityHidden(!showsTopBanner)
                AdaptiveSplitView(model: model) {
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
            }
            // Around the banner too, so that it never changes the posture.
            .onLayoutMetricsChange { metrics = $0 }
            .background(.canvas)
            .shellAlert(model, isActive: !isCovered && !needsAnswer)
            .privacyShield(model)
            .callLayer(model, video: callVideo)
            .environment(\.layoutMetrics, metrics)
            .sheet(item: sheet(fullScreen: false), onDismiss: { uncover() }) { layer($0) }
            #if os(iOS)
                .fullScreenCover(item: sheet(fullScreen: true), onDismiss: { uncover() }) {
                    // Pictures, videos, and the camera are dark stages in both appearances.
                    layer($0).preferredColorScheme(.dark)
                }
                .environment(recents)
                // A chat that is left takes its composer along, which cannot do this any more.
                .onChange(of: model.mediaPanel.current) { _, panel in
                    if panel != .photos { recents.clearSelection() }
                }
            #endif
            .sheet(isPresented: showsAnswers) {
                answers
                    .environment(\.layoutMetrics, metrics)
                    .interactiveDismissDisabled()
                    .privacyShield(model)
            }
        }

        private func layer(_ sheet: ShellModel.Sheet) -> some View {
            sheetContent(sheet)
                .shellAlert(model, on: sheet, isActive: true)
                .privacyShield(model)
                .incomingCalls(model)
                .environment(\.layoutMetrics, metrics)
                .onAppear { isCovered = true }
        }

        private func uncover() { isCovered = false }

        private var showsTopBanner: Bool {
            model.gate.showsContent && !isCovered && !needsAnswer
        }

        /// A photo or a video gets the whole screen, and everything else a sheet.
        private func sheet(fullScreen: Bool) -> Binding<ShellModel.Sheet?> {
            Binding {
                model.sheet.flatMap { isFullScreen($0) == fullScreen ? $0 : nil }
            } set: { next in
                if let sheet = model.sheet, isFullScreen(sheet) == fullScreen { model.sheet = next }
            }
        }

        private func isFullScreen(_ sheet: ShellModel.Sheet) -> Bool {
            #if os(iOS)
                switch sheet {
                case .photo, .video, .camera, .draft: true
                default: false
                }
            #else
                false
            #endif
        }

        @ViewBuilder
        private func sheetContent(_ sheet: ShellModel.Sheet) -> some View {
            switch sheet {
            case .connect: ConnectSheet(model: model)
            case .newGroup: NewGroupSheet(model: model)
            case .newChannel: NewChannelSheet(model: model)
            case .tags(let id): TagsSheet(model: model, chatID: id)
            case .servers: ServersSheet(model: model)
            case .settings: SettingsSheet(model: model, accessory: settingsAccessory)
            case .contact(let id): ContactSheet(model: model, contactID: id)
            case .group(let id): GroupSheet(model: model, groupID: id)
            case .member(let group, let id):
                MemberSheet(model: model, groupID: group, memberID: id)
            case .message(let id): MessageInfoSheet(model: model, messageID: id)
            case .forward(let ids): ForwardSheet(model: model, messageIDs: ids)
            case .incomingShare: IncomingShareSheet(model: model)
            case .share(let id): ShareScreen(model: model, messageID: id)
            case .photo(let id): PhotoScreen(model: model) { await model.loadPhoto(id) }
            case .file(let id): FileScreen(model: model) { await model.loadFile(id) }
            case .video(let id):
                #if os(iOS)
                    VideoScreen(model: model) { await model.loadFile(id) }
                #else
                    FileScreen(model: model) { await model.loadFile(id) }
                #endif
            case .draft(_, .photo):
                PhotoScreen(model: model, isDraft: true) { await model.loadDraft() }
            case .draft(_, .video):
                #if os(iOS)
                    VideoScreen(model: model, isDraft: true) { await model.loadDraft() }
                #else
                    FileScreen(model: model, isDraft: true) { await model.loadDraft() }
                #endif
            case .camera:
                #if os(iOS)
                    CameraScreen(model: model)
                #endif
            }
        }

        /// Without a profile, or with chats that may live on another iPhone, there is nothing else to do.
        private var needsAnswer: Bool {
            model.stage == .needsProfile || model.stage == .moveUnconfirmed
        }

        @ViewBuilder
        private var answers: some View {
            if model.stage == .moveUnconfirmed {
                MoveUnconfirmedView(model: model)
            } else {
                OnboardingView(model: model)
            }
        }

        private var showsAnswers: Binding<Bool> {
            Binding {
                // UIKit drops a sheet that is presented over another one.
                needsAnswer && model.sheet == nil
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

        /// Only the layer of the current sheet may show or clear the alert. The bindings compare it
        /// live, because a closing sheet keeps the values it was built with.
        func shellAlert(
            _ model: ShellModel, on sheet: ShellModel.Sheet? = nil, isActive: Bool
        ) -> some View {
            alert(
                model.alert?.title ?? "",
                isPresented: Binding {
                    isActive && model.sheet == sheet && model.alert != nil
                        && model.gate.showsContent
                } set: { shown in
                    if !shown, isActive, model.sheet == sheet { model.alert = nil }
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
                CanvasFill()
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
