// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import GlassCore
    import SwiftUI

    /// The camera inside the panel. It stays open after a photo, so that more can follow.
    struct InlineCamera: View {
        let model: ShellModel
        let actions: MediaPanelView.Actions
        /// Made once the panel is on the screen, because one use of the camera cannot be repeated.
        @State private var camera: CaptureModel?

        var body: some View {
            ZStack {
                Color.black
                if let camera {
                    LiveCamera(model: model, camera: camera, actions: actions)
                } else if !CaptureModel.isAvailable {
                    CameraProblem(
                        title: "No camera here", detail: "This device has none this app can use.",
                        actions: actions
                    ) {}
                }
            }
            // A dark stage in both appearances, like the camera on the whole screen.
            .environment(\.colorScheme, .dark)
            .onAppear {
                if camera == nil, CaptureModel.isAvailable { camera = CaptureModel() }
            }
            .onDisappear {
                camera?.stop()
                camera = nil
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Camera")
            .accessibilityIdentifier("composer.inlineCamera")
        }
    }

    /// Leads on to the photos, which work without a camera.
    private struct CameraProblem<Extra: View>: View {
        let title: String
        let detail: String?
        let actions: MediaPanelView.Actions
        @ViewBuilder let extra: Extra

        var body: some View {
            PanelNotice(title: title, symbol: "camera", detail: detail) {
                extra
                Button("Open Photos", systemImage: "photo.on.rectangle") { actions.openPhotos() }
                    .rowButton(prominent: true)
                    .accessibilityIdentifier("composer.cameraToPhotos")
            }
            .overlay(alignment: .bottom) {
                PanelControls {
                    PanelBackButton(action: actions.close)
                    Spacer(minLength: 0)
                }
            }
            // Without a picture there is nothing that needs the black of the stage.
            .background(.raised)
        }
    }

    private struct LiveCamera: View {
        let model: ShellModel
        let camera: CaptureModel
        let actions: MediaPanelView.Actions

        var body: some View {
            ZStack {
                switch camera.phase {
                // On screen from the start, because the preview is only leveled inside a window.
                case .starting, .ready:
                    CameraStage(camera: camera)
                    if camera.phase == .starting { ProgressView() }
                case .denied:
                    CameraProblem(title: "Camera is off", detail: nil, actions: actions) {
                        if let settings = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: settings)
                                .rowButton(prominent: false)
                        }
                    }
                case .unavailable(let reason):
                    CameraProblem(
                        title: "The camera did not start", detail: reason, actions: actions
                    ) {}
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: Space.sm) {
                    CameraClock(camera: camera)
                    CameraNotice(camera: camera, hint: isFull ? Self.full : nil)
                }
                .padding(Space.md)
            }
            .overlay(alignment: .bottom) {
                if camera.phase == .starting || camera.phase == .ready { controls }
            }
            .runs(camera, for: model)
        }

        private static let full = "You can send \(MediaSelection.limit) attachments at a time."

        private var isFull: Bool { model.attachmentRoom == 0 }

        private var controls: some View {
            PanelControls {
                PanelBackButton(action: actions.close)
                Spacer(minLength: Space.sm)
                ShutterButton(mode: camera.mode, isOn: camera.isShutterOn, action: press)
                    .disabled(!camera.isFilming && (!camera.isIdle || isFull))
                Spacer(minLength: Space.sm)
                // Outside a `GlassEffectContainer`, where its open menu would lose touches.
                CameraOptions(
                    camera: camera, isFull: isFull, openFullCamera: actions.openFullCamera)
            }
        }

        private func press() {
            Task {
                await camera.press { photo in
                    model.attach([.photo(photo)])
                } onVideo: { video in
                    model.attach([.recorded(video)])
                }
            }
        }
    }

    private struct CameraOptions: View {
        @Bindable var camera: CaptureModel
        /// The camera on the whole screen closes with its photo, so it needs room for one.
        let isFull: Bool
        let openFullCamera: () -> Void

        var body: some View {
            Menu {
                Button("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera") {
                    Task { await camera.flip() }
                }
                .disabled(camera.lens?.canFlip != true)
                .accessibilityIdentifier("camera.flip")
                Picker("Mode", selection: mode) {
                    ForEach(CameraMode.allCases, id: \.self) { mode in
                        Label(mode.label, systemImage: mode == .photo ? "camera" : "video")
                            .tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("camera.mode")
                Picker("Flash", selection: $camera.flash) {
                    ForEach(CameraFlash.allCases, id: \.self) { flash in
                        Label(flash.label, systemImage: flash.symbol).tag(flash)
                    }
                }
                .pickerStyle(.menu)
                .disabled(camera.lens?.hasLight(for: camera.mode) != true)
                .accessibilityIdentifier("camera.flash")
                Button(
                    "Full screen", systemImage: "arrow.up.left.and.arrow.down.right",
                    action: openFullCamera
                )
                .disabled(isFull)
                .accessibilityIdentifier("camera.fullScreen")
            } label: {
                Label("Camera options", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .font(.headline)
                    .fixedSymbol()
                    .frame(width: Space.touch, height: Space.touch)
                    .scrimSurface(in: .circle)
                    .shellGlassSurface(in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .barButton()
            .disabled(!camera.isIdle)
            .accessibilityIdentifier("camera.options")
        }

        private var mode: Binding<CameraMode> {
            Binding {
                camera.mode
            } set: { next in
                Task { await camera.use(next) }
            }
        }
    }
#endif
