//
//  SidebarSettingsMenu.swift
//  DSH-Mizar
//
//  The settings avatar ring and the compact floating card it morphs into.
//
//  When signed in, the footer button frames the account's avatar inside an
//  ultra-thin Liquid Glass ring (`GlassAvatarLabel`). Tapping it morphs into a
//  two-row Liquid Glass card: the account row (avatar + ID only) above a
//  hairline divider, and a single "Settings" row below.
//

import MizarKit
import SwiftUI
import UIKit

/// An account avatar framed by a thin interactive Liquid Glass ring.
struct GlassAvatarLabel: View {
    let user: AccountUser?
    var image: UIImage? = nil
    var size: CGFloat = 44
    var ringInset: CGFloat = 3

    var body: some View {
        GlassCircleLabel(size: size) {
            AccountAvatarView(
                user: user,
                image: image,
                size: max(0, size - ringInset * 2),
            )
        }
    }
}

/// Inner content of the sidebar settings button without the outer `.glassEffect`,
/// shared with `SidebarMorphOverlay` so collapsed morph targets never double-layer glass.
struct SidebarSettingsLabelContent: View {
    let isLoggedIn: Bool
    let user: AccountUser?
    let image: UIImage?
    var isExpanded: Bool = false
    var size: CGFloat = 44
    var ringInset: CGFloat = 3

    var body: some View {
        Group {
            if isLoggedIn {
                AccountAvatarView(
                    user: user,
                    image: image,
                    size: max(0, size - ringInset * 2),
                )
            } else {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .medium))
                    .rotationEffect(.degrees(isExpanded ? 45 : 0))
                    .animation(Motion.pick(.mizarSnappy), value: isExpanded)
            }
        }
        .frame(width: size, height: size)
        .contentShape(.circle)
    }
}

/// The floating Liquid Glass card opened from the sidebar's settings/avatar button.
struct SidebarSettingsMenu: View {
    @Environment(AppModel.self) private var model
    let onOpenAccount: () -> Void
    let onOpenSettings: () -> Void

    private var accountTitle: String {
        if model.account.isLoggedIn && !model.account.displayName.isEmpty {
            return model.account.displayName
        }
        return String(localized: "Not signed in")
    }

    private static let cardRadius: CGFloat = 28
    private static let cardInset: CGFloat = 6
    private var rowRadius: CGFloat { Theme.concentric(Self.cardRadius, inset: Self.cardInset) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(action: onOpenAccount) {
                HStack(spacing: 12) {
                    AccountAvatarView(
                        user: model.account.user,
                        image: model.account.customAvatar,
                        size: 36,
                    )
                    Text(accountTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
            }
            .buttonStyle(.pressable(scale: 0.98))
            .accessibilityIdentifier("sidebar.settings.account")

            Rectangle()
                .fill(.primary.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 16)

            Button(action: onOpenSettings) {
                HStack(spacing: 12) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                    Text("Settings")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: rowRadius, style: .continuous))
            }
            .buttonStyle(.pressable(scale: 0.98))
            .accessibilityIdentifier("sidebar.settings.open")
        }
        .padding(Self.cardInset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.settings.menu")
    }
}
