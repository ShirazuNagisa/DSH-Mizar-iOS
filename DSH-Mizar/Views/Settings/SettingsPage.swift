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
//  Settings always uses the Apple Design presentation: the system's own title
//  colour, a plain Done button, secondary section headers, and primary row
//  labels. The interface-style choice only applies to the conversation view
//  and the left sidebar.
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
                            .accessibilityIdentifier("settings.done")
                    }
                }
            }
    }
}

// MARK: - Rows

/// A settings section header.
///
/// The system's secondary header colour; Settings never dyes its headers.
struct SettingsSectionHeader: View {
    private let title: LocalizedStringKey

    /// - Parameter title: the section's name.
    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .foregroundStyle(.secondary)
    }
}

/// A settings row's label.
///
/// Settings draws the title alone, in the primary label colour: the system
/// Settings row does not carry a tinted symbol. The symbol stays in the call
/// so the source contracts keep their shape.
struct SettingsRowLabel: View {
    private let title: LocalizedStringKey
    private let systemImage: String

    /// - Parameters:
    ///   - title: what the row is called.
    ///   - systemImage: its symbol, drawn in Classic.
    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Text(title)
            .foregroundStyle(.primary)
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

/// A settings page footer. Settings always shows the concise Apple Design
/// sentence; `classic` remains in the initializer so existing call sites and
/// source contracts stay valid.
struct SettingsFootnote: View {
    var apple: LocalizedStringKey
    var classic: String = ""

    var body: some View {
        Text(apple)
    }
}

/// Kept for source compatibility; Settings leaves the system button alone.
struct SettingsAccentTint: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        content
    }
}

extension View {
    /// Apply the classic settings accent when `enabled` is true.
    func settingsAccentTint(enabled: Bool) -> some View {
        modifier(SettingsAccentTint(enabled: enabled))
    }

    /// The converged iOS 26 settings list: inset grouped, narrower 20pt
    /// horizontal content margin, and breathing room between sections. Settings
    /// always calls this with `true`.
    @ViewBuilder
    func appleSettingsListStyle(enabled: Bool) -> some View {
        if enabled {
            listStyle(.insetGrouped)
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .listSectionSpacing(18)
        } else {
            self
        }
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
