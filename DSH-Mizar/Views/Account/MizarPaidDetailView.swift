//
//  MizarPaidDetailView.swift
//  DSH-Mizar
//
//  What the paid plan actually buys, in the operator's own words.
//
//  Pushed from the account screen's subscription section -- the row that used to
//  carry the price and now says 详情. The price itself stays on the purchase row
//  below it, where it comes from StoreKit and is localised by Apple; this page is
//  the comparison and the sentence that says what the money is for.
//
//  The copy is deliberately blunt about the money: it is a cost-sharing plan, not
//  a product with a margin, and saying so is the honest thing to put next to a
//  purchase button.
//

import SwiftUI
import UIKit

struct MizarPaidDetailView: View {
    /// The concise open-source and cost-sharing note, verbatim.
    static let copy = String(
        localized: "Payment only covers official high-bandwidth server costs. DSH-Mizar is open source and free, with no paid limits on self-hosted servers.",
    )

    private let freeFeatures: [LocalizedStringKey] = [
        "Open source & free",
        "Free official relay",
        "Core chat & approvals",
        "Unlimited self-hosting",
    ]

    private let paidFeatures: [LocalizedStringKey] = [
        "High-bandwidth relay",
        "Live execution streaming",
        "Image & file attachments",
        "Priority relay throughput",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                comparisonCard
                Text(Self.copy)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("account.subscription.detail.text")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(Text("Mizar Paid"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var comparisonCard: some View {
        HStack(alignment: .top, spacing: 0) {
            featureColumn(
                title: "Free",
                pill: nil,
                features: freeFeatures,
                accent: false,
            )
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 0.5)
            featureColumn(
                title: "Mizar Paid",
                pill: "Paid",
                features: paidFeatures,
                accent: true,
            )
        }
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous),
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
    }

    private func featureColumn(
        title: LocalizedStringKey,
        pill: LocalizedStringKey?,
        features: [LocalizedStringKey],
        accent: Bool,
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let pill {
                    Text(pill)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        .lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(features.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(accent ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        Text(features[index])
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    NavigationStack {
        MizarPaidDetailView()
    }
}
