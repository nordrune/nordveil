// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct OnboardingView: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        @State private var displayName = ""
        @State private var fullName = ""
        @State private var problem: String?
        @State private var isCreating = false
        @State private var showsTerms = false
        @FocusState private var isFocused: Bool

        var body: some View {
            NavigationStack { form }
                .presentationBackground(.canvas)
                // Alerts of the sheet below cannot come up over this one.
                .shellAlert(model, isActive: true)
        }

        private var form: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("Create your profile").font(.largeTitle.bold())
                        Text("It is stored on this device. Only people you connect to see it.")
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: Space.md) {
                        field("Display name", text: $displayName, id: "onboarding.name")
                            .focused($isFocused)
                        field("Full name (optional)", text: $fullName, id: "onboarding.fullName")
                        if let problem {
                            Text(problem).font(.footnote).foregroundStyle(.red)
                                .accessibilityIdentifier("onboarding.problem")
                        }
                    }
                    terms
                    Button(action: create) {
                        Text("Create profile").frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .shellGlassButton(prominent: true)
                    .disabled(name.isEmpty || isCreating)
                    .accessibilityIdentifier("onboarding.create")
                    if model.canMove {
                        NavigationLink("Move from another iPhone") {
                            MoveReceiveScreen(model: model)
                        }
                        .frame(maxWidth: .infinity)
                        .disabled(isCreating)
                        .accessibilityIdentifier("onboarding.move")
                    }
                    NavigationLink("Restore a backup") { RestoreScreen(model: model) }
                        .frame(maxWidth: .infinity)
                        .disabled(isCreating)
                        .accessibilityIdentifier("onboarding.restore")
                    NavigationLink("Moving from SimpleX Chat?") {
                        MigrationGuideScreen(model: model)
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(isCreating)
                    .accessibilityIdentifier("onboarding.migrate")
                }
                .frame(maxWidth: metrics.readableWidth)
                .frame(maxWidth: .infinity)
                .padding(metrics.gutter)
                .padding(.top, Space.xl)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(.canvas)
            .onAppear { isFocused = true }
        }

        private var terms: some View {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(Terms.acknowledgment).foregroundStyle(.secondary)
                Button("Terms & Privacy") { showsTerms = true }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("onboarding.terms")
            }
            .font(.footnote)
            .sheet(isPresented: $showsTerms) {
                TermsSheet().privacyShield(model).shellAppearance(model)
            }
        }

        private var name: String { displayName.trimmingCharacters(in: .whitespacesAndNewlines) }

        private func field(_ title: String, text: Binding<String>, id: String) -> some View {
            TextField(title, text: text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(create)
                .padding(Space.md)
                .raisedSurface(in: .rect(cornerRadius: Radius.field))
                .privacySensitive()
                .accessibilityIdentifier(id)
        }

        private func create() {
            guard !name.isEmpty, !isCreating else { return }
            isCreating = true
            problem = nil
            Task {
                do {
                    try await model.createProfile(
                        displayName: name,
                        fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines))
                } catch is CancellationError {
                } catch {
                    problem = ShellModel.describe(error)
                }
                isCreating = false
            }
        }
    }
#endif
