//
//  HistoricalSessionNotice.swift
//  DSH-Mizar
//
//  The floating read-only notice on an archived session page. It takes the
//  composer's place while the page is historical: same margins and resting
//  height, but glass instead of an input field. Its corners use the system's
//  concentric rectangle so the bar follows the display's curvature.
//

import SwiftUI

/// The archived-session notice at the foot of a read-only conversation.
struct HistoricalSessionNotice: View {
    /// Keeps the bar on the Apple Design composer's footprint: 12pt beside the
    /// screen and 6pt above the home-indicator safe area.
    static let horizontalMargin = AppleComposerMetrics.horizontalMargin
    static let bottomMargin = AppleComposerMetrics.bottomPadding
    static let minHeight: CGFloat = 48
    /// The bar's corner radius. The concentric shape may grow it for larger
    /// containers, while the minimum keeps all four corners symmetric when the
    /// bar floats above the display's bottom edge.
    static let cornerRadius: CGFloat = minHeight / 2

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "archivebox")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("This session is archived and is now read-only.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: Self.minHeight)
        // Resolve against the display's corners, with the resting radius as a
        // floor so a tall Dynamic Type bar never grows square upper corners.
        .glassEffect(
            .regular,
            in: ConcentricRectangle(
                corners: .concentric(minimum: .fixed(Self.cornerRadius)),
                isUniform: true,
            ),
        )
        // A notice has no control to tap; the conversation underneath it keeps
        // receiving drags through the glass.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("This session is archived and is now read-only."))
        .accessibilityIdentifier("session.historicalStats")
        .padding(.horizontal, Self.horizontalMargin)
        .padding(.bottom, Self.bottomMargin)
    }
}

#Preview("Historical session notice") {
    VStack {
        Spacer()
        HistoricalSessionNotice()
    }
    .frame(width: 390, height: 180)
    .background(.black)
}
