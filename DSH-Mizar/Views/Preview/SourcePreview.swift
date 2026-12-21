//
//  SourcePreview.swift
//  DSH-Mizar
//
//  A source file, in the preview sheet.
//
//  TextKit 1 rather than a SwiftUI `Text`: a source file is a page of
//  monospaced lines the operator selects from and scrolls through, and a
//  `UITextView` is the view built for that. The line numbers live in their own
//  view, pinned to the left edge, so a selection never copies one.
//
//  What is drawn is a prefix, decoded by `SourceText`. Colour comes from
//  `CodeSyntaxHighlighter`, off the main actor, and stops inside its byte
//  budget so a megabyte file still opens. The navigation bar says the language
//  and the length. A pill appears only when the prefix was cut, or the bytes
//  were not UTF-8.
//

import MizarKit
import SwiftUI
import UIKit

/// What the preview sheet's title needs, once a source file has been read.
struct SourcePreviewMetadata: Equatable, Sendable {
    let language: CodeSyntaxLanguage
    let lineCount: Int
    let encoding: SourceText.Encoding
    let truncated: Bool
    let rawText: String
}

struct SourcePreview: View {
    let url: URL
    /// The name the operator opened. A cached file on disk is often hashed, so
    /// the extension — and `Makefile` — have to come from here.
    var fileName: String? = nil
    var wrapLines: Bool = false
    /// Bumped by the code menu's Find item. Zero never opens the find bar.
    var findRequestToken: Int = 0
    var onMetadata: (SourcePreviewMetadata?) -> Void = { _ in }

    @State private var text = ""
    @State private var tokens: [CodeTokenSpan] = []
    @State private var metadata: SourcePreviewMetadata?
    @State private var failure: String?
    @State private var ready = false

