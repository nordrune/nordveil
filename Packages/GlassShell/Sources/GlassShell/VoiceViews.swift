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
            HStack(spacing: Space.sm) {
                Button(
                    isPlaying ? "Pause" : "Play",
                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                ) {
                    Task { await model.togglePlayback(of: source) }
                }
                .labelStyle(.iconOnly)
                .font(.callout.weight(.semibold))
                .frame(width: Space.control, height: Space.control)
                .background(.quaternary, in: .circle)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .accessibilityIdentifier("voice.play")
                TimelineView(.animation(minimumInterval: 0.1, paused: !isPlaying)) { _ in
                    HStack(spacing: Space.sm) {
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
                .contentShape(.capsule.inset(by: -Space.sm))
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

    /// Takes the place of the text field while the microphone is on.
    struct RecordingBar: View {
        let model: ShellModel
        let recording: VoiceRecording

        var body: some View {
            HStack(spacing: Space.sm) {
                button("Discard recording", "trash", id: "voice.cancel") { model.cancelRecording() }
                    .foregroundStyle(.red)
                Image(systemName: "record.circle")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating)
                    .accessibilityHidden(true)
                elapsed
                    .font(.body.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("voice.elapsed")
                button("Stop recording", "stop.fill", id: "voice.stop") {
                    Task { await model.finishRecording() }
                }
                .disabled(recording == .starting)
            }
            .padding(.horizontal, Space.sm)
            .frame(minHeight: Space.touch)
        }

        @ViewBuilder
        private var elapsed: some View {
            if case .active(let since) = recording {
                Text(
                    timerInterval: since...since.addingTimeInterval(Double(VoiceRecording.limit)),
                    countsDown: false)
            } else {
                Text("Starting")
            }
        }

        private func button(
            _ title: String, _ symbol: String, id: String, action: @escaping () -> Void
        ) -> some View {
            Button(title, systemImage: symbol, action: action)
                .labelStyle(.iconOnly)
                .font(.headline)
                .frame(width: Space.touch, height: Space.touch)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .accessibilityIdentifier(id)
        }
    }
#endif
