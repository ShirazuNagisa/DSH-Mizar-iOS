//
//  LiveActivityPaletteTokens.swift
//  MizarKit
//
//  The Lock Screen card's colours, as values rather than as a view.
//
//  They live here for one reason: a palette that can only be read from inside a
//  WidgetKit view cannot be tested, and the last round of this card was wrong in
//  a way only a pixel test would have caught. As tokens, the light and dark
//  cards' ink, ground and action colours are frozen by a unit test, and the
//  Island's separate palette can be proven *not* to be the light card's.
//
//  Three rules from the approved design, encoded here:
//
//    * **Light card.** White ground, pure-black text, and the product accent
//      (`#0A78AE`, the same value as `Theme.accentText` in the light
//      appearance) for the brand mark, the true session count and a real running
//      clock. Nothing else is coloured -- hierarchy is size, weight and space.
//    * **Dark card.** `#1C1C1E` ground, pure-white text, and action capsules one
//      step lighter (`#3A3A3C`) so the button is a shape rather than a hole.
//    * **The Island is not this card.** The system draws its own black behind
//      the island, so its palette is a separate constant: white ink, no ground
//      of its own. Reusing the light card's white ground there is how an island
//      becomes black on black.
//
//  The alpha of the ground stays 1. Transparency on the Lock Screen comes from
//  the system's own composition of `activityBackgroundTint`, not from a
//  translucent colour.
//

import Foundation

/// One rendered colour, as components in `0...1`.
public struct LiveActivityColorToken: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// From a `#RRGGBB` value, so the comments in this file and the numbers next
    /// to them cannot drift.
    ///
    /// - Parameter hex: six hexadecimal digits, optionally prefixed with `#`.
    /// - Returns: the token.
    public init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(digits, radix: 16) ?? 0
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
        )
    }

    /// The colour as a six-digit hex value, for tests and logs.
    public var hex: String {
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

/// The Lock Screen card's palette for one appearance.
public struct LiveActivityPaletteTokens: Equatable, Sendable {
    /// The card's ground, handed to `.activityBackgroundTint`.
    public let background: LiveActivityColorToken
    /// Ordinary text: the title, the host, the status, approval and completion
    /// copy, and the small hierarchy labels.
    public let ink: LiveActivityColorToken
    /// The one accent: the brand mark, a true session count, a real clock.
    public let accent: LiveActivityColorToken
    /// The action capsule's fill.
    public let buttonBackground: LiveActivityColorToken
    /// The action capsule's text.
    public let buttonInk: LiveActivityColorToken

    public init(
        background: LiveActivityColorToken,
        ink: LiveActivityColorToken,
        accent: LiveActivityColorToken,
        buttonBackground: LiveActivityColorToken,
        buttonInk: LiveActivityColorToken,
    ) {
        self.background = background
        self.ink = ink
        self.accent = accent
        self.buttonBackground = buttonBackground
        self.buttonInk = buttonInk
    }
}

/// The three palettes the live card can be drawn with.
public enum LiveActivityCardPalette {
    /// The approved light accent, identical to `Theme.accentText`'s light value.
    public static let accentBlue = LiveActivityColorToken(hex: "#0A78AE")

    /// White ground, black ink, blue only where the design says.
    public static let light = LiveActivityPaletteTokens(
        background: LiveActivityColorToken(red: 1, green: 1, blue: 1),
        ink: LiveActivityColorToken(red: 0, green: 0, blue: 0),
        accent: accentBlue,
        buttonBackground: LiveActivityColorToken(hex: "#F2F2F7"),
        buttonInk: LiveActivityColorToken(red: 0, green: 0, blue: 0),
    )

    /// Neutral grey-black ground, white ink, one step lighter actions.
    public static let dark = LiveActivityPaletteTokens(
        background: LiveActivityColorToken(hex: "#1C1C1E"),
        ink: LiveActivityColorToken(red: 1, green: 1, blue: 1),
        accent: LiveActivityColorToken(red: 1, green: 1, blue: 1),
        buttonBackground: LiveActivityColorToken(hex: "#3A3A3C"),
        buttonInk: LiveActivityColorToken(red: 1, green: 1, blue: 1),
    )

    /// The Dynamic Island's palette: the system's black behind it, white ink,
    /// and no ground of the app's own.
    public static let island = LiveActivityPaletteTokens(
        background: LiveActivityColorToken(red: 0, green: 0, blue: 0, alpha: 0),
        ink: LiveActivityColorToken(red: 1, green: 1, blue: 1),
        accent: LiveActivityColorToken(red: 1, green: 1, blue: 1),
        buttonBackground: LiveActivityColorToken(red: 1, green: 1, blue: 1),
        buttonInk: LiveActivityColorToken(red: 0, green: 0, blue: 0),
    )

    /// The Lock Screen card's palette for an appearance.
    /// - Parameter appearance: the appearance the card is drawn in.
    /// - Returns: the tokens.
    public static func lockScreen(_ appearance: LiveActivityAppearance) -> LiveActivityPaletteTokens {
        appearance == .dark ? dark : light
    }
}
