//
//  SettingsPage.swift
//  DSH-Mizar
//
//  The furniture every settings topic page is drawn with.
//
//  The settings screen is a directory: one row per shelf, and a page behind
//  each row. What those pages share is not their content but their edges --
//  the title in the navigation bar, the sheet's Done button, and the two row
//  idioms (`SettingsSectionHeader`, `SettingsRowLabel`). They live here so
//  the pages cannot drift into different versions of the same screen.
//
//  Apple Design uses the system's own title colour, a plain Done button, and
//  secondary section headers. Classic keeps the accent column the directory
//  shipped with. Both read `ComposerStyle.storageKey`, so the Appearance
//  shelf changes this chrome on the next draw.
//

import SwiftUI

// MARK: - Page

/// One topic page: the content, its title, and the way out of the sheet.
///
/// The Done button is repeated at every level rather than left on the root,
/// because a `NavigationStack` does not carry the root's toolbar items into a
/// pushed destination: without this, closing the settings from a topic page
/// costs a tap back first, and on the account page that omission was already
/// enough of a problem to give it its own copy.
struct SettingsPage<Content: View>: View {
    /// What the page is, in the navigation bar.
    let title: LocalizedStringKey
    /// Closes the sheet this page was pushed in. `nil` when the stack is
    /// presented by something that owns its own dismissal.
    var onDone: (() -> Void)?
    private let content: Content

    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign

    /// - Parameters:
    ///   - title: the navigation bar's title.
    ///   - onDone: closes the settings sheet.
    ///   - content: the page's list.
    init(
        title: LocalizedStringKey,
        onDone: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content,
    ) {
        self.title = title
        self.onDone = onDone
        self.content = content()
    }

    var body: some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone)
                            .settingsAccentTint(enabled: designStyle == .classic)
                            .accessibilityIdentifier("settings.done")
                    }
                }
            }
    }
}

// MARK: - Rows

/// A settings section header.
///
/// Classic keeps the readable cut of the icon's cyan. Apple Design uses the
/// system's secondary header colour: the cyan was a brand column, and a
/// native Settings page does not dye its headers.
struct SettingsSectionHeader: View {
    private let title: LocalizedStringKey
    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign

    /// - Parameter title: the section's name.
    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .foregroundStyle(designStyle == .appleDesign ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.accentText))
    }
}

/// A settings row's label.
///
/// Classic draws the symbol and the title in the same accent as the
/// directory. Apple Design draws the title alone, in the primary label
/// colour: a toggle that also carries a tinted symbol is the noise the
/// native page does not have. The symbol stays in the call so the classic
/// row and the source contracts keep their shape.
struct SettingsRowLabel: View {
    private let title: LocalizedStringKey
    private let systemImage: String
    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign

    /// - Parameters:
    ///   - title: what the row is called.
    ///   - systemImage: its symbol, drawn in Classic.
    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        if designStyle == .appleDesign {
            Text(title)
                .foregroundStyle(.primary)
        } else {
            Label(title, systemImage: systemImage)
                .foregroundStyle(Theme.accentText)
        }
    }
}

// MARK: - Apple Design chrome

/// A continuous-corner badge of the kind the system Settings list uses.
///
/// Directory rows are 29pt with a 7.5pt corner. Feature headers are 52pt
/// with a 13.5pt corner and a soft shadow. The fill is a short top-to-bottom
/// gradient so the mark reads as a tile rather than a flat stamp, and the
/// symbol is white and centred.
struct SettingsIconBadge: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 29

    private var cornerRadius: CGFloat { size >= 52 ? 13.5 : 7.5 }

    private var symbolSize: CGFloat { size >= 52 ? 26 : 14 }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [tint.opacity(0.78), tint],
                    startPoint: .top,
                    endPoint: .bottom,
                ),
            )
            .frame(width: size, height: size)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.28), lineWidth: 0.6)
            }
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolRenderingMode(.monochrome)
            }
            .shadow(
                color: size >= 52 ? tint.opacity(0.30) : .clear,
                radius: size >= 52 ? 10 : 0,
                y: size >= 52 ? 5 : 0,
            )
            .accessibilityHidden(true)
    }
}

/// The centred mark, name and one-line introduction at the top of an Apple
/// Design topic page.
struct SettingsFeatureHeader: View {
    let topic: SettingsTopic

    var body: some View {
        Section {
            VStack(spacing: 10) {
                SettingsIconBadge(systemImage: topic.symbol, tint: topic.badgeTint, size: 52)
                Text(topic.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                Text(topic.featureBlurb)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }
}

/// A footer that keeps the long Classic sentence and shows a short one in
/// Apple Design.
///
/// The classic string is already localized by the caller, so it is drawn
/// verbatim: looking it up again would search for the translation.
struct SettingsFootnote: View {
    @AppStorage(ComposerStyle.storageKey) private var designStyle: ComposerStyle = .appleDesign
    var apple: LocalizedStringKey
    var classic: String

    var body: some View {
        if designStyle == .appleDesign {
            Text(apple)
        } else {
            Text(verbatim: classic)
        }
    }
}

/// Classic dyes a control with `Theme.accentText`. Apple Design leaves the
/// system button alone.
struct SettingsAccentTint: ViewModifier {
    var enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.tint(Theme.accentText)
        } else {
            content
        }
    }
}

extension View {
    /// Apply the classic settings accent when `enabled` is true.
    func settingsAccentTint(enabled: Bool) -> some View {
        modifier(SettingsAccentTint(enabled: enabled))
    }
}

/// Who this phone is talking to, in one line both headers can share.
enum SettingsPairingLine {
    static func text(isLocalAgent: Bool, hostName: String?) -> String {
        if isLocalAgent { return String(localized: "On-Device Agent") }
        if let hostName, !hostName.isEmpty {
            return String(format: String(localized: "Paired with %@"), hostName)
        }
        return String(localized: "No computer paired yet")
    }
}
