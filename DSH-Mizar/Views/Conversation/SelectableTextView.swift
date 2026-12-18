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

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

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
        view.adjustsFontForContentSizeCategory = true
        view.isFindInteractionEnabled = false
        view.linkTextAttributes = [.foregroundColor: Theme.accentUI]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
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
        uiView: UITextView,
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

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction,
        ) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            if let path = LocalFileLink.path(in: url),
               PreviewKind(fileName: path).isPreviewable,
               let openDeliveredFile {
                openDeliveredFile(path)
                return nil
            }
            if url.scheme == nil || url.scheme?.lowercased() == "file" {
                return nil
            }
            return defaultAction
        }
    }
}
