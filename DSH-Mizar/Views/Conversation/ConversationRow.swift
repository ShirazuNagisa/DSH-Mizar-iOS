//
//  ConversationRow.swift
//  DSH-Mizar
//
//  One item in a conversation, and the leaf views that draw each kind.
//

import SwiftUI
import UIKit
import MizarKit

/// Which conversation chrome this screen draws.
///
/// Production reads ``ComposerStyle`` from `AppStorage`. A test injects
/// ``composerStyleOverride`` so a simulator that already stored Classic cannot
/// flip a measurement, and so a snapshot can pin the look it recorded.
struct ConversationDesign: DynamicProperty {
    @AppStorage(ComposerStyle.storageKey) private var stored: ComposerStyle = .appleDesign
    @Environment(\.composerStyleOverride) private var overrideStyle

    var isApple: Bool { (overrideStyle ?? stored) == .appleDesign }
}

/// The occurrence-from-end index of each user message, keyed by its item id.
///
/// A sent-media bundle is matched by prompt text, so a repeated placeholder
/// such as `[Photo]` needs its position among identical messages counted from
/// the newest one. The conversation view computes the map once per page.
private struct SentMediaOccurrencesKey: EnvironmentKey {
    static let defaultValue: [String: Int] = [:]
}

extension EnvironmentValues {
    var sentMediaOccurrences: [String: Int] {
        get { self[SentMediaOccurrencesKey.self] }
        set { self[SentMediaOccurrencesKey.self] = newValue }
    }
}

/// The Apple Design conversation's fixed sizes.
///
/// Classic does not read these. A layout test can name the same numbers the
/// views draw, so a radius or a toolbar height cannot drift quietly.
enum ConversationAppleMetrics {
    static let bubbleRadius: CGFloat = 20
    static let bubblePaddingH: CGFloat = 14
    static let bubblePaddingV: CGFloat = 10
    /// Deep star blue for a dark-mode user bubble. Light mode keeps the accent.
    static let nightBubble = Color(red: 28 / 255, green: 92 / 255, blue: 158 / 255)
    static let bodyLineSpacing: CGFloat = 3.5
    static let headingTop: CGFloat = 18
    static let headingTopMinor: CGFloat = 16
    static let headingBottom: CGFloat = 6
    static let blockGap: CGFloat = 10
    static let codeRadius: CGFloat = 18
    /// Extra under a turn. The list already leaves 14; 12 more is a 26pt breath.
    static let turnGapExtra: CGFloat = 12
    static let processRail: CGFloat = 1.5
    static let processInset: CGFloat = 12
    static let fileRadius: CGFloat = 18
    static let fileGroupRadius: CGFloat = 22
    static let fileGroupInset: CGFloat = 5
    static let failureRadius: CGFloat = 20
    static let toolbarHeight: CGFloat = 30
    static let toolbarIcon: CGFloat = 14
    static let goalCardRadius: CGFloat = 28
}

/// One item, drawn by kind.
struct ConversationRow: View {
    let item: ConversationItem
    /// Whether this row's answer should be typed onto the page.
    var typing: Bool = false
    /// Called when typing that answer starts.
    var onTypingStarted: () -> Void = {}

    var body: some View {
        switch item {
        case .message(let id, .user, let text, _):
            UserBubble(
                itemId: id,
                text: text,
                attachments: DeliveredAttachments.attachments(for: text),
            )
        case .message(_, .assistant, let text, _):
            AgentText(text: text, typing: typing, onTypingStarted: onTypingStarted)
        case .message(_, .system, let text, _):
            SystemNote(text: text)
        case .failure(_, let message, let at):
            FailureCard(message: message, at: at)
        case .notice(_, let text, _):
            ConversationNotice(text: text)
        }
    }
}

/// The conversation talking about itself, centred in the stream.
///
/// A compaction is the one event in a session that changes what the operator is
/// looking at without anybody having said anything: the history above it is now
/// a summary. It is drawn as a line between the messages rather than as a card,
/// because it is not part of the conversation -- it is a note about it, and the
/// desktop draws it the same way.
private struct ConversationNotice: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(.quaternary)
                .frame(height: 1)
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .semibold))
                Text(text)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle()
                .fill(.quaternary)
                .frame(height: 1)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("conversation.notice")
    }

    /// The family's glyph: a compaction is about the history, a task runs on a
    /// terminal, a subagent is another worker.
    private var symbol: String {
        let lower = text.lowercased()
        if lower.contains("compact") || text.contains("压缩") {
            return "arrow.down.right.and.arrow.up.left"
        }
        if lower.contains("task") || text.contains("任务") {
            return "terminal"
        }
        if lower.contains("subagent") || text.contains("子代理") {
            return "person.2"
        }
        return "arrow.down.right.and.arrow.up.left"
    }
}

