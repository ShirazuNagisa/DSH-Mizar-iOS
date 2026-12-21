//
//  SelectableTextView.swift
//  DSH-Mizar
//
//  A read-only, non-scrolling UITextView behind SwiftUI. System `Text` on iOS
//  only offers whole-block copy through `.textSelection(.enabled)`; a UITextView
//  gives the native long-press handles so part of an answer can be selected.
//
//  It is deliberately passive: no scrolling, no editing, no data detectors.
//  Its height is measured at the proposed width, and its attributed text is
//  only rebuilt when the rendered content truly changes -- a parent redraw or
//  a scroll tick must never clear an active selection.
//

import MizarKit
import SwiftUI
import UIKit

private struct NativeTextSelectionEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Enables UIKit-backed partial text selection for finished assistant text.
    ///
    /// `ImageRenderer` cannot rasterise UIKit views, so `SnapshotHarness`
    /// disables this to render the equivalent SwiftUI `Text` layout.
    var nativeTextSelectionEnabled: Bool {
        get { self[NativeTextSelectionEnabledKey.self] }
        set { self[NativeTextSelectionEnabledKey.self] = newValue }
    }
}

/// Whether the conversation is moving under the finger.
///
/// Not observed: a scroll tick must not redraw the transcript. Message links
/// read it at the moment of the tap.
@MainActor
final class ConversationScrollActivity {
    var isScrolling = false
    var lastScrollEndedAt: Date?

    /// Records a scroll-phase transition. The cooldown clock starts only when
    /// a drag, coast, or bounce actually ends.
    func noteScrolling(_ scrolling: Bool, now: Date = .now) {
        if isScrolling, !scrolling {
            lastScrollEndedAt = now
        }
        isScrolling = scrolling
    }

    func timeSinceScrollEnded(at now: Date = .now) -> TimeInterval? {
        lastScrollEndedAt.map { now.timeIntervalSince($0) }
    }

    func allowsLinkTap(at now: Date = .now) -> Bool {
        LinkTapGuard.allowsActivation(
            beganWhileScrolling: isScrolling,
            currentlyScrolling: isScrolling,
            touchMovement: 0,
            scrollOffsetDrift: 0,
            timeSinceScrollEnded: timeSinceScrollEnded(at: now),
        )
    }
}

private struct ConversationScrollActivityKey: EnvironmentKey {
    static let defaultValue: ConversationScrollActivity? = nil
}

extension EnvironmentValues {
    var conversationScrollActivity: ConversationScrollActivity? {
        get { self[ConversationScrollActivityKey.self] }
        set { self[ConversationScrollActivityKey.self] = newValue }
    }
}

/// A tap on a link is a tap only when the finger and the page both stayed put.
enum LinkTapGuard {
    static let maxTapMovement: CGFloat = 8
    static let maxScrollDrift: CGFloat = 2
    static let scrollCooldown: TimeInterval = 0.18

    static func allowsActivation(
        beganWhileScrolling: Bool,
        currentlyScrolling: Bool,
        touchMovement: CGFloat,
        scrollOffsetDrift: CGFloat,
        timeSinceScrollEnded: TimeInterval?,
    ) -> Bool {
        if beganWhileScrolling || currentlyScrolling { return false }
        if touchMovement > maxTapMovement { return false }
        if scrollOffsetDrift > maxScrollDrift { return false }
        if let timeSinceScrollEnded, timeSinceScrollEnded < scrollCooldown { return false }
        return true
    }
}

/// The conversation's text view: selectable, but it does not scroll itself.
///
/// Link activation is refused while the enclosing conversation is dragging,
/// coasting, or still inside the short cooldown after a scroll. A finger that
/// moved, or a page that drifted, is a scroll, not a tap.
@MainActor
final class PassiveSelectableTextView: UITextView {
    weak var scrollActivity: ConversationScrollActivity?
    private var touchBeganWindowPoint: CGPoint?
    private var touchMovement: CGFloat = 0
    private var touchBeganScrollOffset: CGPoint?
    private var touchBeganWhileScrolling = false
    private var touchBeganTimeSinceScrollEnd: TimeInterval?

