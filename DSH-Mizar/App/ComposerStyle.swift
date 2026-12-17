//
//  ComposerStyle.swift
//  DSH-Mizar
//
//  Which interface the phone draws.
//
//  The name stayed `ComposerStyle` when the choice grew from the field to the
//  whole app: Wave 1 and Wave 2 already store it under `mizar.composerStyle`,
//  and every `@AppStorage(ComposerStyle.storageKey)` keeps compiling against
//  the same cases. Apple Design is the default — liquid glass for the
//  sidebar, home, composer, settings and conversation. Classic is the look
//  the app shipped before that change. A write on the Appearance shelf is
//  the next draw; nothing here relaunches the app.
//

import Foundation

/// The whole app's interface style.
///
/// `AppDesignStyle` is the same type. Call sites that already say
/// `ComposerStyle` — the composer, the tests, the stored raw values — stay
/// valid.
enum ComposerStyle: String, CaseIterable, Identifiable, Sendable {
    /// Liquid glass and the native iOS 26 layout. What a fresh install draws.
    case appleDesign = "appleDesign"
    /// The sidebar, home, composer, settings and conversation from before
    /// the Apple Design pass.
    case classic = "classic"

    /// `UserDefaults` key. `@AppStorage(ComposerStyle.storageKey)` reads it.
    ///
    /// The key is the Wave 1 name on purpose. Renaming it would orphan every
    /// phone that already chose Classic, and the composer tests that pin it.
    static let storageKey = "mizar.composerStyle"

    var id: String { rawValue }

    /// The stored style.
    ///
    /// An absent key and a value this build does not know are both Apple
    /// Design. A bad write must not come up as Classic.
    static func resolved(in defaults: UserDefaults = .standard) -> ComposerStyle {
        guard let raw = defaults.string(forKey: storageKey) else { return .appleDesign }
        return ComposerStyle(rawValue: raw) ?? .appleDesign
    }
}

/// The app-wide name for ``ComposerStyle``.
///
/// Same cases, same `storageKey`, same raw values. Exists so a settings or
/// shell call site can say what it means without a second stored preference.
typealias AppDesignStyle = ComposerStyle
