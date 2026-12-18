//
//  AppearanceSettingsView.swift
//  DSH-Mizar
//
//  How the whole phone looks.
//
//  The choice is drawn the way Settings draws a layout: two pictures, a name,
//  and a check. The picture is the setting. Apple Design is the liquid-glass
//  phone — floating cards, continuous corners. Classic is the directory, the
//  home and the two-storey field from before that pass. A label alone would
//  make them sound like themes, and they are shapes.
//

import MizarKit
import SwiftUI

struct AppearanceSettingsView: View {
    /// The optional environment keeps previews and layout tests that draw the
    /// page on its own working; the app always supplies the live model.
    @Environment(AppModel.self) private var model: AppModel?
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?

    @AppStorage(ComposerStyle.storageKey) private var composerStyle: ComposerStyle = .appleDesign

    private var settings: AppSettings {
        model?.settings ?? AppSettings.shared
    }

    var body: some View {
        SettingsPage(title: "Appearance", onDone: onDone) {
            List {
                Section {
                    SettingsDemoCatalog.appearance(style: composerStyle)
                }
                Section {
                    ComposerStylePicker(selection: $composerStyle)
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                        .listRowSeparator(.hidden)
                } header: {
                    SettingsSectionHeader("Interface style")
                } footer: {
                    SettingsFootnote(
                        apple: "Applies to the conversation view and sidebar.",
                    )
                }
                themeSection
                readingSection
            }
            .appleSettingsListStyle(enabled: true)
        }
    }

    // MARK: - Theme

