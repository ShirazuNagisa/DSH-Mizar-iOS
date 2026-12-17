//
//  NewSessionView.swift
//  DSH-Mizar
//
//  The sidebar's create card: pick a workspace, or turn the same glass into
//  the path field that makes a new one.
//
//  One card, grown out of the pinned + button. A second window for "new
//  workspace" would be the old modal again, so the path field replaces the
//  list in place. The on-device agent still owns its folders, and that row
//  hands off to its own sheet rather than asking for a remote path.
//

import MizarKit
import SwiftUI

/// Workspace quick-pick, and the switch into ``NewWorkspaceView``.
struct SidebarCreateCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var maxCardHeight: CGFloat = 440
    var onDismiss: () -> Void

    @State private var composing = false
    @State private var creating = false

    private static let outerRadius: CGFloat = 28
    private static let inset: CGFloat = 6
    private var rowRadius: CGFloat { Theme.concentric(Self.outerRadius, inset: Self.inset) }

    var body: some View {
        Group {
            if composing {
                NewWorkspaceView(
                    onBack: { withMizarAnimation(.mizarSnappy) { composing = false } },
                    onCreated: onDismiss,
                )
                .transition(.opacity)
            } else {
                picker
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .mizarFeedback(.impact(flexibility: .soft), trigger: composing)
        .disabled(creating)
    }

    private var picker: some View {
        let choices = model.workspaceChoices
        let needsScroll = dynamicTypeSize.isAccessibilitySize || choices.count > 5
        return VStack(spacing: 0) {
            Group {
                if needsScroll {
                    ScrollView { rows(choices) }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: max(120, min(280, maxCardHeight - 64)))
                } else {
                    rows(choices)
                }
            }
            .padding(Self.inset)

            Rectangle()
                .fill(.primary.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            newWorkspaceRow
                .padding(.horizontal, Self.inset)
                .padding(.top, 2)
                .padding(.bottom, Self.inset)
        }
    }

    private func rows(_ choices: [WorkspaceChoice]) -> some View {
        VStack(spacing: 2) {
            ForEach(choices) { workspace in
                Button {
                    Task { await create(workspace.path) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(workspace.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(workspace.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
                }
                .buttonStyle(.pressable(scale: 0.98))
                .accessibilityIdentifier("workspace.choice.\(workspace.path)")
            }
        }
    }

    private var newWorkspaceRow: some View {
        Button {
            if model.isLocalAgentMode {
                onDismiss()
                model.localWorkspacePresented = true
            } else {
                withMizarAnimation(.mizarSnappy) { composing = true }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accentText)
                    .frame(width: 22)
                Text("New workspace")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
        }
        .buttonStyle(.pressable(scale: 0.98))
        .accessibilityIdentifier("sessions.newWorkspace")
        .accessibilityValue(model.localWorkspacePresented ? "presented" : "closed")
    }

    private func create(_ cwd: String) async {
        guard !cwd.isEmpty else { return }
        creating = true
        _ = await model.createSession(cwd: cwd)
        creating = false
        onDismiss()
    }
}
