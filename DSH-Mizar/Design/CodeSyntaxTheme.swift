//
//  CodeSyntaxTheme.swift
//  DSH-Mizar
//
//  The palette a highlighted source file is drawn with.
//
//  Light is the Xcode Default palette: magenta keywords, crimson strings,
//  royal-blue numbers. Dark is the same roles in the softer tones Developer
//  Documentation uses, so a file opened at night does not glow. Diff lines
//  reuse the app's own running green and failed red rather than inventing a
//  third pair of status colours.
//
//  Spans come from `CodeSyntaxHighlighter` as UTF-16 offsets. Each one is
//  bounds-checked before it becomes an `NSRange`, so an emoji inside a string
//  cannot paint the next token.
//

import MizarKit
import SwiftUI
import UIKit

enum CodeSyntaxTheme {
    /// A source page: monospaced, with the base ink on everything a span does
    /// not cover, then one colour per span.
    ///
    /// - Parameters:
    ///   - source: the exact characters to draw. The result's string is this.
    ///   - language: which grammar coloured `source`.
    ///   - font: the face, already scaled for the reader's text size.
    ///   - lineSpacing: extra points between lines. The preview uses 3.5.
    /// - Returns: the styled text. An out-of-range span is skipped, not clamped
    ///   into a neighbouring token.
    static func attributedNSString(
        for source: String,
        language: CodeSyntaxLanguage,
        font: UIFont,
        lineSpacing: CGFloat = 3.5,
    ) -> NSAttributedString {
        attributedNSString(
            for: source,
            tokens: CodeSyntaxHighlighter.tokenize(source, language: language),
            font: font,
            lineSpacing: lineSpacing,
        )
    }

    /// The same builder with spans the caller already computed off the main actor.
    static func attributedNSString(
        for source: String,
        tokens: [CodeTokenSpan],
        font: UIFont,
        lineSpacing: CGFloat = 3.5,
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        let styled = NSMutableAttributedString(
            string: source,
            attributes: [
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph,
            ],
        )
        let limit = styled.length
        for token in tokens {
            let range = NSRange(location: token.utf16Location, length: token.utf16Length)
            guard range.location >= 0, range.length > 0, range.location <= limit, range.length <= limit - range.location else {
                continue
            }
            styled.addAttribute(.foregroundColor, value: uiColor(for: token.kind), range: range)
        }
        return styled
    }

    /// A conversation code block. SwiftUI `Text` takes an `AttributedString`,
    /// and the colours are resolved for the scheme the block is drawing in.
    static func attributedString(
        for source: String,
        language: CodeSyntaxLanguage,
        font: Font,
        colorScheme: ColorScheme,
    ) -> AttributedString {
        var attributed = AttributedString(source)
        attributed.font = font
        attributed.foregroundColor = .primary
        let ns = source as NSString
        for token in CodeSyntaxHighlighter.tokenize(source, language: language) {
            let range = NSRange(location: token.utf16Location, length: token.utf16Length)
            guard range.location >= 0,
                  range.length > 0,
                  range.location <= ns.length,
                  range.length <= ns.length - range.location,
                  let stringRange = Range(range, in: source),
                  let start = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let end = AttributedString.Index(stringRange.upperBound, within: attributed)
            else { continue }
            attributed[start..<end].foregroundColor = color(for: token.kind, colorScheme: colorScheme)
        }
        return attributed
    }

    /// The UIKit colour, dynamic, so a highlighted `UITextView` follows appearance.
    static func uiColor(for kind: CodeTokenKind) -> UIColor {
        UIColor { traits in
            swatch(kind, dark: traits.userInterfaceStyle == .dark)
        }
    }

    /// The SwiftUI colour for one scheme. Resolved up front: an `AttributedString`
    /// keeps the colour it was given, and the block rebuilds when the scheme changes.
    static func color(for kind: CodeTokenKind, colorScheme: ColorScheme) -> Color {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        return Color(uiColor: uiColor(for: kind).resolvedColor(with: traits))
    }

    /// One role, one appearance.
    ///
    /// Dark diff rows use the system green and red, which are `Theme.running`
    /// and `Theme.failed`. Light uses the same hues a step darker so they stay
    /// readable on white.
    private static func swatch(_ kind: CodeTokenKind, dark: Bool) -> UIColor {
        switch kind {
        case .keyword:
            return dark ? hex(0xFF7AB2) : hex(0x9B2393)
        case .type:
            return dark ? hex(0x6BDFFF) : hex(0x3900A0)
        case .string:
            return dark ? hex(0xFF8170) : hex(0xC41A16)
        case .comment:
            return dark ? hex(0x7F8C98) : hex(0x5D6C79)
        case .number:
            return dark ? hex(0xD9C97C) : hex(0x1C00CF)
        case .attribute:
            return dark ? hex(0xFFA14F) : hex(0x643820)
        case .function:
            return dark ? hex(0xB281EB) : hex(0x326D74)
        case .property:
            return dark ? hex(0x67B7A4) : hex(0x2E5D63)
        case .tag:
            return dark ? hex(0x5DD8FF) : hex(0x1B4F9C)
        case .diffAddition:
            return dark ? .systemGreen : hex(0x1B7F37)
        case .diffDeletion:
            return dark ? .systemRed : hex(0xC41A16)
        case .diffHunk:
            return dark ? hex(0x7DB6FF) : hex(0x1B4F9C)
        }
    }

    private static func hex(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1,
        )
    }
}
