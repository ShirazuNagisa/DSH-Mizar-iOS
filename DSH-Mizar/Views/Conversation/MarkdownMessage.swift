//
//  MarkdownMessage.swift
//  DSH-Mizar
//
//  A model's answer, drawn block by block.
//
//  `Text` cannot draw the shape of a Markdown message. Given an
//  `AttributedString` parsed with `.full`, it renders characters and inline
//  attributes only: the paragraphs, list items, headings and tables live in
//  `presentationIntent`, and the characters themselves come back with no line
//  breaks -- measured, "第一行\n第二行" parses to "第一行 第二行". So a summary
//  arrived as one run-on paragraph, a list lost its bullets, and a table became
//  "列A列B12".
//
//  `MizarKit.MarkdownBlocks` cuts the message into blocks; this draws them.
//  Inline styling (bold, italic, code, links) is still the system's own
//  parser -- one line at a time, where it cannot swallow a line break.
//

import SwiftUI
import MizarKit
import UIKit

/// What to do when a link in a message points at a file on the computer.
///
/// Carried in the environment rather than passed down through the typewriter:
/// the typewriter redraws its blocks frame by frame while an answer arrives, and
/// a closure in its initialiser would change identity on every one of those
/// frames. The environment is read once by the block view that actually draws
/// the links.
private struct OpenDeliveredFileKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    /// Called with the path when a tapped link names a file the app can preview.
    var openDeliveredFile: (@MainActor (String) -> Void)? {
        get { self[OpenDeliveredFileKey.self] }
        set { self[OpenDeliveredFileKey.self] = newValue }
    }
}

/// A message body drawn as the blocks it is made of.
struct MarkdownMessage: View {
    /// The raw text, kept for VoiceOver: what is read is what was said, not the
    /// rendering of it.
    private let source: String
    private let blocks: [MarkdownBlock]
    /// Whether the words may be selected with the system selection UI.
    ///
    /// Assistant messages answer `true`. A user bubble answers `false`: its own
    /// menu copies the whole message, and two selection surfaces for one bubble
    /// is one too many.
    private let selectable: Bool

    init(_ source: String, selectable: Bool = true) {
        self.source = source
        self.blocks = MarkdownBlocks.parse(source)
        self.selectable = selectable
    }

    var body: some View {
        MarkdownBlocksView(blocks: blocks)
            .modifier(MarkdownSelection(enabled: selectable))
            // The whole message, not the rendering of it -- and, for a reveal,
            // not only the part that has been typed. An answer must be readable
            // by VoiceOver, and findable by a test, while it is still arriving.
            //
            // A message with a picture is the exception: collapsing it would
            // swallow the picture's own element, and a picture is something the
            // reader can open. Its blocks speak for themselves.
            .modifier(MessageAccessibility(source: source, hasImages: blocks.hasPictures))
    }
}

/// System text selection, on or off, in one modifier.
///
/// Kept apart from the message body so a user bubble can turn selection off
/// while the conversation still draws the same blocks as an answer.
private struct MarkdownSelection: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

extension Array where Element == MarkdownBlock {
    /// Whether any block is a picture. The one question the drawing and the
    /// accessibility of a message both ask.
    var hasPictures: Bool {
        contains { block in
            if case .image = block { return true }
            return false
        }
    }
}

/// How a finished message presents itself to VoiceOver and to tests.
private struct MessageAccessibility: ViewModifier {
    let source: String
    let hasImages: Bool

    func body(content: Content) -> some View {
        if hasImages {
            content.accessibilityElement(children: .contain)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(source)
        }
    }
}

