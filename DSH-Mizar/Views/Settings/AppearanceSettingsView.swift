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

import SwiftUI

struct AppearanceSettingsView: View {
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?

    @AppStorage(ComposerStyle.storageKey) private var composerStyle: ComposerStyle = .appleDesign

    var body: some View {
        SettingsPage(title: "Appearance", onDone: onDone) {
            List {
                if composerStyle == .appleDesign {
                    SettingsFeatureHeader(topic: .appearance)
                }
                Section {
                    ComposerStylePicker(selection: $composerStyle)
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                        .listRowSeparator(.hidden)
                } header: {
                    SettingsSectionHeader("Interface style")
                } footer: {
                    Text(
                        "Apple Design is liquid glass for the whole app. Classic restores the sidebar, home, composer, settings and conversation. Changes apply right away. You can switch back to Classic at any time.",
                    )
                }
            }
        }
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

    var body: some View {
        VStack(spacing: 8) {
            thumbnail
                .frame(maxWidth: .infinity)
                .frame(height: 108)
                .background(
                    Color.primary.opacity(0.035),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                )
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
        .padding(.top, 8)
        .padding(.horizontal, 8)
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
        case .appleDesign: AppleDesignThumbnail()
        case .classic: ClassicInterfaceThumbnail()
        }
    }
}

/// The whole Apple Design phone: a floating rail, a glass card, a capsule field.
private struct AppleDesignThumbnail: View {
    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 5) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.blue.opacity(0.22))
                    .frame(width: 22)
                    .overlay {
                        VStack(spacing: 4) {
                            Circle()
                                .fill(Color.white.opacity(0.92))
                                .frame(width: 8, height: 8)
                            Capsule().fill(Color.white.opacity(0.7)).frame(width: 12, height: 3)
                            Capsule().fill(Color.white.opacity(0.45)).frame(width: 12, height: 3)
                        }
                    }
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.65), lineWidth: 0.8)
                    }
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 4) {
                            Capsule().fill(Color.primary.opacity(0.28)).frame(width: 44, height: 5)
                            Capsule().fill(Color.primary.opacity(0.14)).frame(width: 30, height: 4)
                            Capsule().fill(Color.blue.opacity(0.35)).frame(width: 36, height: 10)
                                .padding(.top, 4)
                        }
                        .padding(7)
                    }
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.white.opacity(0.92))
                    .frame(width: 16, height: 16)
                    .overlay {
                        Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        Image(systemName: "plus")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                Capsule()
                    .fill(Color.white.opacity(0.88))
                    .overlay {
                        Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                    }
                    .frame(height: 16)
            }
        }
        .padding(8)
        .background(
            LinearGradient(
                colors: [Color.blue.opacity(0.16), Color.cyan.opacity(0.08)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing,
            ),
        )
        .accessibilityHidden(true)
    }
}

/// The classic phone: a solid brand row, a flat list, and the two-storey field.
private struct ClassicInterfaceThumbnail: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(0.9))
                    .frame(width: 14, height: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Capsule().fill(Color.primary.opacity(0.45)).frame(width: 42, height: 4)
                    Capsule().fill(Color.primary.opacity(0.18)).frame(width: 28, height: 3)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 4) {
                        Circle().fill(Color.accentColor.opacity(0.75)).frame(width: 5, height: 5)
                        Capsule().fill(Color.primary.opacity(0.28)).frame(height: 3)
                    }
                }
            }
            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .overlay(alignment: .topLeading) {
                        Capsule().fill(Color.primary.opacity(0.2)).frame(width: 36, height: 3).padding(5)
                    }
                    .frame(height: 22)
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle().fill(Color.primary.opacity(0.3)).frame(width: 5, height: 5)
                    }
                    Spacer(minLength: 0)
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 10, height: 10)
                        .overlay {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                }
                .padding(.top, 4)
            }
            .padding(5)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(8)
        .accessibilityHidden(true)
    }
}

#Preview {
    NavigationStack {
        AppearanceSettingsView()
    }
}
