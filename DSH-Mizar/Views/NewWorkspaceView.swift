//
//  NewWorkspaceView.swift
//  DSH-Mizar
//
//  Naming a directory on the computer, inside the same glass card that listed
//  the workspaces. `session.create` with a `cwd` is what makes the registry
//  entry — the folder has to exist there already — and the session arrives
//  with it.
//

import SwiftUI

/// The path field the create card switches to. Not a second window.
struct NewWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var onBack: () -> Void
    var onCreated: () -> Void

    @State private var path = ""
    @State private var creating = false

    private var fieldRadius: CGFloat { Theme.concentric(28, inset: 16) }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView { form }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 280)
            } else {
                form
            }
        }
        .disabled(creating)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Back"))

                Text("New workspace")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }

            TextField("/Users/you/projects/app", text: $path)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())
                .submitLabel(.done)
                .onSubmit { Task { await create() } }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background {
                    RoundedRectangle(cornerRadius: fieldRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
                }
                .accessibilityIdentifier("workspace.new.path")

            Button {
                Task { await create() }
            } label: {
                ZStack {
                    Text("Create workspace").opacity(creating ? 0 : 1)
                    if creating { ProgressView().controlSize(.small) }
                }
                .foregroundStyle(Theme.onAccent)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(trimmed.isEmpty || creating)
            .accessibilityIdentifier("workspace.new.create")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The path as typed, without the whitespace a paste leaves behind.
    private var trimmed: String {
        path.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ask the computer for a session in that directory.
    ///
    /// One request, because that is the request that exists: it is what makes
    /// the workspace on the host. The card closes either way — a refusal is on
    /// the sidebar's problem line, which is where every other failed request
    /// in this app is said.
    private func create() async {
        guard !trimmed.isEmpty, !creating else { return }
        creating = true
        _ = await model.createSession(cwd: trimmed)
        creating = false
        onCreated()
    }
}
