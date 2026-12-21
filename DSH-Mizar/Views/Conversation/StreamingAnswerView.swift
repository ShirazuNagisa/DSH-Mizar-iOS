//
//  StreamingAnswerView.swift
//  DSH-Mizar
//
//  The formal answer, drawn from the text that has actually arrived.
//
//  There is no per-character delay. Markdown is laid out for the bytes on
//  hand, and a paragraph that has just opened fades in once. Reduce Motion
//  and a moving drawer skip that fade. The words stay selectable.
//

import SwiftUI
import MizarKit

/// A model's answer, streaming or already settled.
struct StreamingAnswerView: View {
    /// The answer text accumulated so far.
    let text: String
    /// Whether more text is still arriving. Settled history passes `false`.
    var streaming: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @DrawersStill private var drawersStill
    private var design = ConversationDesign()

    var body: some View {
        answer
            .font(.body)
            .lineSpacing(design.isApple ? 0 : 4)
            .foregroundStyle(.primary)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
            .textSelection(.enabled)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }

    /// The whole answer, or the settled prefix plus the paragraph that just opened.
    @ViewBuilder private var answer: some View {
        if let split = freshParagraph, motionOK {
            VStack(alignment: .leading, spacing: design.isApple ? ConversationAppleMetrics.blockGap : 8) {
                MarkdownMessage(split.head)
                MarkdownMessage(split.tail)
                    .transition(.opacity)
                    .id(split.index)
            }
            .animation(.easeOut(duration: 0.32), value: split.index)
        } else {
            MarkdownMessage(text)
        }
    }

    /// Whether a new paragraph may fade. A drawer drag keeps the layout still.
    private var motionOK: Bool {
        streaming && !reduceMotion && drawersStill
    }

    /// The last blank-line paragraph, once there is more than one.
    ///
    /// Tokens that extend the same paragraph keep the same index, so the fade
    /// does not restart on every chunk.
    private var freshParagraph: (head: String, tail: String, index: Int)? {
        let parts = text.components(separatedBy: "\n\n")
        guard parts.count > 1, let tail = parts.last, !tail.isEmpty else { return nil }
        let head = parts.dropLast().joined(separator: "\n\n")
        guard !head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (head, tail, parts.count)
    }
}
