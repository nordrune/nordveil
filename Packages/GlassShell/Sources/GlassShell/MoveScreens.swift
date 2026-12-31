// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// The old iPhone: a code, the way over, and the end of the chats here.
    struct MoveSendScreen: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel

        var body: some View {
            MovePage(title: "Move to a new iPhone") { stage }
                .interactiveDismissDisabled(model.moveOut.holdsCore)
                .navigationBarBackButtonHidden(
                    model.moveOut.holdsCore || model.moveOut.phase == .erased
                )
                .onDisappear { model.closeMove() }
        }

        @ViewBuilder
        private var stage: some View {
            switch model.moveOut.phase {
            case .idle:
                MoveStatus(
                    symbol: "iphone.gen3.radiowaves.left.and.right",
                    title: "Take everything with you",
                    detail:
                        "All profiles, chats, and files go straight to your new iPhone, encrypted "
                        + "and without a server. When they have arrived, they are erased here, "
                        + "because two iPhones with the same chats break their encryption.")
                MoveStatus(
                    detail:
                        "Install Nordveil on the new iPhone, turn on Wi-Fi on both, and keep them "
                        + "next to each other. Nothing is received here until you are done.")
                MoveButton(title: "Continue", isProminent: true) { model.beginMoveOut() }
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("move.begin")
            case .preparing:
                ProgressView("Preparing your chats").padding(Space.xl)
                cancel
            case .waiting(let code): waiting(code)
            case .sending(let progress):
                MoveProgressBar(title: "Sending", progress: progress)
                MoveStatus(detail: "Keep Nordveil open on both iPhones.")
                cancel
            case .interrupted(let reason):
                MoveStatus(
                    symbol: "wifi.exclamationmark", title: "The move was interrupted",
                    detail:
                        "\(reason) Your chats are still here, and nothing has changed on the new "
                        + "iPhone.")
                MoveButton(title: "Show a new code", isProminent: true) { model.retryMoveOut() }
                    .accessibilityIdentifier("move.retry")
                cancel
            case .confirming:
                ProgressView("Your new iPhone is checking the chats").padding(Space.xl)
                MoveStatus(
                    detail: "This can take a few minutes. Keep Nordveil open on both iPhones. The "
                        + "chats are erased here as soon as they are ready there.")
                MoveButton(title: "Stop waiting") { model.stopWaitingForMove() }
                    .accessibilityIdentifier("move.stopWaiting")
            case .unconfirmed, .eraseFailed: MoveQuestion(model: model)
            case .erasing: ProgressView("Erasing this iPhone").padding(Space.xl)
            case .erased:
                MoveStatus(
                    symbol: "checkmark.circle", title: "Your chats have moved",
                    detail: "Nordveil is empty on this iPhone. Go on with the new one.")
                MoveButton(title: "Done", isProminent: true) { model.closeMove() }
                    .accessibilityIdentifier("move.done")
            case .refused:
                MoveStatus(
                    symbol: "arrow.uturn.backward.circle", title: "Your chats are still here",
                    detail:
                        "The new iPhone could not restore them and says why. They go on working on "
                        + "this one.")
                MoveButton(title: "Try again", isProminent: true) { model.beginMoveOut() }
                    .accessibilityIdentifier("move.again")
            }
        }

        @ViewBuilder
        private func waiting(_ code: MoveCode) -> some View {
            if let image = QRCode.image(for: code.text) {
                image
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(Space.lg)
                    .background(.white, in: .rect(cornerRadius: Radius.card))
                    .frame(width: metrics.codeSide, height: metrics.codeSide)
                    .privacySensitive()
                    .accessibilityLabel("QR code for your new iPhone")
                    .accessibilityIdentifier("move.code")
            }
            MoveStatus(
                title: "Scan this with the new iPhone",
                detail:
                    "Open Nordveil there and choose “Move from another iPhone”. Show the code to "
                    + "nobody else, because it opens all your chats.")
            if model.moveOut.skippedFiles > 0 {
                MoveStatus(
                    detail:
                        "\(model.moveOut.skippedFiles.formatted()) attachments could not be read and will be "
                        + "lost. Cancel if you still need them.")
            }
            cancel
        }

        private var cancel: some View {
            MoveButton(title: "Cancel") { Task { await model.cancelMoveOut() } }
                .accessibilityIdentifier("move.cancel")
        }
    }

    /// After a launch or a return, while nobody knows whether the chats have arrived.
    struct MoveUnconfirmedView: View {
        let model: ShellModel

        var body: some View {
            NavigationStack {
                MovePage(title: "") {
                    if model.moveOut.phase == .erasing {
                        ProgressView("Erasing this iPhone").padding(Space.xl)
                    } else {
                        MoveQuestion(model: model)
                    }
                }
            }
            .presentationBackground(.canvas)
            .shellAlert(model, isActive: true)
        }
    }

    /// Only the owner can see the other iPhone. Both answers are final, so both are asked twice.
    private struct MoveQuestion: View {
        let model: ShellModel
        @State private var isErasing = false
        @State private var isKeeping = false

        var body: some View {
            if model.moveOut.phase == .eraseFailed {
                MoveStatus(
                    symbol: "exclamationmark.triangle", title: "This iPhone is not empty yet",
                    detail: "Your chats are on the new iPhone and stay off here. Try to erase them "
                        + "again.")
            } else {
                MoveStatus(
                    symbol: "iphone.gen3.badge.exclamationmark",
                    title: "Backup was sent. Did your new iPhone finish restoring?",
                    detail:
                        "Look at the new iPhone. If your chats are there, erase this one. Until you "
                        + "answer, nothing is received here.")
            }
            MoveButton(title: "Erase this iPhone", role: .destructive, isProminent: true) {
                isErasing = true
            }
            .accessibilityIdentifier("move.erase")
            .question(
                "All profiles, chats, and files of Nordveil on this iPhone are deleted. This cannot be "
                    + "undone.",
                isPresented: $isErasing, model: model
            ) {
                Button("Erase this iPhone", role: .destructive) { model.eraseAfterMove() }
            }
            if model.moveOut.phase == .unconfirmed {
                MoveButton(title: "Keep chats here") { isKeeping = true }
                    .accessibilityIdentifier("move.keep")
                    .question(
                        "Only do this if your chats are not on the new iPhone. If they are on both, "
                            + "messages get lost and the encryption breaks.",
                        isPresented: $isKeeping, model: model
                    ) {
                        Button("Keep chats here") { Task { await model.keepChatsAfterMove() } }
                    }
            }
        }
    }

    /// The new iPhone: the camera, the way over, and the check.
    struct MoveReceiveScreen: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        @State private var isAsking = false
        @State private var isScanning = false

        var body: some View {
            MovePage(title: "Move from another iPhone") { stage }
                .interactiveDismissDisabled(model.moveIn.isActive)
                .navigationBarBackButtonHidden(model.moveIn.isActive)
                .onDisappear { model.cancelMoveIn() }
                .question(
                    "All profiles, chats, and files on this device are deleted and replaced with the "
                        + "ones of the other iPhone. This cannot be undone.",
                    isPresented: $isAsking, model: model
                ) {
                    Button("Replace everything", role: .destructive) { isScanning = true }
                }
        }

        @ViewBuilder
        private var stage: some View {
            switch model.moveIn.phase {
            case .idle: if isScanning { scanner } else { introduction }
            case .searching:
                ProgressView("Looking for the other iPhone").padding(Space.xl)
                MoveStatus(
                    detail:
                        "Keep both iPhones next to each other with Wi-Fi turned on, and allow the "
                        + "local network if iOS asks.")
                cancel
            case .receiving(let progress):
                MoveProgressBar(title: "Receiving", progress: progress)
                MoveStatus(detail: "Keep Nordveil open on both iPhones.")
                cancel
            case .restoring:
                ProgressView("Checking and restoring your chats").padding(Space.xl)
                MoveStatus(detail: "This can take a few minutes. Keep Nordveil open.")
            case .failed(let reason):
                MoveStatus(
                    symbol: "exclamationmark.triangle", title: "Your chats did not arrive",
                    detail: "\(reason) Nothing was changed on this iPhone.")
                MoveButton(title: "Try again", isProminent: true) { model.cancelMoveIn() }
                    .accessibilityIdentifier("move.scanAgain")
            }
        }

        @ViewBuilder
        private var introduction: some View {
            MoveStatus(
                symbol: "qrcode.viewfinder", title: "Bring your chats over",
                detail:
                    "On the old iPhone, open Nordveil and choose Settings > Chat data > Move to a "
                    + "new iPhone. Then scan the code it shows.")
            #if os(iOS)
                MoveButton(title: "Scan the code", isProminent: true) {
                    if model.profile != nil { isAsking = true } else { isScanning = true }
                }
                .accessibilityIdentifier("move.scan")
            #endif
        }

        @ViewBuilder
        private var scanner: some View {
            #if os(iOS)
                CodeScanner(
                    fallback:
                        "You can export a backup on the old iPhone and restore it here instead.",
                    accepts: { MoveCode($0) != nil }
                ) { text in
                    isScanning = false
                    model.receiveMove(text)
                }
                .frame(width: metrics.codeSide, height: metrics.codeSide)
                .clipShape(.rect(cornerRadius: Radius.card))
                MoveStatus(detail: "Point the camera at the code on the old iPhone.")
                MoveButton(title: "Cancel") { isScanning = false }
                    .accessibilityIdentifier("move.stopScanning")
            #endif
        }

        private var cancel: some View {
            MoveButton(title: "Cancel") { model.cancelMoveIn() }
                .accessibilityIdentifier("move.cancel")
        }
    }

    // MARK: Parts

    private struct MovePage<Content: View>: View {
        @Environment(\.layoutMetrics) private var metrics
        let title: String
        @ViewBuilder let content: Content

        var body: some View {
            ScrollView {
                VStack(spacing: Space.xl) { content }
                    .frame(maxWidth: metrics.readableWidth)
                    .frame(maxWidth: .infinity)
                    .padding(metrics.gutter)
                    .padding(.vertical, Space.xl)
            }
            .background(.canvas)
            .shellSoftTopEdge()
            .inlineTitle(title)
        }
    }

    private struct MoveStatus: View {
        var symbol: String?
        var title: String?
        let detail: String

        var body: some View {
            VStack(spacing: Space.md) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                if let title {
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Text(detail).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct MoveButton: View {
        let title: String
        var role: ButtonRole?
        var isProminent = false
        let action: () -> Void

        var body: some View {
            Button(role: role, action: action) { Text(title).frame(maxWidth: .infinity) }
                .controlSize(.large)
                .shellGlassButton(prominent: isProminent)
        }
    }

    private struct MoveProgressBar: View {
        let title: String
        let progress: MoveProgress

        var body: some View {
            ProgressView(value: progress.fraction) {
                Text(title).font(.headline)
            } currentValueLabel: {
                Text(
                    "\(progress.done.formatted(.byteCount(style: .file))) of "
                        + progress.total.formatted(.byteCount(style: .file))
                )
                .monospacedDigit()
            }
            .padding(.vertical, Space.xl)
            .accessibilityIdentifier("move.progress")
        }
    }
#endif