    private var themeSection: some View {
        Section {
            AppearanceThemePicker(selection: binding(\.appearanceTheme, default: .system))
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            AccentColorPicker(selection: binding(\.accentTint, default: .mizar))
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12))
        } header: {
            SettingsSectionHeader("Theme")
        }
    }

    // MARK: - Reading

    private var readingSection: some View {
        Section {
            Picker(
                "Text size",
                selection: binding(\.readingScale, default: .standard),
            ) {
                ForEach(ReadingTextScale.allCases) { scale in
                    Text(scale.title)
                        .tag(scale)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.appearance.readingScale")

            Toggle(isOn: binding(\.expandThinkingByDefault, default: false)) {
                SettingsRowLabel("Expand thinking by default", systemImage: "brain")
            }
            .accessibilityIdentifier("settings.appearance.expandThinking")

            Toggle(isOn: binding(\.wrapCodeBlocks, default: false)) {
                SettingsRowLabel("Wrap code blocks", systemImage: "text.alignleft")
            }
            .accessibilityIdentifier("settings.appearance.wrapCode")

            Toggle(isOn: binding(\.typewriterStreaming, default: true)) {
                SettingsRowLabel("Streaming typewriter effect", systemImage: "character.cursor.ibeam")
            }
            .accessibilityIdentifier("settings.appearance.typewriter")
        } header: {
            SettingsSectionHeader("Reading")
        } footer: {
            SettingsFootnote(
                apple: "Adjusts message text, code layout, and reply streaming.",
                classic: String(localized: "Adjusts message text, code layout, and reply streaming."),
            )
        }
    }

    private func binding<T: Equatable>(
        _ keyPath: WritableKeyPath<MizarSettings, T>,
        default defaultValue: T,
    ) -> Binding<T> {
        Binding(
            get: { settings.values[keyPath: keyPath] },
            set: { newValue in
                guard settings.values[keyPath: keyPath] != newValue else { return }
                settings.values[keyPath: keyPath] = newValue
            },
        )
    }
}

// MARK: - Theme cards

extension AppearanceTheme {
    var title: LocalizedStringKey {
        switch self {
        case .system: "Auto"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension AccentTint {
    var title: LocalizedStringKey {
        switch self {
        case .mizar: "Mizar"
        case .indigo: "Indigo"
        case .emerald: "Emerald"
        case .coral: "Coral"
        case .graphite: "Graphite"
        }
    }

    var swatchColor: Color {
        color ?? Color.accentColor
    }
}

extension ReadingTextScale {
    var title: LocalizedStringKey {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .comfortable: "Comfortable"
        }
    }
}

/// Three miniature phone cards: Auto, Light, Dark.
struct AppearanceThemePicker: View {
    @Binding var selection: AppearanceTheme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppearanceTheme.allCases) { theme in
                Button {
                    withMizarAnimation(.mizarSnappy) { selection = theme }
                } label: {
                    VStack(spacing: 6) {
                        AppearanceThemeThumbnail(theme: theme)
                            .frame(height: 40)
                        Text(theme.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Image(systemName: selection == theme ? "checkmark.circle.fill" : "circle")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(
                                selection == theme
                                    ? Color.accentColor
                                    : Color.secondary.opacity(0.35),
                            )
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.primary.opacity(selection == theme ? 0.05 : 0.02)),
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                selection == theme ? Color.accentColor : Color.primary.opacity(0.12),
                                lineWidth: selection == theme ? 1.6 : 0.8,
                            )
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(theme.title))
                .accessibilityAddTraits(selection == theme ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("settings.appearance.theme.\(theme.rawValue)")
            }
        }
        .mizarFeedback(.selection, trigger: selection)
    }
}

private struct AppearanceThemeThumbnail: View {
    let theme: AppearanceTheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(background)
            if theme == .system {
                HStack(spacing: 0) {
                    Color.white
                    Color(red: 0.13, green: 0.14, blue: 0.18)
                }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(symbolColor)
                .shadow(color: Color.black.opacity(theme == .light ? 0.12 : 0.25), radius: 1, y: 0.5)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
        }
        .accessibilityHidden(true)
    }

    private var background: Color {
        switch theme {
        case .system: Color.white
        case .light: Color(red: 0.96, green: 0.97, blue: 0.99)
        case .dark: Color(red: 0.13, green: 0.14, blue: 0.18)
        }
    }

    private var symbol: String {
        switch theme {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }

    private var symbolColor: Color {
        switch theme {
        case .system: .blue
        case .light: .orange
        case .dark: .indigo
        }
    }
}

/// Five circular accent swatches with an animated selection ring.
struct AccentColorPicker: View {
    @Binding var selection: AccentTint

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Accent color")
                .font(.body)
                .foregroundStyle(.primary)
            HStack(spacing: 10) {
                ForEach(AccentTint.allCases) { tint in
                    Button {
                        withMizarAnimation(.mizarSnappy) { selection = tint }
                    } label: {
                        Circle()
                            .fill(tint.swatchColor)
                            .frame(width: 26, height: 26)
                            .overlay {
                                if selection == tint {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(tint == .mizar ? Theme.onAccent : Color.white)
                                }
                            }
                            .padding(4)
                            .overlay {
                                Circle()
                                    .strokeBorder(
                                        tint.swatchColor.opacity(selection == tint ? 0.95 : 0),
                                        lineWidth: 2,
                                    )
                            }
                            .frame(width: 36, height: 36)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(tint.title))
                    .accessibilityAddTraits(selection == tint ? [.isButton, .isSelected] : .isButton)
                    .accessibilityIdentifier("settings.appearance.accent.\(tint.rawValue)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .mizarFeedback(.selection, trigger: selection)
    }
}

/// The two interface pictures, side by side.
struct ComposerStylePicker: View {
    @Binding var selection: ComposerStyle

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(ComposerStyle.allCases) { style in
                Button {
                    withMizarAnimation(.mizarSnappy) { selection = style }
                } label: {
                    ComposerStyleChoice(style: style, selected: selection == style)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(style.title))
                .accessibilityAddTraits(selection == style ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("settings.appearance.composer.\(style.rawValue)")
            }
        }
        .mizarFeedback(.selection, trigger: selection)
    }
}

extension ComposerStyle {
    /// What the choice is called under its picture.
    var title: LocalizedStringKey {
        switch self {
        case .appleDesign: "Apple Design"
        case .classic: "Classic"
        }
    }
}

/// One picture, its name, and the check.
private struct ComposerStyleChoice: View {
    let style: ComposerStyle
    let selected: Bool

    private let radius: CGFloat = 20
    private let cardInset: CGFloat = 7
    private var thumbnailRadius: CGFloat { radius - cardInset }

    var body: some View {
        VStack(spacing: 8) {
            thumbnail
                .frame(maxWidth: .infinity)
                .frame(height: 112)
                .background(
                    Color.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: thumbnailRadius, style: .continuous),
                )
                .clipShape(RoundedRectangle(cornerRadius: thumbnailRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: thumbnailRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                }
            Text(style.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.38))
                .contentTransition(.symbolEffect(.replace))
        }
        .padding(.top, cardInset)
        .padding(.horizontal, cardInset)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.primary.opacity(selected ? 0.045 : 0.02)),
        )
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    selected ? Color.accentColor : Color.primary.opacity(0.12),
                    lineWidth: selected ? 2 : 1,
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    @ViewBuilder private var thumbnail: some View {
        switch style {
        case .appleDesign: AppleDesignInterfaceDemo()
        case .classic: ClassicInterfaceDemo()
        }
    }
}

#Preview {
    NavigationStack {
        AppearanceSettingsView()
    }
}
