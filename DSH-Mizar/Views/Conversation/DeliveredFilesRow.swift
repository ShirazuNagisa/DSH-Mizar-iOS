//
//  DeliveredFilesRow.swift
//  DSH-Mizar
//
//  The files a turn handed over, drawn between the answer and its toolbar.
//
//  This is the same place the computer puts them: after the model's summary,
//  before the row of actions. That order is the point — the prose says what was
//  done, the card is the thing that was produced, and the actions belong to the
//  message rather than to the file.
//
//  Two shapes reach the screen from one tap. A card here opens the preview
//  sheet; so does a link to a local file inside the prose (see
//  `MarkdownBlocksView`). Both end in ``PreviewCenter/present(_:sessionId:)``,
//  which is what makes them the same feature rather than two that resemble each
//  other.
//

import MizarKit
import SwiftUI

struct DeliveredFilesRow: View {
    let turn: ConversationTurn
    let sessionId: String

    @Environment(AppModel.self) private var model
    @Environment(PreviewCenter.self) private var preview
    private var design = ConversationDesign()
    /// Counts opens, so the tap has something to play the haptic *on*: the
    /// app's haptics are all `sensoryFeedback` attached to a value change.
    @State private var opens = 0

    /// How many cards fit under one answer before the list is the wrong shape.
    ///
    /// The tool allows four files per call and a turn may call it twice; past
    /// half a dozen, a list of names is a worse index than the sentence above it.
    private static let visible = 6

    private var files: [DeliveredFile] { turn.files }
    private var shown: [DeliveredFile] { Array(files.prefix(Self.visible)) }
    private var hidden: Int { max(0, files.count - Self.visible) }

    var body: some View {
        if !files.isEmpty {
            Group {
                if design.isApple, shown.count > 1 {
                    grouped
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { index, file in
                            card(file, index: index, grouped: false)
                        }
                        overflow
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("turn.\(turn.id).deliverables")
            .mizarFeedback(.selection, trigger: opens)
        }
    }

    /// Several files share one card, the way Home groups recent sessions.
    private var grouped: some View {
        VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, file in
                if index > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(height: 0.5)
                        .padding(.leading, 54)
                }
                card(file, index: index, grouped: true)
            }
            overflow
        }
        .padding(ConversationAppleMetrics.fileGroupInset)
        .background(
            Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: ConversationAppleMetrics.fileGroupRadius, style: .continuous),
        )
        .overlay(
            RoundedRectangle(cornerRadius: ConversationAppleMetrics.fileGroupRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5),
        )
    }

    @ViewBuilder
    private var overflow: some View {
        if hidden > 0 {
            Text(String(format: String(localized: "%lld more"), hidden))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .padding(.top, design.isApple && shown.count > 1 ? 4 : 0)
        }
    }

    /// One file, as its own card, or as a row inside the shared group.
    private func card(_ file: DeliveredFile, index: Int, grouped: Bool) -> some View {
        let rowRadius = grouped
            ? Theme.concentric(ConversationAppleMetrics.fileGroupRadius, inset: ConversationAppleMetrics.fileGroupInset)
            : (design.isApple ? ConversationAppleMetrics.fileRadius : Theme.Radius.sm)
        return Button {
            open(file)
        } label: {
            HStack(spacing: 11) {
                DeliveredFileIcon(kind: file.kind, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail = file.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 6)
                // The lock is drawn on the card rather than left for the tap to
                // discover: the preview is a paid-plan feature and a punched
                // link does not carry it yet, and either way a card that looks
                // openable and is not is a bug report waiting to happen. The
                // tap still works -- the page it opens says why.
                Image(systemName: model.previewUnlocked ? "chevron.right" : "lock.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(model.previewUnlocked ? 1 : 0.55)
            .background {
                if !grouped {
                    RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                }
            }
            .overlay {
                if !grouped {
                    RoundedRectangle(cornerRadius: rowRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
        }
        .buttonStyle(DeliverablePressStyle(radius: rowRadius, grouped: grouped))
        .accessibilityLabel(accessibilityLabel(for: file))
        .accessibilityHint(Text("Opens the preview"))
        .accessibilityIdentifier("turn.\(turn.id).deliverable.\(index)")
    }

    /// What VoiceOver reads: the file, then what it is, because "report.md" alone
    /// is a file name rather than a thing.
    private func accessibilityLabel(for file: DeliveredFile) -> Text {
        if let detail = file.detail {
            return Text("\(file.name), \(detail)")
        }
        return Text(file.name)
    }

    /// Show a file in the preview sheet.
    private func open(_ file: DeliveredFile) {
        reveal(file, in: sessionId, preview: preview)
        opens += 1
    }
}

/// Press feedback for a deliverable. A grouped row lights a concentric
/// highlight; a lone card keeps the old press scale.
private struct DeliverablePressStyle: ButtonStyle {
    var radius: CGFloat
    var grouped: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if grouped, configuration.isPressed {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .scaleEffect(!grouped && configuration.isPressed ? 0.96 : 1)
            .animation(
                configuration.isPressed ? .easeOut(duration: 0.08) : .mizarBouncy,
                value: configuration.isPressed,
            )
    }
}

/// The one gesture both entry points share.
///
/// A card and a link in the prose are two ways to name the same file, and they
/// have to end in exactly the same place: one request in ``PreviewCenter``,
/// which the shell presents as a sheet. Written once because the two callers
/// would otherwise drift — one of them opening the drawer as well, and leaving
/// the operator with a file underneath a window they did not ask for.
///
/// - Parameters:
///   - file: the file to show.
///   - sessionId: the conversation it was delivered in.
///   - preview: what holds the request and the cache.
@MainActor
func reveal(
    _ file: DeliveredFile,
    in sessionId: String,
    preview: PreviewCenter,
) {
    preview.present(file, sessionId: sessionId)
}
