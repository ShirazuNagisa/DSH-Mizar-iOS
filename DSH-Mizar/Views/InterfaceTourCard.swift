//
//  InterfaceTourCard.swift
//  DSH-Mizar
//
//  The readable surface of the interface guide. Its content measures at its
//  natural height and becomes scrollable only when the available placement is
//  shorter.
//

import SwiftUI

struct InterfaceTourCard: View {
    let coordinator: InterfaceTourCoordinator
    @AccessibilityFocusState private var cardFocused: Bool

    private var step: InterfaceTourCoordinator.Step {
        coordinator.step ?? .navigation
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            cardBody
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                cardBody
            }
            .scrollIndicators(.hidden)
        }
        .background(.regularMaterial)
        .glassEffect(
            .regular,
            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous),
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 28, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("interfaceTour.card")
        .accessibilityValue(Text(step.rawValue))
        .accessibilityFocused($cardFocused)
        .animation(Motion.pick(.mizarMorphIn), value: step)
        .onChange(of: step, initial: true) { _, _ in
            Task { @MainActor in
                await Task.yield()
                cardFocused = true
            }
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(chapterLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accentText)
                Spacer(minLength: 8)
                Text(progressLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(coordinator.title(for: step))
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("interfaceTour.title")

            Text(coordinator.message(for: step))
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            buttons
        }
        .padding(18)
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                previousButton
                Spacer(minLength: 4)
                skipButton
                nextButton
            }
            VStack(alignment: .center, spacing: 8) {
                nextButton
                HStack {
                    previousButton
                    Spacer(minLength: 4)
                    skipButton
                }
            }
        }
    }

    private var previousButton: some View {
        Button {
            coordinator.previous()
        } label: {
            Label("Back", systemImage: "chevron.left")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.glass)
        .disabled(coordinator.chapterProgress.current <= 1 && coordinator.chapter == .navigation)
        .accessibilityIdentifier("interfaceTour.previous")
    }

    private var skipButton: some View {
        Button("Skip Tour") {
            coordinator.skipAll()
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("interfaceTour.skip")
    }

    private var nextButton: some View {
        Button {
            coordinator.next()
        } label: {
            HStack(spacing: 6) {
                Text(coordinator.nextTitle)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .accessibilityHidden(true)
            }
            // The card is hosted in UIKit, outside the SwiftUI hierarchy that
            // carries the app's accent, so both the fill and its ink are named
            // here. `Theme.onAccent` inverts with the appearance; leaving the
            // label to the style's default kept one of the two unreadable.
            .font(.headline)
            .foregroundStyle(Theme.onAccent)
            .padding(.vertical, 4)
        }
        .buttonStyle(.glassProminent)
        .tint(Color.accentColor)
        .disabled(!coordinator.canAdvance)
        .opacity(coordinator.canAdvance ? 1 : 0.45)
        .accessibilityIdentifier("interfaceTour.next")
    }

    private var chapterLabel: LocalizedStringKey {
        coordinator.chapter == .navigation
            ? "Navigation · Chapter 1 of 2"
            : "Conversation · Chapter 2 of 2"
    }

    private var progressLabel: String {
        let progress = coordinator.chapterProgress
        return String(
            format: String(localized: "%lld of %lld"),
            progress.current,
            progress.total,
        )
    }
}