/// A message's blocks, drawn.
///
/// Kept apart from ``MarkdownMessage`` so the typewriter can draw the same
/// blocks cut down to what has been typed, frame after frame, without parsing
/// the Markdown again on every one of them. The parse happens once when the
/// message arrives; a reveal only moves the boundary.
struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    /// When true, prose, headings, list items, quotes and wrapped code blocks
    /// draw through a native selectable text view so the long-press handles can
    /// select part of a finished answer. Defaults to false so existing message
    /// rendering and snapshots stay byte-for-byte unchanged.
    var selectableText: Bool = false

    /// Where a tapped local link goes, when this screen has somewhere to send it.
    @Environment(\.openDeliveredFile) private var openDeliveredFile
    /// The page's scroll, read at tap time so a drag cannot open a link.
    @Environment(\.conversationScrollActivity) private var scrollActivity
    /// Dark mode draws links in white, the accent colour, which is the same
    /// colour as body text there. An underline is the only thing left that says
    /// "this is a file that opens".
    @Environment(\.colorScheme) private var colorScheme
    private var design = ConversationDesign()

    /// Reading text scale and code wrap, read live so a settings change takes
    /// effect on the next redraw. Reading the two keys directly keeps every
    /// transcript row from observing the whole `AppSettings` object.
    @AppStorage(MizarSettings.readingScaleKey) private var readingScaleRaw = ReadingTextScale.standard.rawValue
    @AppStorage(MizarSettings.wrapCodeBlocksKey) private var wrapCodeBlocks = false
    /// The column of text this message is laid out in. Tables fit 2–3 columns
    /// into it instead of scrolling a 220pt column off the right edge.
    @State private var tableViewportWidth: CGFloat?

    private var readingScale: CGFloat {
        CGFloat((ReadingTextScale(rawValue: readingScaleRaw) ?? .standard).scaleFactor)
    }

    /// The reading fonts, resolved once per body instead of once per block.
    private struct Typography {
        let bodyFontOverride: Font?
        let codeFont: Font
        let bodyUIFont: UIFont
        let codeUIFont: UIFont
        let wrapsCode: Bool

        init(scale: CGFloat, wrapsCode: Bool) {
            self.wrapsCode = wrapsCode
            let bodyPoint = UIFont.preferredFont(forTextStyle: .body).pointSize
            let codePoint = UIFont.preferredFont(forTextStyle: .callout).pointSize
            bodyUIFont = UIFont.systemFont(ofSize: bodyPoint)
            codeUIFont = UIFont.monospacedSystemFont(ofSize: codePoint, weight: .regular)
            if scale != 1 {
                let bodySize = bodyPoint * scale
                let codeSize = codePoint * scale
                bodyFontOverride = .system(size: bodySize)
                codeFont = .system(size: codeSize, design: .monospaced)
            } else {
                bodyFontOverride = nil
                codeFont = .system(.callout, design: .monospaced)
            }
        }
    }

    var body: some View {
        let typography = Typography(scale: readingScale, wrapsCode: wrapCodeBlocks)
        stack(typography)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One place decides what a link does, and it decides for every link in
        // the message. A model writes file references as Markdown links --
        // measured over 290 session logs, `[x](<Sources/App/A.swift#L12>)` and
        // `[x](/absolute/path.pdf)`, never a `file://` URL -- so a plain
        // `Text` link sent them to Safari, which cannot open a path on the
        // computer and silently did nothing. A previewable one now opens the
        // drawer's preview page instead.
        .environment(\.openURL, OpenURLAction { url in
            if scrollActivity?.allowsLinkTap() == false {
                return .handled
            }
            if let path = LocalFileLink.path(in: url),
               PreviewKind(fileName: path).isPreviewable,
               let openDeliveredFile {
                openDeliveredFile(path)
                return .handled
            }
            // A path on the computer this app cannot draw, or a scheme nothing
            // here understands: swallowed rather than handed to Safari, which
            // would offer to search the web for a file name.
            if url.scheme == nil || url.scheme?.lowercased() == "file" {
                return .discarded
            }
            return .systemAction
        })
    }

    // MARK: - Blocks

    /// Classic keeps one even gap. Apple Design opens room above a heading
    /// and closes it again underneath, so a title belongs to the paragraph
    /// it introduces.
    @ViewBuilder
    private func stack(_ typography: Typography) -> some View {
        if design.isApple {
            let display = Self.grouped(blocks)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(display.enumerated()), id: \.offset) { index, item in
                    displayView(item, typography)
                        .padding(.top, appleGap(
                            before: item,
                            after: index > 0 ? display[index - 1] : nil,
                        ))
                }
            }
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.sm + 2) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block, typography)
                }
            }
        }
    }

    /// Consecutive image blocks become one left-aligned Photo Stack; any other
    /// block between them keeps each picture independent in its own place.
    static func grouped(_ blocks: [MarkdownBlock]) -> [MarkdownDisplayBlock] {
        var result: [MarkdownDisplayBlock] = []
        var pending: [ConversationImageTarget] = []
        func flush() {
            guard !pending.isEmpty else { return }
            if pending.count >= 2 {
                result.append(.imageGroup(pending))
            } else {
                for target in pending {
                    result.append(.block(.image(alt: target.alt, path: target.path)))
                }
            }
            pending.removeAll()
        }
        for block in blocks {
            if case .image(let alt, let path) = block {
                pending.append(ConversationImageTarget(path: path, alt: alt))
            } else {
                flush()
                result.append(.block(block))
            }
        }
        flush()
        return result
    }

    private func appleGap(
        before block: MarkdownDisplayBlock,
        after previous: MarkdownDisplayBlock?,
    ) -> CGFloat {
        guard let previous else { return 0 }
        if case .block(.heading(let level, _)) = block {
            return level <= 2 ? ConversationAppleMetrics.headingTop : ConversationAppleMetrics.headingTopMinor
        }
        if case .block(.heading) = previous {
            return ConversationAppleMetrics.headingBottom
        }
        return ConversationAppleMetrics.blockGap
    }

    @ViewBuilder
    private func displayView(_ display: MarkdownDisplayBlock, _ typography: Typography) -> some View {
        switch display {
        case .block(let block):
            blockView(block, typography)
        case .imageGroup(let targets):
            ConversationImageStackView(targets: targets)
                .padding(.vertical, Theme.Space.xxs)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, _ typography: Typography) -> some View {
        switch block {
        case .paragraph(let text):
            if selectableText {
                selectableProse(text, typography, secondary: false)
            } else {
                prose(text, typography)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .heading(let level, let text):
            if selectableText {
                SelectableTextView(
                    text: text,
                    font: uiHeadingFont(level),
                    readingScale: readingScale,
                    lineSpacing: 0,
                    underlinePreviewLinks: colorScheme == .dark,
                )
                .padding(.top, design.isApple ? 0 : (level <= 2 ? 4 : 2))
            } else {
                inline(text)
                    .font(headingFont(level))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, design.isApple ? 0 : (level <= 2 ? 4 : 2))
            }

        case .list(let items):
            VStack(alignment: .leading, spacing: design.isApple ? 4 : 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: selectableText ? .top : .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(typography.bodyFontOverride ?? .body)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 18, alignment: .trailing)
                        if selectableText {
                            selectableProse(item.text, typography, secondary: false)
                        } else {
                            prose(item.text, typography)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    // Nested items keep their own indent; the marker column is
                    // shared so a numbered list lines up on the dot.
                    .padding(.leading, CGFloat(item.indent) * 6)
                }
            }

        case .quote(let text):
            // The bar is an overlay on the text rather than a sibling in an
            // HStack: a shape has no height of its own, so as a sibling it
            // stretches to whatever the row is offered -- measured, a quote
            // drew a full-screen vertical line.
            Group {
                if selectableText {
                    selectableProse(text, typography, secondary: true)
                } else {
                    prose(text, typography)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
                .padding(.leading, 13)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.primary.opacity(0.18))
                        .frame(width: 3)
                }

        case .code(let language, let text):
            if design.isApple {
                MarkdownCodeBlock(
                    language: language,
                    text: text,
                    font: typography.codeFont,
                    codeUIFont: typography.codeUIFont,
                    readingScale: readingScale,
                    wrap: typography.wrapsCode,
                    selectableText: selectableText,
                )
            } else {
                classicCodeBlock(
                    language: language,
                    text: text,
                    font: typography.codeFont,
                    wrap: typography.wrapsCode,
                )
            }

        case .table(let table):
            tableView(table)

        case .divider:
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 0.5)
                .padding(.vertical, 2)

        case .image(let alt, let path):
            // The path is the message's, the bytes are the computer's: the row
            // loads its own and owns its own failure, so a picture that cannot
            // be had never takes the answer with it.
            ConversationImageView(target: ConversationImageTarget(path: path, alt: alt))
                .padding(.vertical, Theme.Space.xxs)
        }
    }

    // MARK: - Parts

    /// One line (or paragraph) of inline Markdown.
    ///
    /// Inline-only, preserving whitespace: emphasis, code spans and links are
    /// styled, and every newline inside the run stays a newline. A string the
    /// system parser refuses is drawn verbatim rather than dropped.
    private func inline(_ string: String) -> some View {
        InlineMarkdownText(
            text: string,
            underlinePreviewLinks: colorScheme == .dark,
        )
        .equatable()
    }

    /// Body copy. Apple Design lifts the line spacing a little; Classic leaves
    /// it to the answer row, which already applies the old 4pt measure. A
    /// zero here would replace that 4pt, so Classic applies nothing.
    @ViewBuilder
    private func prose(_ string: String, _ typography: Typography) -> some View {
        if design.isApple {
            scaledProse(
                inline(string).lineSpacing(ConversationAppleMetrics.bodyLineSpacing),
                typography,
            )
        } else {
            scaledProse(inline(string), typography)
        }
    }

    private func selectableProse(
        _ string: String,
        _ typography: Typography,
        secondary: Bool,
    ) -> some View {
        SelectableTextView(
            text: string,
            font: typography.bodyUIFont,
            readingScale: readingScale,
            lineSpacing: design.isApple ? ConversationAppleMetrics.bodyLineSpacing : 4,
            secondary: secondary,
            underlinePreviewLinks: colorScheme == .dark,
        )
    }

    @ViewBuilder
    private func scaledProse(_ content: some View, _ typography: Typography) -> some View {
        if let bodyFontOverride = typography.bodyFontOverride {
            content.font(bodyFontOverride)
        } else {
            content
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1, 2: .title3.weight(.semibold)
        case 3, 4: .headline
        default: .subheadline.weight(.semibold)
        }
    }

    private func uiHeadingFont(_ level: Int) -> UIFont {
        let style: UIFont.TextStyle
        switch level {
        case 1, 2: style = .title3
        case 3, 4: style = .headline
        default: style = .subheadline
        }
        let base = UIFont.preferredFont(forTextStyle: style)
        return UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
    }

    private func classicCodeBlock(
        language: String?,
        text: String,
        font: Font,
        wrap: Bool,
    ) -> some View {
        let detected = CodeSyntaxLanguage.detect(languageHint: language)
        let highlighted = CodeHighlightMemo.attributed(
            text: text,
            language: detected,
            font: font,
            colorScheme: colorScheme,
        )
        return VStack(alignment: .leading, spacing: 6) {
            if let label = codeLanguageLabel(language, detected: detected) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            if wrap {
                classicCodeBody(text: text, font: font, highlighted: highlighted)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal) {
                    // An empty fence still needs a line's height, or the block
                    // collapses to a border with nothing inside it. The line is
                    // fixed to its own width so an unwrapped fence can scroll
                    // sideways instead of clipping.
                    classicCodeBody(text: text, font: font, highlighted: highlighted)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(12)
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(maxWidth: .infinity, alignment: .leading)
                // A horizontal ScrollView is greedy in both directions unless told
                // otherwise; without this the block took the whole screen's height.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(2)
        .background(
            Color.primary.opacity(0.05),
            in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous),
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5),
        )
    }

    /// The fence's label: the language's own name when we know it, otherwise
    /// the info string the model wrote, in capitals.
    private func codeLanguageLabel(_ language: String?, detected: CodeSyntaxLanguage) -> String? {
        guard let language, !language.isEmpty else { return nil }
        if detected != .plain { return detected.displayName }
        return language.uppercased()
    }

    @ViewBuilder
    private func classicCodeBody(text: String, font: Font, highlighted: AttributedString?) -> some View {
        if let highlighted {
            Text(highlighted)
                .font(font)
        } else {
            Text(text.isEmpty ? " " : text)
                .font(font)
        }
    }

    /// A GFM table, as a grid that scrolls sideways when it is wider than the
    /// column of text it sits in.
    ///
    /// The grid is split out into ``MarkdownTableGrid`` because the horizontal
    /// scroller is what made cells truncate: a `ScrollView` proposes an
    /// unspecified width, `Grid` measured every cell as one line, and the
    /// `maxWidth` clamp then left the text with a single line to draw in. The
    /// grid measures its own columns and gives each a definite width, so a cell
    /// that does not fit wraps and its row grows.
    private func tableView(_ table: MarkdownTable) -> some View {
        let width = tableViewportWidth
        let grid = MarkdownTableGrid(table: table, availableWidth: width)
        return Group {
            if MarkdownTableGrid.fits(table, availableWidth: width) {
                grid
            } else {
                ScrollView(.horizontal) {
                    grid
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Same reason as the code block: a horizontal scroll view left to
        // itself takes the height it is offered, which in a conversation row is
        // the rest of the screen. Measuring here, not with a `GeometryReader`,
        // keeps that height.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { next in
            guard next > 0, tableViewportWidth != next else { return }
            tableViewportWidth = next
        }
    }
}

/// A message's blocks after Apple Design's adjacent-image coalescing.
enum MarkdownDisplayBlock: Equatable {
    case block(MarkdownBlock)
    case imageGroup([ConversationImageTarget])
}

/// An Apple Design code block: an 18pt continuous card, a quiet language
/// mark, and a copy control that turns into a tick.
private struct MarkdownCodeBlock: View {
    let language: String?
    let text: String
    let font: Font
    let codeUIFont: UIFont
    let readingScale: CGFloat
    let wrap: Bool
    var selectableText: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    private var detectedLanguage: CodeSyntaxLanguage {
        CodeSyntaxLanguage.detect(languageHint: language)
    }

    private var languageLabel: String? {
        guard let language, !language.isEmpty else { return nil }
        if detectedLanguage != .plain { return detectedLanguage.displayName }
        return language.uppercased()
    }

    private var highlighted: AttributedString? {
        CodeHighlightMemo.attributed(
            text: text,
            language: detectedLanguage,
            font: font,
            colorScheme: colorScheme,
        )
    }

    private var highlightedNS: NSAttributedString? {
        let scaled = readingScale == 1 ? codeUIFont : codeUIFont.withSize(codeUIFont.pointSize * readingScale)
        return CodeHighlightMemo.nsAttributed(text: text, language: detectedLanguage, font: scaled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let languageLabel {
                    Text(languageLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = text
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(copied ? Theme.running : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? Text("Code copied") : Text("Copy code"))
                .mizarFeedback(.selection, trigger: copied) { _, isCopied in isCopied }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.top, 4)

            if wrap {
                if selectableText {
                    if let highlightedNS {
                        HighlightedCodeText(attributed: highlightedNS)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                            .padding(.top, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        SelectableTextView(
                            text: text.isEmpty ? " " : text,
                            markdown: false,
                            font: codeUIFont,
                            readingScale: readingScale,
                            lineSpacing: 0,
                            underlinePreviewLinks: false,
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .padding(.top, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let highlighted {
                    Text(highlighted)
                        .font(font)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .padding(.top, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(text.isEmpty ? " " : text)
                        .font(font)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .padding(.top, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ScrollView(.horizontal) {
                    if let highlighted {
                        Text(highlighted)
                            .font(font)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                            .padding(.top, 2)
                    } else {
                        Text(text.isEmpty ? " " : text)
                            .font(font)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                            .padding(.top, 2)
                    }
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(
            Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: ConversationAppleMetrics.codeRadius, style: .continuous),
        )
        .overlay(
            RoundedRectangle(cornerRadius: ConversationAppleMetrics.codeRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5),
        )
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

/// A selectable code block whose characters are already coloured.
///
/// `SelectableTextView` draws a plain string. This is the same passive text
/// view with the highlighted attributed string, so a wrapped fence can still
/// be selected without losing the syntax colours.
private struct HighlightedCodeText: UIViewRepresentable {
    let attributed: NSAttributedString

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.widthTracksTextView = true
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.dataDetectorTypes = []
        view.isFindInteractionEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.attributedText = attributed
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        guard uiView.attributedText != attributed else { return }
        uiView.attributedText = attributed
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextView,
        context: Context,
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(measured.height))
    }
}

/// Short conversation fences, remembered so a scrolling transcript does not
/// re-lex the same block on every frame. A fence past the budget stays plain;
/// the source preview has its own page for a whole file.
@MainActor
private enum CodeHighlightMemo {
    static let byteBudget = 65_536

    private struct Key: Hashable {
        let text: String
        let language: CodeSyntaxLanguage
        let dark: Bool
        let font: String
    }

    private static var swiftStore: [Key: AttributedString] = [:]
    private static var nsStore: [String: NSAttributedString] = [:]

    static func attributed(
        text: String,
        language: CodeSyntaxLanguage,
        font: Font,
        colorScheme: ColorScheme,
    ) -> AttributedString? {
        guard language != .plain, !text.isEmpty, text.utf8.count <= byteBudget else { return nil }
        let key = Key(
            text: text,
            language: language,
            dark: colorScheme == .dark,
            font: String(describing: font),
        )
        if let hit = swiftStore[key] { return hit }
        let value = CodeSyntaxTheme.attributedString(
            for: text,
            language: language,
            font: font,
            colorScheme: colorScheme,
        )
        if swiftStore.count > 32 { swiftStore.removeAll(keepingCapacity: true) }
        swiftStore[key] = value
        return value
    }

    static func nsAttributed(
        text: String,
        language: CodeSyntaxLanguage,
        font: UIFont,
    ) -> NSAttributedString? {
        guard language != .plain, !text.isEmpty, text.utf8.count <= byteBudget else { return nil }
        let key = "\(language.rawValue)\u{0}\(font.pointSize)\u{0}\(text)"
        if let hit = nsStore[key] { return hit }
        let value = CodeSyntaxTheme.attributedNSString(
            for: text,
            language: language,
            font: font,
            lineSpacing: 1,
        )
        if nsStore.count > 32 { nsStore.removeAll(keepingCapacity: true) }
        nsStore[key] = value
        return value
    }
}

// MARK: - The table grid

/// A GFM table's grid, without the scroller around it.
///
/// Inside a horizontal `ScrollView` the grid is measured with an unspecified
/// width, and a `Text` given one reports its single-line size. Clamping that
/// with a flexible frame left every row one line tall, so a long cell was cut
/// off with an ellipsis. A definite width per column is what makes the text
/// wrap instead: the width its own text asks for, clamped to the band the
/// flexible frame used to express, so short tables keep the widths they had.
///
/// Split out from the view above for the snapshot suite as well:
/// `ImageRenderer` draws a `Grid` and draws nothing inside a `ScrollView`, so
/// this is the largest piece of the table that can be pinned as a reference.
struct MarkdownTableGrid: View {
    let table: MarkdownTable
    /// The text column this table may occupy. `nil` keeps the standalone
    /// measurement used by snapshots and any caller that does not know a width.
    var availableWidth: CGFloat? = nil

    /// The band a column may occupy. The same numbers the old flexible frame
    /// used, so a short table does not change size.
    private static let minWidth: CGFloat = 84
    private static let maxWidth: CGFloat = 220
    /// Horizontal padding on each cell. The viewport budget subtracts it.
    private static let horizontalPadding: CGFloat = 20
    /// The narrowest text width a fitted column may keep. Below this, a wide
    /// table scrolls instead of crushing every column.
    private static let minFitWidth: CGFloat = 72

    var body: some View {
        let widths = Self.columnWidths(for: table, availableWidth: availableWidth)
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(table.header.indices, id: \.self) { column in
                    tableCell(
                        table.header[column],
                        alignment: table.alignment(at: column),
                        isHeader: true,
                        fill: Color.primary.opacity(0.06),
                        width: widths[column],
                    )
                }
            }
            ForEach(table.rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(table.header.indices, id: \.self) { column in
                        tableCell(
                            table.rows[row][column],
                            alignment: table.alignment(at: column),
                            isHeader: false,
                            fill: row.isMultiple(of: 2) ? .clear : Color.primary.opacity(0.03),
                            width: widths[column],
                        )
                    }
                }
            }
        }
        // A parent that offers leftover height (the snapshot frame, a row)
        // must not stretch the table. Rows stay as tall as their text; a
        // short cell still fills its own row via the flexible frame above.
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5),
        )
    }

    // MARK: - Measuring

    /// Whether the table can sit in `availableWidth` without a horizontal scroller.
    ///
    /// `nil` has not been measured yet, so the scroller stays until the column
    /// reports a width. One or two or three columns that fit at 72pt each do.
    /// Four or more that cannot are left to scroll at their natural widths.
    static func fits(_ table: MarkdownTable, availableWidth: CGFloat?) -> Bool {
        guard let availableWidth, availableWidth > 0 else { return false }
        let natural = columnWidths(for: table)
        guard natural.count >= 2 else { return true }
        let padding = horizontalPadding * CGFloat(natural.count)
        let naturalTotal = natural.reduce(0, +) + padding
        if naturalTotal <= availableWidth { return true }
        let minimumTotal = (minFitWidth + horizontalPadding) * CGFloat(natural.count)
        return minimumTotal <= availableWidth
    }

    /// How wide each column is, from the widest thing it has to hold.
    ///
    /// Measured with the same text style the cells are drawn in, so Dynamic
    /// Type and CJK widths are the layout engine's answer rather than a count
    /// of characters. Inline markup is stripped with the same system inline
    /// parse the cells draw; bold runs measure a hair narrow, which only wraps
    /// a line earlier and never truncates one.
    ///
    /// When `availableWidth` is set and the natural 84...220 columns would run
    /// past it, but every column can still keep 72pt, the spare width is split
    /// by the unclamped content width. The long column keeps the larger share
    /// and the total, padding included, is the viewport.
    ///
    /// - Parameters:
    ///   - table: the table.
    ///   - availableWidth: the text column, or `nil` to keep the 84...220 band.
    /// - Returns: one width per column.
    static func columnWidths(for table: MarkdownTable, availableWidth: CGFloat? = nil) -> [CGFloat] {
        let natural = naturalColumnWidths(for: table)
        guard let availableWidth, availableWidth > 0, natural.count >= 2 else { return natural }
        let padding = horizontalPadding * CGFloat(natural.count)
        let naturalTotal = natural.reduce(0, +) + padding
        guard naturalTotal > availableWidth else { return natural }
        let minimumTotal = (minFitWidth + horizontalPadding) * CGFloat(natural.count)
        guard minimumTotal <= availableWidth else { return natural }
        return distribute(
            contentColumnWidths(for: table),
            budget: availableWidth - padding,
            minimum: minFitWidth,
        )
    }

    private static func naturalColumnWidths(for table: MarkdownTable) -> [CGFloat] {
        contentColumnWidths(for: table).map { widest in
            min(max(widest, minWidth), maxWidth)
        }
    }

    /// Unclamped content width of each column, used as the fit ratio.
    private static func contentColumnWidths(for table: MarkdownTable) -> [CGFloat] {
        let body = UIFont.preferredFont(forTextStyle: .callout)
        let header = UIFont.systemFont(ofSize: body.pointSize, weight: .semibold)
        return table.header.indices.map { column in
            var widest = measuredWidth(of: table.header[column], font: header)
            for row in table.rows where column < row.count {
                widest = max(widest, measuredWidth(of: row[column], font: body))
            }
            return max((widest + 2).rounded(.up), 1)
        }
    }

    /// Split `budget` by content width, keeping every column at least `minimum`,
    /// and put the leftover point on the widest column so the sum is exact.
    private static func distribute(
        _ measured: [CGFloat],
        budget: CGFloat,
        minimum: CGFloat,
    ) -> [CGFloat] {
        let count = measured.count
        guard count > 0 else { return [] }
        let sum = measured.reduce(0, +)
        var widths = measured.map { value in
            sum > 0 ? (value / sum) * budget : budget / CGFloat(count)
        }
        for _ in 0..<4 {
            var deficit: CGFloat = 0
            var flexible: [Int] = []
            for index in widths.indices {
                if widths[index] < minimum {
                    deficit += minimum - widths[index]
                    widths[index] = minimum
                } else if widths[index] > minimum + 0.5 {
                    flexible.append(index)
                }
            }
            guard deficit > 0.5, !flexible.isEmpty else { break }
            let flexSum = flexible.reduce(CGFloat(0)) { $0 + widths[$1] }
            let room = flexSum - CGFloat(flexible.count) * minimum
            guard room > deficit, flexSum > 0 else {
                for index in flexible { widths[index] = minimum }
                break
            }
            for index in flexible {
                widths[index] -= (widths[index] / flexSum) * deficit
            }
        }
        let delta = budget - widths.reduce(0, +)
        if let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
            widths[widest] += delta
        }
        return widths
    }

    private static func measuredWidth(of markdown: String, font: UIFont) -> CGFloat {
        let plain = (try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace),
        )).map { String($0.characters) } ?? markdown
        return (plain as NSString).size(withAttributes: [.font: font]).width
    }

    // MARK: - One cell

    private func tableCell(
        _ text: String,
        alignment: MarkdownTableAlignment,
        isHeader: Bool,
        fill: Color,
        width: CGFloat,
    ) -> some View {
        InlineMarkdownText(text: text)
            .equatable()
            .font(isHeader ? .callout.weight(.semibold) : .callout)
            .multilineTextAlignment(alignment.tableTextAlignment)
            .frame(width: width, alignment: alignment.tableTopAlignment)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            // The text's own height is what sizes the row. The flexible frame
            // only accepts the height the row already chose, so a short
            // neighbour's fill and bottom rule meet the tall cell, and the
            // words stay at the top. Marking the cell unsized on the vertical
            // axis drops that text height and the row collapses to one line.
            .frame(maxHeight: .infinity, alignment: alignment.tableTopAlignment)
            .background(fill)
            // Row and column lines, drawn inside the cell so the grid needs no
            // divider rows of its own.
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(height: 0.5)
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 0.5)
            }
    }
}

// MARK: - Inline Markdown

/// One line (or paragraph) of inline Markdown.
///
/// Shared by the block renderer and the table grid.
///
/// Its equality is exactly the two inputs that can change the drawing. SwiftUI
/// can therefore leave a body unchanged by an outer drawer update without
/// parsing the same inline Markdown again. The parse stays value-local: no
/// message text or rendered attributes enter a cache.
struct InlineMarkdownText: View, Equatable {
    let text: String
    let underlinePreviewLinks: Bool

    init(text: String, underlinePreviewLinks: Bool = false) {
        self.text = text
        self.underlinePreviewLinks = underlinePreviewLinks
    }

    @ViewBuilder
    var body: some View {
        if let attributed = Self.attributedString(
            for: text,
            underlinePreviewLinks: underlinePreviewLinks,
        ) {
            Text(attributed)
        } else {
            Text(text)
        }
    }

    /// The inline-only system parse. Kept separate so tests inspect the same
    /// attributed output the `Text` view receives.
    static func attributedString(
        for text: String,
        underlinePreviewLinks: Bool,
    ) -> AttributedString? {
        guard var attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace),
        ) else {
            return nil
        }
        if underlinePreviewLinks {
            // File links are the app's accent colour. In dark mode the accent
            // is white, so the link and the sentence look identical; the
            // underline is the affordance, not decoration.
            let ranges = attributed.runs.compactMap { run -> Range<AttributedString.Index>? in
                guard let link = run.link,
                      let path = LocalFileLink.path(in: link),
                      PreviewKind(fileName: path).isPreviewable else { return nil }
                return run.range
            }
            for range in ranges {
                attributed[range].underlineStyle = .single
            }
        }
        return attributed
    }
}

private extension MarkdownTableAlignment {
    var tableTopAlignment: Alignment {
        switch self {
        case .leading: .topLeading
        case .center: .top
        case .trailing: .topTrailing
        }
    }

    var tableTextAlignment: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
