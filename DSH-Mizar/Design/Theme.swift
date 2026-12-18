//
//  Theme.swift
//  DSH-Mizar
//
//  The few numbers the whole app is drawn with.
//
//  Restraint is the design: one accent, one radius scale, one spacing grid. The
//  accent is the asset catalogue's `AccentColor` -- the deep star-blue in the
//  light appearance, and white itself in the dark one, where the ring is white
//  and a blue accent beside it reads as a second colour the product does not
//  have. `onAccent` is the ink that goes on top, and it inverts with the accent:
//  white on the light appearance's blue, near-black on the dark one's white.
//
//  Every radius here is meant for `style: .continuous`. A circular-arc corner is
//  the one detail that makes a SwiftUI screen look like a web page.
//

import SwiftUI
import UIKit
import MizarKit

enum Theme {
    /// Corner radii, smallest to largest. Nest them concentrically: a surface
    /// inset by `n` inside one of radius `r` takes `concentric(r, inset: n)`.
    enum Radius {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 12
        static let md: CGFloat = 16
        static let lg: CGFloat = 20
        static let xl: CGFloat = 26
        /// A sheet-sized card.
        static let card: CGFloat = 22
        /// The model drawer's panel.
        static let drawer: CGFloat = 32
    }

    /// The radius of a surface nested inside another, so their curves stay
    /// parallel instead of pinching at the corners.
    ///
    /// - Parameters:
    ///   - outer: the containing surface's radius.
    ///   - inset: how far inside it the nested surface sits.
    /// - Returns: the nested radius, never negative.
    static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
        max(0, outer - inset)
    }

    /// The 4-pt grid the apps have always used.
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let huge: CGFloat = 32
    }

    /// The icon's own navy, used where the brand rather than the system is
    /// speaking: the pairing screen and the Live Activity card.
    static let navy = Color(red: 19 / 255, green: 31 / 255, blue: 61 / 255)
    static let navyDeep = Color(red: 8 / 255, green: 13 / 255, blue: 27 / 255)

    /// Ink for text drawn on an accent fill.
    ///
    /// It inverts with the accent: white on the light appearance's deep blue,
    /// near-black on the dark appearance's white. (The bright cyan accent that
    /// briefly replaced the blue needed near-black in both, which is why this
    /// was a single value; the pair moves together now.)
    static let onAccent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 3 / 255, green: 20 / 255, blue: 31 / 255, alpha: 1)
            : .white
    })

    /// The accent as ink, for text and small glyphs.
    ///
    /// In the light appearance this is the asset's own deep blue, which holds
    /// as 11-point text on white (4.9:1) and is the fill's colour too. In the
    /// dark appearance the accent is already white, so the ink is white too.
    /// Fills keep using `Color.accentColor`.
    static let accentText = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .white
            : UIColor(red: 10 / 255, green: 120 / 255, blue: 174 / 255, alpha: 1)
    })

    /// The accent as UIKit, for the composer's pill images.
    ///
    /// An attachment is drawn into a bitmap outside SwiftUI's environment, so it
    /// cannot read `Color.accentColor` for itself. This is the same asset,
    /// resolved against the traits of the field that draws it.
    static let accentUI = UIColor(named: "AccentColor") ?? .systemBlue

    /// ``onAccent`` as UIKit, for the same reason.
    ///
    /// Kept beside the SwiftUI pair rather than derived from it: `UIColor(_:)`
    /// flattens a dynamic `Color` against whatever trait environment happens to
    /// be current, which is exactly the ambiguity a pill drawn for one
    /// appearance and cached for another would trip over.
    static let onAccentUI = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 3 / 255, green: 20 / 255, blue: 31 / 255, alpha: 1)
            : .white
    }

    /// The states the app has always coloured, kept to the system's hues so
    /// they follow the appearance and the accessibility contrast setting.
    static let running = Color.green
    static let waiting = Color.orange
    static let failed = Color.red
    static let question = Color.blue

    /// The sidebar's ground: one step off the conversation's, so the card the
    /// conversation becomes reads as lifted off it.
    static let sidebarBackground = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.082, blue: 0.098, alpha: 1)
            : UIColor(red: 0.953, green: 0.957, blue: 0.969, alpha: 1)
    })

    /// The highlight under the selected row: a sheet of paper on the light
    /// sidebar, a faint lift on the dark one.
    static let selectionFill = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.085)
            : UIColor.white
    })

    /// The conversation's ground.
    static let paneBackground = Color(UIColor.systemBackground)

    /// The dim laid over the screen under a menu or a drawer.
    static let scrim = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0, alpha: 0.45)
            : UIColor(white: 0, alpha: 0.20)
    })
}

// MARK: - Appearance preferences

extension AppearanceTheme {
    /// The SwiftUI colour scheme to force, or `nil` to follow the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    /// The UIKit interface style applied to every window.
    var userInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

extension AccentTint {
    /// The tint as UIKit, or `nil` for `.mizar` so the asset catalogue's own
    /// accent stays what every screen has always used.
    var uiColor: UIColor? {
        switch self {
        case .mizar:
            return nil
        case .indigo:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.56, green: 0.55, blue: 0.98, alpha: 1)
                    : UIColor(red: 0.35, green: 0.34, blue: 0.84, alpha: 1)
            }
        case .emerald:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.28, green: 0.80, blue: 0.63, alpha: 1)
                    : UIColor(red: 0.06, green: 0.55, blue: 0.42, alpha: 1)
            }
        case .coral:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.98, green: 0.53, blue: 0.46, alpha: 1)
                    : UIColor(red: 0.86, green: 0.35, blue: 0.30, alpha: 1)
            }
        case .graphite:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.70, green: 0.73, blue: 0.78, alpha: 1)
                    : UIColor(red: 0.36, green: 0.39, blue: 0.44, alpha: 1)
            }
        }
    }

    /// The tint as SwiftUI, or `nil` for `.mizar` so the default accent
    /// environment stays untouched.
    var color: Color? {
        uiColor.map(Color.init(_:))
    }
}

/// Applies the appearance choices to every UIKit window the app has.
///
/// The shell hosts its surfaces in child `UIHostingController`s and presents
/// sheets from them; a window-level override is what makes those inherit the
/// theme immediately rather than only the root SwiftUI tree.
@MainActor
enum AppearanceSync {
    static func apply(theme: AppearanceTheme, tint: AccentTint) {
        let style = theme.userInterfaceStyle
        let windowTint = tint.uiColor ?? UIColor(named: "AccentColor") ?? .systemBlue
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
                window.tintColor = windowTint
            }
        }
    }
}

/// Applies the chosen accent tint.
///
/// `content.tint(tint.color)` is unconditional on purpose: a conditional
/// branch changes the root view type when the operator toggles between the
/// default accent and a colour, which tears down the mounted Settings sheet
/// and drops the app back on Home. Passing the optional colour through keeps
/// the view identity stable (`nil` restores the asset's own accent).
struct AppearanceTintModifier: ViewModifier {
    let tint: AccentTint

    func body(content: Content) -> some View {
        content.tint(tint.color)
    }
}