// MARK: - Messages

/// Selectable text: blocks when the body is Markdown, one run of text otherwise.
///
/// The block form carries the raw text as its accessibility label, so what
/// VoiceOver reads -- and what a test finds -- is what was said, not the
/// rendering of it.
private struct MessageText: View {
    let text: String
    /// Whether the words may be selected with the system selection UI.
    ///
    /// A user bubble answers `false`: the bubble's own menu copies the whole
    /// message, and two ways to take the words would compete for one hold.
    var selectable: Bool = true

    var body: some View {
        if MessageMarkdown.looksLikeMarkdown(text) {
            MarkdownMessage(text, selectable: selectable)
        } else if selectable {
            Text(text)
                .textSelection(.enabled)
        } else {
            Text(text)
        }
    }
}

/// The operator's words.
private struct UserBubble: View {
    @Environment(\.messageActions) private var actions
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.conversationSessionId) private var sessionId
    @Environment(\.sentMediaOccurrences) private var sentMediaOccurrences
    private var design = ConversationDesign()

    let itemId: String
    let text: String
    /// What this phone sent with the prompt, above the words.
    ///
    /// The computer's record carries the text alone, so an attachment that
    /// went with it would otherwise vanish the moment the screen reloaded --
    /// the operator sees the photo go up and then nothing.
    var attachments: [DeliveredAttachment] = []

    var body: some View {
        if design.isApple {
            appleBody
        } else {
            legacyBody
        }
    }

    /// Classic keeps the old chips and blue capsule exactly as they were.
    private var legacyBody: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: 6) {
                if !attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(attachments) { attachment in
                            attachmentMark(attachment)
                        }
                    }
                    .accessibilityIdentifier("message.attachments")
                }
                bubble
            }
        }
    }

    /// Apple Design draws local media as cards / a Photo Stack / rich file
    /// cards, and hides the synthetic text bubble for a media-only send.
    private var appleBody: some View {
        let bundle = sentMediaBundle
        let hideText = bundle.map {
            $0.isMediaOnlyPlaceholder || AttachmentDraft.isAutoPlaceholderPrompt(text)
        } ?? false
        return HStack(spacing: 0) {
            Spacer(minLength: 56)
            VStack(alignment: .trailing, spacing: 5) {
                if let bundle, !bundle.items.isEmpty {
                    UserMediaClusterView(
                        itemId: itemId,
                        bundle: bundle,
                        sessionId: sessionId,
                    )
                    .modifier(AppleMediaAccessibility(hiddenBubble: hideText, text: text))
                } else if !attachments.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(attachments) { attachment in
                            attachmentMark(attachment)
                        }
                    }
                    .accessibilityIdentifier("message.attachments")
                }
                if !hideText {
                    bubble
                }
            }
        }
    }

    /// The locally recorded send that belongs to this exact message.
    ///
    /// Reading `revision` keeps the row reactive when a send is recorded or
    /// evicted after this row first drew.
    private var sentMediaBundle: SentMediaBundle? {
        _ = SentMediaStore.shared.revision
        guard design.isApple, !sessionId.isEmpty else { return nil }
        let occurrence = sentMediaOccurrences[itemId] ?? 0
        return SentMediaStore.shared.bundle(
            for: text,
            sessionId: sessionId,
            occurrenceFromEnd: occurrence,
        )
    }

    /// The bubble with the system's own context menu on it.
    ///
    /// The menu is attached to the bubble body, not to the row: the blank space
    /// between the bubble and the other edge is not a message, so a hold there
    /// must do nothing. Attachments are outside it for the same reason -- they
    /// are what was sent with the words, not the words.
    private var bubble: some View {
        bubbleBody
            // What UIKit draws as the preview is the bubble's own shape, so the
            // system's shrink-to-fit scales one continuous bubble rather than a
            // transparent rectangle around it.
            .contentShape(
                .contextMenuPreview,
                RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous),
            )
            .contextMenu {
                Button { copy() } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
            }
            .accessibilityAction(named: Text("Copy")) { copy() }
            // The row is full width and the bubble sits at its trailing edge,
            // so what the menu is attached to is the bubble, not the row.
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// Put the raw text on the pasteboard and let the screen acknowledge it.
    ///
    /// The raw text, not the drawing: Markdown, line breaks and Unicode are
    /// what the operator asked to take away.
    private func copy() {
        UIPasteboard.general.string = text
        actions.didCopy()
    }

    /// A file that went with the prompt, above the bubble.
    ///
    /// Classic keeps the old on-accent chip. Apple Design draws its own
    /// capsule: the bubble's ink is white, and painting that ink onto a chip
    /// that sits on the page made a white label on a white ground.
    @ViewBuilder
    private func attachmentMark(_ attachment: DeliveredAttachment) -> some View {
        let icon = Image(systemName: attachment.isImage ? "photo" : "doc")
            .font(.system(size: 10, weight: .semibold))
        let name = Text(attachment.label)
            .font(.caption2)
            .lineLimit(1)
        if design.isApple {
            HStack(spacing: 4) {
                icon.foregroundStyle(.secondary)
                name.foregroundStyle(.primary)
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(.fill.tertiary, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
            }
        } else {
            HStack(spacing: 4) {
                icon
                name
            }
            .foregroundStyle(Theme.onAccent.opacity(0.85))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Theme.onAccent.opacity(0.12), in: Capsule())
        }
    }

    /// The bubble's look: the words, padded, on the accent colour.
    private var bubbleBody: some View {
        HStack(spacing: 0) {
            bubbleText
                // A name for the words themselves, never for the row. A query
                // by the message's label alone also finds the hidden turn index
                // on the right, which draws the same text; this identifier
                // belongs to the bubble's own words and only those, so
                // identifier plus label names one element.
                .accessibilityIdentifier("conversation.userMessage")
                .foregroundStyle(design.isApple ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.onAccent))
                .tint(design.isApple ? Color.white : Theme.onAccent)
                .padding(.horizontal, design.isApple ? ConversationAppleMetrics.bubblePaddingH : 14)
                .padding(.vertical, design.isApple ? ConversationAppleMetrics.bubblePaddingV : 9)
                .background { bubbleFill }
                .overlay { bubbleHighlight }
        }
    }

    private var bubbleFill: some View {
        let radius = design.isApple ? ConversationAppleMetrics.bubbleRadius : Theme.Radius.lg
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(bubbleColor)
    }

    /// Light mode keeps the star-blue accent. Dark mode leaves the pure white
    /// slab behind: a lifted deep blue, with white words on it.
    private var bubbleColor: AnyShapeStyle {
        if design.isApple {
            let fill = colorScheme == .dark ? ConversationAppleMetrics.nightBubble : Color.accentColor
            return AnyShapeStyle(fill)
        }
        return AnyShapeStyle(Color.accentColor.gradient)
    }

    /// A hairline of light along the top edge of the dark bubble.
    @ViewBuilder
    private var bubbleHighlight: some View {
        if design.isApple, colorScheme == .dark {
            RoundedRectangle(cornerRadius: ConversationAppleMetrics.bubbleRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.42), Color.white.opacity(0)],
                        startPoint: .top,
                        endPoint: .center,
                    ),
                    lineWidth: 0.5,
                )
        }
    }

    /// The words, with system selection off: the bubble's menu copies the whole
    /// message, and two selection surfaces for one bubble is one too many.
    private var bubbleText: some View {
        MessageText(text: text, selectable: false)
    }
}

