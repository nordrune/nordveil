// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// Plays a voice message where it is. Everything that moves is read here, so the list around it
    /// does not redraw.
    struct VoiceRow: View {
        let model: ShellModel
        let source: FileSource
        /// What its sender said, until the sound itself is open.
        let seconds: Int

        var body: some View {
            ReflowingStack {
                Button {
                    Task { await model.togglePlayback(of: source) }
                } label: {
                    Label(
                        isPlaying ? "Pause" : "Play",
                        systemImage: isPlaying ? "pause.fill" : "play.fill"
                    )
                    .labelStyle(.iconOnly)
                    .font(.callout.weight(.semibold))
                    .fixedSymbol()
                    .frame(width: Space.control, height: Space.control)
                    .background(.quaternary, in: .circle)
                    .touchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("voice.play")
                TimelineView(.animation(minimumInterval: 0.1, paused: !isPlaying)) { _ in
                    ReflowingStack {
                        Slider(value: position, in: 0...max(duration, 1)) {
                            Text("Position")
                        }
                        .sliderThumbVisibility(.hidden)
                        .disabled(!isCurrent)
                        .accessibilityValue(time)
                        Text(time)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("voice.time")
                    }
                }
                if isCurrent { speed }
            }
            .frame(maxWidth: PhotoSize.bubbleWidth)
            .disabled(model.recording != nil)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Message.Attachment.voice(seconds: seconds).label)
        }

        /// Only beside the message in the player. It lies in a bubble, so it has no glass.
        private var speed: some View {
            Button {
                model.cycleVoiceSpeed()
            } label: {
                // As wide as the widest, so the slider keeps its place.
                ZStack {
                    ForEach(VoiceSpeed.allCases, id: \.self) { speed in
                        Text(speed.label).opacity(speed == model.voiceSpeed ? 1 : 0)
                    }
                }
                .font(.caption.weight(.semibold).monospacedDigit())
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.xs)
                .background(.quaternary, in: .capsule)
                .touchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playback speed")
            .accessibilityValue(model.voiceSpeed.label)
            .accessibilityIdentifier("voice.speed")
        }

        private var isCurrent: Bool { model.isCurrent(source) }
        private var isPlaying: Bool { isCurrent && model.playback?.isPlaying == true }
        private var duration: Double {
            isCurrent ? model.playback?.duration ?? 0 : Double(seconds)
        }

        /// The length, and the position once it has moved.
        private var time: String {
            let position = model.position(of: source)
            return Message.Attachment.time(position > 0 ? Int(position) : seconds)
        }

        private var position: Binding<Double> {
            Binding {
                model.position(of: source)
            } set: {
                model.seek(source, to: $0)
            }
        }
    }

    /// The parts of a long recording in the composer. They are sent together, in this order.
    struct LongRecording: View {
        let model: ShellModel

        var body: some View {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.sm) {
                    Text("Voice message in \(model.voiceParts.count + 1) parts")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: Space.sm)
                    CancelButton(title: "Remove all parts") { model.discardAttachment() }
                }
                ViewThatFits(in: .vertical) {
                    rows
                    ScrollView { rows }
                }
                .frame(maxHeight: Space.touch * 3)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.parts")
        }

        private var rows: some View {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(model.voiceParts.enumerated()), id: \.offset) { _, part in
                    row(part.file)
                }
                row(model.attachment)
            }
        }

        @ViewBuilder
        private func row(_ file: StagedFile?) -> some View {
            if let file, case .voice(let seconds) = file.kind {
                VoiceRow(model: model, source: file.source, seconds: seconds)
            } else {
                HStack(spacing: Space.sm) {
                    ProgressView().controlSize(.small)
                    Text("Preparing").font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: Space.control)
            }
        }
    }

    /// Takes the place of the text field while the microphone is on.
    struct RecordingBar: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.dynamicTypeSize) private var textSize
        let model: ShellModel
        let recording: VoiceRecording

        var body: some View {
            if case .active(let since) = recording {
                // Counts from the start of the part, so it changes with the seconds of the clock.
                TimelineView(.periodic(from: since, by: 1)) { context in
                    let clock = RecordingClock(
                        since: since, now: context.date, part: model.recordingPart)
                    bar(clock)
                        .sensoryFeedback(.warning, trigger: clock.stage) { $1 != .running }
                }
                .sensoryFeedback(.success, trigger: model.recordingPart) { $1 > $0 }
            } else {
                bar(nil)
            }
        }

        private func bar(_ clock: RecordingClock?) -> some View {
            HStack(spacing: Space.sm) {
                button("Discard recording", "trash", id: "voice.cancel") { model.cancelRecording() }
                    .foregroundStyle(.red)
                Image(systemName: "record.circle")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    .fixedSymbol()
                    .accessibilityHidden(true)
                ReflowingStack(spacing: textSize.isAccessibilitySize ? Space.xxs : Space.sm) {
                    Text(clock?.title ?? "Starting")
                        .font(.body.monospacedDigit())
                        .accessibilityIdentifier("voice.elapsed")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let clock, let notice = clock.notice {
                        Text(notice)
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(
                                clock.stage == .ending
                                    ? AnyShapeStyle(.red) : AnyShapeStyle(.primary)
                            )
                            .accessibilityIdentifier("voice.notice")
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                button("Stop recording", "stop.fill", id: "voice.stop") {
                    Task { await model.finishRecording() }
                }
                .disabled(recording == .starting)
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .frame(minHeight: Space.touch)
        }

        private func button(
            _ title: String, _ symbol: String, id: String, action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Label(title, systemImage: symbol)
                    .labelStyle(.iconOnly)
                    .font(.headline)
                    .frame(width: Space.touch, height: Space.touch)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .barButton()
            .accessibilityIdentifier(id)
        }
    }
#endif