    var body: some View {
        Group {
            if let failure {
                message(failure)
            } else if ready {
                SourceTextView(
                    text: text,
                    tokens: tokens,
                    lineCount: metadata?.lineCount ?? 0,
                    wrapLines: wrapLines,
                    findRequestToken: findRequestToken,
                )
                .ignoresSafeArea(.container, edges: [.top, .bottom])
                .overlay(alignment: .bottom) {
                    if let metadata, metadata.truncated || metadata.encoding != .utf8 {
                        notice(metadata)
                    }
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: loadIdentity) { await load() }
        // The text view itself carries `preview.code`; an identifier on this
        // container would be propagated down and replace it.
    }

    private var loadIdentity: String { "\(url.path)\u{0}\(fileName ?? "")" }

    // MARK: - The file

    private func load() async {
        ready = false
        failure = nil
        metadata = nil
        onMetadata(nil)
        let name = fileName ?? url.lastPathComponent
        let target = url
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { () -> LoadedSource in
                let result = try SourceText.read(target)
                let language = CodeSyntaxLanguage.detect(fileName: name)
                let spans = CodeSyntaxHighlighter.tokenize(result.text, language: language)
                return LoadedSource(preview: result, language: language, tokens: spans)
            }.value
            guard !Task.isCancelled else { return }
            let meta = SourcePreviewMetadata(
                language: loaded.language,
                lineCount: loaded.preview.lineCount,
                encoding: loaded.preview.encoding,
                truncated: loaded.preview.truncated,
                rawText: loaded.preview.text,
            )
            text = loaded.preview.text
            tokens = loaded.tokens
            metadata = meta
            ready = true
            onMetadata(meta)
        } catch SourceText.Failure.binary {
            failure = String(localized: "This file is not text this app can read.")
        } catch {
            failure = String(localized: "The saved copy of this file could not be read.")
        }
    }

    /// A floating note. Language and length live in the navigation bar, so this
    /// only appears when the page is not showing the whole file as UTF-8.
    private func notice(_ metadata: SourcePreviewMetadata) -> some View {
        VStack(spacing: 2) {
            if metadata.truncated {
                Text(String(localized: "Showing the first 1 MB.", table: SidePlaneTable.name))
            }
            if metadata.encoding != .utf8 {
                Text(String(
                    format: String(localized: "Opened as %@", table: SidePlaneTable.name),
                    metadata.encoding.displayName,
                ))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .liquidCapsule(interactive: false)
        .padding(.bottom, 16)
        .accessibilityIdentifier("preview.source.caption")
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("preview.source.failed")
    }
}

/// The decoded file plus the spans computed beside it, off the main actor.
private struct LoadedSource: Sendable {
    let preview: SourceText.Preview
    let language: CodeSyntaxLanguage
    let tokens: [CodeTokenSpan]
}

/// The text itself: read-only, selectable, monospaced, and scrollable.
private struct SourceTextView: UIViewRepresentable {
    let text: String
    let tokens: [CodeTokenSpan]
    let lineCount: Int
    let wrapLines: Bool
    let findRequestToken: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CodeSourceTextView {
        let view = CodeSourceTextView()
        context.coordinator.update(
            view,
            text: text,
            tokens: tokens,
            lineCount: lineCount,
            wrap: wrapLines,
            findToken: findRequestToken,
        )
        return view
    }

    func updateUIView(_ view: CodeSourceTextView, context: Context) {
        context.coordinator.update(
            view,
            text: text,
            tokens: tokens,
            lineCount: lineCount,
            wrap: wrapLines,
            findToken: findRequestToken,
        )
    }

    @MainActor
    final class Coordinator {
        private var appliedText: String?
        private var appliedCategory: UIContentSizeCategory?
        private var appliedWrap: Bool?
        private var lastFindToken = 0

        func update(
            _ view: CodeSourceTextView,
            text: String,
            tokens: [CodeTokenSpan],
            lineCount: Int,
            wrap: Bool,
            findToken: Int,
        ) {
            let category = view.traitCollection.preferredContentSizeCategory
            if appliedText != text || appliedCategory != category {
                let font = Self.codeFont(compatibleWith: view.traitCollection)
                let styled = CodeSyntaxTheme.attributedNSString(
                    for: text,
                    tokens: tokens,
                    font: font,
                    lineSpacing: 3.5,
                )
                view.show(text: styled, lineCount: lineCount)
                appliedText = text
                appliedCategory = category
            }
            if appliedWrap != wrap {
                view.setWrap(wrap)
                appliedWrap = wrap
            }
            if findToken != lastFindToken, findToken > 0 {
                lastFindToken = findToken
                view.presentFindIfPossible()
            }
        }

        static func codeFont(compatibleWith traits: UITraitCollection) -> UIFont {
            let base = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            return UIFontMetrics(forTextStyle: .callout).scaledFont(for: base, compatibleWith: traits)
        }
    }
}

/// A read-only text view with a sticky line-number gutter.
///
/// TextKit 1 (`NSLayoutManager`) is used on purpose. Line fragments for the
/// visible rect are exact for both wrapped and unwrapped lines, and a gutter
/// that is not part of the text storage cannot be copied.
final class CodeSourceTextView: UITextView {
    let gutter = CodeLineNumberGutterView()
    fileprivate var lineStarts: [Int] = [0]
    fileprivate var logicalLineCount = 0
    fileprivate var gutterWidth: CGFloat = 40
    fileprivate var wrapLines = false
    private var hasContent = false
    private var pendingFind = false
    private var lastViewport: CGFloat = -1
    private var lastWrapApplied: Bool?
    /// The unwrapped page's real width and height. TextKit keeps shrinking
    /// `contentSize` back to the viewport; these are what horizontal scrolling
    /// has to restore.
    private var unwrappedContentWidth: CGFloat = 0
    private var unwrappedContentHeight: CGFloat = 0
    private var isFixingContentSize = false

    init() {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isScrollEnabled = true
        isFindInteractionEnabled = true
        backgroundColor = .clear
        dataDetectorTypes = []
        alwaysBounceVertical = true
        isDirectionalLockEnabled = true
        alwaysBounceHorizontal = false
        contentInsetAdjustmentBehavior = .automatic
        if #available(iOS 26.0, *) {
            topEdgeEffect.style = .soft
            bottomEdgeEffect.style = .soft
        }
        autocorrectionType = .no
        autocapitalizationType = .none
        smartDashesType = .no
        smartQuotesType = .no
        accessibilityIdentifier = "preview.code"
        gutter.isUserInteractionEnabled = false
        gutter.isAccessibilityElement = false
        gutter.backgroundColor = .clear
        gutter.isOpaque = false
        gutter.contentMode = .redraw
        gutter.textView = self
        addSubview(gutter)
        updateGutterMetrics()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var contentSize: CGSize {
        didSet {
            guard !isFixingContentSize else { return }
            guard !wrapLines, unwrappedContentWidth > bounds.width + 1,
                  contentSize.width + 0.5 < unwrappedContentWidth else { return }
            isFixingContentSize = true
            contentSize = CGSize(width: unwrappedContentWidth, height: contentSize.height)
            isFixingContentSize = false
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyContainerIfNeeded()
        if !wrapLines, unwrappedContentWidth > bounds.width + 1 {
            let target = CGSize(
                width: unwrappedContentWidth,
                height: max(contentSize.height, unwrappedContentHeight),
            )
            if abs(contentSize.width - target.width) > 0.5 || contentSize.height + 0.5 < target.height {
                isFixingContentSize = true
                contentSize = target
                isFixingContentSize = false
            }
        }
        positionGutter()
        bringSubviewToFront(gutter)
        gutter.setNeedsDisplay()
    }

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        super.setContentOffset(contentOffset, animated: animated)
        positionGutter()
        gutter.setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, pendingFind else { return }
        pendingFind = false
        findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func show(text: NSAttributedString, lineCount: Int) {
        let keep = hasContent ? anchorCharacter() : nil
        hasContent = true
        attributedText = text
        logicalLineCount = max(lineCount, 0)
        rebuildLineStarts()
        updateGutterMetrics()
        lastViewport = -1
        lastWrapApplied = nil
        setNeedsLayout()
        if bounds.width > 1 { layoutIfNeeded() }
        if let keep {
            layoutIfNeeded()
            restore(keep)
        }
        gutter.setNeedsDisplay()
    }

    func setWrap(_ wrap: Bool) {
        guard wrap != wrapLines else { return }
        let anchor = anchorCharacter()
        wrapLines = wrap
        lastViewport = -1
        lastWrapApplied = nil
        if wrap { contentOffset.x = 0 }
        setNeedsLayout()
        layoutIfNeeded()
        restore(anchor)
        gutter.setNeedsDisplay()
    }

    func presentFindIfPossible() {
        guard window != nil else {
            pendingFind = true
            return
        }
        findInteraction?.presentFindNavigator(showingReplace: false)
    }

    /// The face the code was styled with, so a blank line and a typed line
    /// share one baseline. A bare newline glyph reports a different one.
    fileprivate var codeFont: UIFont {
        SourceTextView.Coordinator.codeFont(compatibleWith: traitCollection)
    }

    fileprivate var gutterFont: UIFont {
        let base = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        return UIFontMetrics(forTextStyle: .caption2).scaledFont(for: base, compatibleWith: traitCollection)
    }

    fileprivate func lineNumber(at location: Int) -> Int {
        var low = 0
        var high = lineStarts.count
        while low < high {
            let mid = (low + high) / 2
            if lineStarts[mid] <= location { low = mid + 1 } else { high = mid }
        }
        return max(low, 1)
    }

    private func updateGutterMetrics() {
        let digits = max(2, String(max(logicalLineCount, 1)).count)
        gutterWidth = max(40, CGFloat(digits) * 8 + 20)
        textContainerInset = UIEdgeInsets(top: 12, left: gutterWidth + 12, bottom: 32, right: 16)
        horizontalScrollIndicatorInsets.left = gutterWidth
    }

    private func rebuildLineStarts() {
        let ns = (textStorage.string as NSString)
        var starts = [0]
        let length = ns.length
        var cursor = 0
        while cursor < length {
            if ns.character(at: cursor) == 10 { starts.append(cursor + 1) }
            cursor += 1
        }
        lineStarts = starts
    }

    private func positionGutter() {
        let frame = CGRect(x: contentOffset.x, y: contentOffset.y, width: gutterWidth, height: bounds.height)
        if gutter.frame != frame { gutter.frame = frame }
    }

    private func applyContainerIfNeeded() {
        let viewport = bounds.width
        guard viewport > 1 else { return }
        guard viewport != lastViewport || wrapLines != lastWrapApplied else { return }
        lastViewport = viewport
        lastWrapApplied = wrapLines
        let available = max(20, viewport - textContainerInset.left - textContainerInset.right)
        if wrapLines {
            unwrappedContentWidth = 0
            unwrappedContentHeight = 0
            textContainer.widthTracksTextView = true
            textContainer.size = CGSize(width: available, height: .greatestFiniteMagnitude)
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = false
        } else {
            textContainer.widthTracksTextView = false
            // A finite stand-in for an unwrapped line. `greatestFiniteMagnitude`
            // overflows TextKit's layout; 160_000 pt still covers a minified line.
            textContainer.size = CGSize(width: 160_000, height: CGFloat.greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: textContainer)
            var widest: CGFloat = 0
            let glyphs = layoutManager.glyphRange(for: textContainer)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, lineUsed, _, _, _ in
                widest = max(widest, lineUsed.width)
            }
            textContainer.size = CGSize(width: max(available, ceil(widest) + 48), height: .greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let totalWidth = max(viewport, ceil(textContainerInset.left + widest + textContainerInset.right + 24))
            let totalHeight = max(contentSize.height, ceil(used.height) + textContainerInset.top + textContainerInset.bottom)
            unwrappedContentWidth = totalWidth
            unwrappedContentHeight = totalHeight
            showsHorizontalScrollIndicator = totalWidth > viewport + 1
            alwaysBounceHorizontal = totalWidth > viewport + 1
        }
    }

    private func anchorCharacter() -> Int {
        guard textStorage.length > 0 else { return 0 }
        let point = CGPoint(x: 0, y: max(0, contentOffset.y - textContainerInset.top + 1))
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        return min(layoutManager.characterIndexForGlyph(at: glyph), max(textStorage.length - 1, 0))
    }

    private func restore(_ character: Int) {
        guard textStorage.length > 0 else { return }
        let clamped = min(max(character, 0), textStorage.length - 1)
        let glyph = layoutManager.glyphIndexForCharacter(at: clamped)
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = rect.origin.y + textContainerInset.top - 8
        let minY = -adjustedContentInset.top
        let maxY = max(minY, contentSize.height - bounds.height + adjustedContentInset.bottom)
        setContentOffset(CGPoint(x: 0, y: min(max(y, minY), maxY)), animated: false)
    }
}

/// Line numbers drawn beside the code. Not part of the text, so Copy skips them.
final class CodeLineNumberGutterView: UIView {
    weak var textView: CodeSourceTextView?

    override func draw(_ rect: CGRect) {
        guard let textView else { return }
        UIColor.secondarySystemBackground.withAlphaComponent(0.96).setFill()
        UIBezierPath(rect: bounds).fill()
        let hairline = UIBezierPath()
        hairline.move(to: CGPoint(x: bounds.width - 0.5, y: 0))
        hairline.addLine(to: CGPoint(x: bounds.width - 0.5, y: bounds.height))
        UIColor.separator.withAlphaComponent(0.45).setStroke()
        hairline.lineWidth = 0.5
        hairline.stroke()

        let layout = textView.layoutManager
        guard textView.textStorage.length > 0 else { return }
        let inset = textView.textContainerInset
        // Origin x stays 0. A short line's fragment lives at the left of the
        // container; shifting the query by contentOffset.x drops its number
        // once the page has scrolled right.
        let visible = CGRect(
            x: 0,
            y: textView.contentOffset.y - inset.top,
            width: max(textView.bounds.width, 1),
            height: textView.bounds.height,
        ).insetBy(dx: -4, dy: -24)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: textView.textContainer)
        guard glyphs.length > 0 else { return }
        let ns = textView.textStorage.string as NSString
        let font = textView.gutterFont
        let color = UIColor.tertiaryLabel
        layout.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, glyphRange, _ in
            guard glyphRange.location < layout.numberOfGlyphs else { return }
            let charRange = layout.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            guard charRange.location < ns.length else { return }
            let lineRange = ns.lineRange(for: NSRange(location: charRange.location, length: 0))
            guard charRange.location == lineRange.location else { return }
            let fragment = layout.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
            let baselineY = fragment.origin.y + textView.codeFont.ascender + inset.top - textView.contentOffset.y
            let number = "\(textView.lineNumber(at: charRange.location))" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
            ]
            let size = number.size(withAttributes: attrs)
            number.draw(
                at: CGPoint(x: self.bounds.width - 10 - size.width, y: baselineY - font.ascender),
                withAttributes: attrs,
            )
        }
    }
}