/// Keeps a media-only bubble identifiable to VoiceOver and to the UI tests
/// even when the synthetic words bubble is hidden.
private struct AppleMediaAccessibility: ViewModifier {
    let hiddenBubble: Bool
    let text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if hiddenBubble {
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("conversation.userMessage")
                .accessibilityLabel(Text(text))
        } else {
            content
        }
    }
}

/// The agent's answer: the page, not a bubble.
private struct AgentText: View {
    /// The gate that holds a reveal while a drawer moves.
    @Environment(\.drawerGate) private var drawerGate
    private var design = ConversationDesign()
    let text: String
    /// Whether this answer is being typed onto the page as it arrives.
    var typing: Bool = false
    /// Called when that reveal begins.
    var onTypingStarted: () -> Void = {}

    var body: some View {
        TypewriterMessage(text: text, typing: typing, gate: drawerGate, onStarted: onTypingStarted)
            .font(.body)
            .modifier(ClassicBodySpacing(enabled: !design.isApple))
            .foregroundStyle(.primary)
            // A readable measure on a wide screen; edge to edge on a phone.
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }
}

/// What the system said, as an aside.
private struct SystemNote: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("system")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            MessageText(text: text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
    }
}

/// The old answer measure. Apple Design sets the 3.5pt spacing on each block
/// instead, so the two do not add.
private struct ClassicBodySpacing: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.lineSpacing(4)
        } else {
            content
        }
    }
}