    /// The first scroll view above this one. This view is itself a scroll view
    /// with scrolling turned off, so the walk starts at the superview.
    private var enclosingScrollView: UIScrollView? {
        var view = superview
        while let current = view {
            if let scroll = current as? UIScrollView { return scroll }
            view = current.superview
        }
        return nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first {
            touchBeganWindowPoint = touch.location(in: nil)
            touchMovement = 0
            touchBeganScrollOffset = enclosingScrollView?.contentOffset
            let scroll = enclosingScrollView
            touchBeganWhileScrolling = (scrollActivity?.isScrolling == true)
                || (scroll?.isDragging == true)
                || (scroll?.isDecelerating == true)
            touchBeganTimeSinceScrollEnd = scrollActivity?.timeSinceScrollEnded()
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first, let began = touchBeganWindowPoint {
            let point = touch.location(in: nil)
            touchMovement = max(touchMovement, hypot(point.x - began.x, point.y - began.y))
        }
        super.touchesMoved(touches, with: event)
    }

    var allowsLinkActivation: Bool {
        let scroll = enclosingScrollView
        let currentlyScrolling = (scrollActivity?.isScrolling == true)
            || (scroll?.isDragging == true)
            || (scroll?.isDecelerating == true)
        let drift: CGFloat
        if let began = touchBeganScrollOffset, let offset = scroll?.contentOffset {
            drift = hypot(offset.x - began.x, offset.y - began.y)
        } else {
            drift = 0
        }
        return LinkTapGuard.allowsActivation(
            beganWhileScrolling: touchBeganWhileScrolling,
            currentlyScrolling: currentlyScrolling,
            touchMovement: touchMovement,
            scrollOffsetDrift: drift,
            timeSinceScrollEnded: Self.earliest(touchBeganTimeSinceScrollEnd, scrollActivity?.timeSinceScrollEnded()),
        )
    }

    private static func earliest(_ first: TimeInterval?, _ second: TimeInterval?) -> TimeInterval? {
        switch (first, second) {
        case let (a?, b?): min(a, b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
    }
}

struct SelectableTextView: UIViewRepresentable {
    let text: String
    /// Parse inline Markdown (paragraphs, headings, list items, quotes) or draw
    /// the string verbatim (plain answers and wrapped code blocks).
    var markdown: Bool = true
    /// A base font without reading-scale applied; `nil` means Dynamic Type body.
    var font: UIFont? = nil
    /// The reading-size multiplier from Settings.
    var readingScale: CGFloat = 1
    /// Paragraph line spacing, in points.
    var lineSpacing: CGFloat = 0
    /// Quotes use the secondary label colour instead of the primary one.
    var secondary: Bool = false
    /// Dark mode underlines previewable file links.
    var underlinePreviewLinks: Bool = false
    /// What VoiceOver should read, when it differs from the visible text.
    var accessibilityLabelText: String? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openDeliveredFile) private var openDeliveredFile
    @Environment(\.conversationScrollActivity) private var scrollActivity

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PassiveSelectableTextView {
        let view = PassiveSelectableTextView()
        view.scrollActivity = scrollActivity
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
        view.adjustsFontForContentSizeCategory = true
        view.isFindInteractionEnabled = false
        view.linkTextAttributes = [.foregroundColor: Theme.accentUI]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: PassiveSelectableTextView, context: Context) {
        uiView.scrollActivity = scrollActivity
        context.coordinator.openDeliveredFile = openDeliveredFile
        let resolvedFont = resolvedFont
        let fingerprint = RenderFingerprint(
            text: text,
            markdown: markdown,
            fontName: resolvedFont.fontName,
            fontSize: resolvedFont.pointSize,
            fontTraits: resolvedFont.fontDescriptor.symbolicTraits.rawValue,
            lineSpacing: lineSpacing,
            secondary: secondary,
            colorScheme: colorScheme,
            underlinePreviewLinks: underlinePreviewLinks,
        )
        uiView.accessibilityLabel = accessibilityLabelText
        guard context.coordinator.lastFingerprint != fingerprint else { return }
        context.coordinator.lastFingerprint = fingerprint
        uiView.attributedText = Self.buildAttributedString(
            text: text,
            markdown: markdown,
            font: resolvedFont,
            lineSpacing: lineSpacing,
            secondary: secondary,
            underlinePreviewLinks: underlinePreviewLinks,
        )
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: PassiveSelectableTextView,
        context: Context,
    ) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let measured = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude),
        )
        return CGSize(width: width, height: ceil(measured.height))
    }

    private var resolvedFont: UIFont {
        let base = font ?? UIFont.preferredFont(forTextStyle: .body)
        guard readingScale != 1 else { return base }
        return base.withSize(base.pointSize * readingScale)
    }

    /// Builds an `NSAttributedString` that preserves inline Markdown traits
    /// (bold, italic, inline code, strikethrough, and links) for `UITextView`.
    static func buildAttributedString(
        text: String,
        markdown: Bool,
        font: UIFont,
        lineSpacing: CGFloat,
        secondary: Bool,
        underlinePreviewLinks: Bool,
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        let foreground: UIColor = secondary ? .secondaryLabel : .label

        if markdown,
           let attributed = InlineMarkdownText.attributedString(
               for: text,
               underlinePreviewLinks: underlinePreviewLinks,
           ) {
            let built = NSMutableAttributedString()
            for run in attributed.runs {
                let fragment = String(attributed[run.range].characters)
                guard !fragment.isEmpty else { continue }
                let intent = run.inlinePresentationIntent ?? []
                let runFont = styledFont(base: font, intent: intent)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: runFont,
                    .paragraphStyle: paragraph,
                ]
                if intent.contains(.code) {
                    attrs[.backgroundColor] = UIColor.quaternarySystemFill
                }
                if intent.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                if let link = run.link {
                    attrs[.link] = link
                    if run.underlineStyle == .single {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                } else {
                    attrs[.foregroundColor] = foreground
                }
                built.append(NSAttributedString(string: fragment, attributes: attrs))
            }
            return built
        }

        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .paragraphStyle: paragraph,
                .foregroundColor: foreground,
            ],
        )
    }

    private static func styledFont(base: UIFont, intent: InlinePresentationIntent) -> UIFont {
        if intent.contains(.code) {
            return UIFont.monospacedSystemFont(ofSize: base.pointSize * 0.92, weight: .regular)
        }
        var traits = base.fontDescriptor.symbolicTraits
        if intent.contains(.stronglyEmphasized) {
            traits.insert(.traitBold)
        }
        if intent.contains(.emphasized) {
            traits.insert(.traitItalic)
        }
        guard traits != base.fontDescriptor.symbolicTraits,
              let descriptor = base.fontDescriptor.withSymbolicTraits(traits) else {
            return base
        }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    struct RenderFingerprint: Equatable {
        let text: String
        let markdown: Bool
        let fontName: String
        let fontSize: CGFloat
        let fontTraits: UInt32
        let lineSpacing: CGFloat
        let secondary: Bool
        let colorScheme: ColorScheme
        let underlinePreviewLinks: Bool
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var lastFingerprint: RenderFingerprint?
        var openDeliveredFile: (@MainActor (String) -> Void)?

        /// A link's primary action. The handler runs later, on the tap, and
        /// never opens a file while this method itself is only being asked
        /// what the action should be.
        func primaryAction(
            for url: URL,
            in textView: UITextView,
            defaultAction: UIAction,
        ) -> UIAction? {
            if let path = LocalFileLink.path(in: url),
               PreviewKind(fileName: path).isPreviewable,
               openDeliveredFile != nil {
                return UIAction { [weak self, weak textView] _ in
                    // UIKit performs the action on the main thread. The handler
                    // is a preconcurrency block, so isolation is assumed rather
                    // than hopped — a hop would open the file a turn too late.
                    MainActor.assumeIsolated {
                        guard let self, let textView, self.allowsActivation(in: textView) else { return }
                        self.openDeliveredFile?(path)
                    }
                }
            }
            if url.scheme == nil || url.scheme?.lowercased() == "file" || LocalFileLink.path(in: url) != nil {
                return nil
            }
            return UIAction { [weak self, weak textView] _ in
                MainActor.assumeIsolated {
                    guard let self, let textView, self.allowsActivation(in: textView) else { return }
                    UIApplication.shared.open(url)
                }
            }
        }

        /// The floating menu for a link. Previewable files have none: the tap
        /// opens them. Anything else keeps the system menu, unless the page is
        /// still moving.
        func menuConfiguration(
            for url: URL,
            in textView: UITextView,
            defaultMenu: UIMenu,
        ) -> UITextItem.MenuConfiguration? {
            if let path = LocalFileLink.path(in: url),
               PreviewKind(fileName: path).isPreviewable,
               openDeliveredFile != nil {
                return nil
            }
            guard allowsActivation(in: textView) else { return nil }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }

        func allowsActivation(in textView: UITextView) -> Bool {
            guard let passive = textView as? PassiveSelectableTextView else { return true }
            return passive.allowsLinkActivation
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction,
        ) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            return primaryAction(for: url, in: textView, defaultAction: defaultAction)
        }

        func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu,
        ) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }
            return menuConfiguration(for: url, in: textView, defaultMenu: defaultMenu)
        }
    }
}
