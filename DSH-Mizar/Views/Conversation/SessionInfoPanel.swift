//
//  SessionInfoPanel.swift
//  DSH-Mizar
//
//  The drawer's third page: what this phone knows about the conversation in
//  front of it.
//
//  Three cards -- environment, context, usage -- all open by default and each
//  folded on its own. The page is a *projection*: `AppModel.sessionInfo` owns the
//  one stats frame and its identity fence, the model's list rows own the names
//  and the workspace, and everything here only decides how to say them. No
//  request is made from this file, and none of the folding is remembered past the
//  conversation it belongs to.
//
//  The layout follows the delivered reference (11-pt page gutters, 12-pt card
//  spacing, 12-pt inner padding, 12-pt radius) but none of those are constants of
//  the product: a 320-pt phone and AX5 both have to lay these rows out without a
//  clipped figure, so the widths come from the container and the type from the
//  semantic styles.
//

import MizarKit
import SwiftUI

struct SessionInfoPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(TurnIndex.self) private var index
    /// Which cards are open. Owned here and reset when the conversation
    /// changes: another session's fold state left on screen is a claim about
    /// this session that nobody made.
    @State private var expanded: Set<Card> = Set(Card.allCases)
    @State private var expansionIdentity: SessionInfoIdentity?

    /// The three cards, in the order the page draws them.
    private enum Card: String, CaseIterable, Hashable {
        case environment
        case context
        case usage

        var titleKey: String {
            switch self {
            case .environment: "Environment"
            case .context: "Context"
            case .usage: "Usage"
            }
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let snapshot {
                cards(snapshot)
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Below the floating segmented control, in the space the eye reads as
        // this page's own -- the same offset the other two pages use.
        .padding(.top, SessionSidePlane.FloatingTab.pageChromeTop)
        .onChange(of: pageIdentity, initial: true) { _, identity in
            guard identity != expansionIdentity else { return }
            expansionIdentity = identity
            // Default-open on arrival. A conversation nobody has folded
            // anything in shows everything, which is what the reference does.
            expanded = Set(Card.allCases)
        }
        .accessibilityIdentifier("sessionInfo.page")
    }

    private var pageIdentity: SessionInfoIdentity? {
        guard let sessionId = model.selectedSessionId,
              let hostId = model.host?.hostId else { return nil }
        let identity = SessionInfoIdentity(hostId: hostId, sessionId: sessionId)
        return identity.isValid ? identity : nil
    }

    /// What the page draws: the model's names and the centre's frame, resolved
    /// through the shared projection.
    private var snapshot: SessionInfoSnapshot? {
        guard let identity = pageIdentity else { return nil }
        let sessionId = identity.sessionId
        let row = model.sessions.first { $0.sessionId == sessionId }
        let group = model.workspaceGroups.first { group in
            group.sessions.contains { $0.sessionId == sessionId }
        }
        return model.sessionInfo.snapshot(
            hostId: identity.hostId,
            row: row,
            workspaceTitle: group?.title,
            knownTitle: model.titles[sessionId],
            chosenModel: model.chosenModelSelection(for: sessionId)?.model,
            awaitingApproval: model.pending?.approvals.contains { $0.sessionId == sessionId } ?? false,
            lastTurn: index.sessionId == sessionId ? index.turns.last : nil,
            offline: !model.isConnected,
        )
    }

    // MARK: - The cards

    private func cards(_ snapshot: SessionInfoSnapshot) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                card(.environment, snapshot: snapshot) {
                    environmentRows(snapshot)
                }
                card(.context, snapshot: snapshot) {
                    contextBody(snapshot)
                }
                card(.usage, snapshot: snapshot) {
                    usageRows(snapshot)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
    }

    /// One card: a heading, a disclosure button, and its rows.
    ///
    /// The header is the whole row and at least 44 points tall, because a
    /// chevron is a small target and the card's title is the obvious one.
    @ViewBuilder
    private func card(
        _ card: Card,
        snapshot: SessionInfoSnapshot,
        @ViewBuilder content: () -> some View,
    ) -> some View {
        let isOpen = expanded.contains(card)
        VStack(alignment: .leading, spacing: isOpen ? 10 : 0) {
            Button {
                toggle(card)
            } label: {
                HStack(spacing: 8) {
                    Text(String(localized: String.LocalizationValue(card.titleKey), table: SidePlaneTable.name))
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    if card == .context {
                        Text(occupancyLabel(snapshot))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                        .animation(Motion.pick(.mizarSnappy), value: isOpen)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(Text(String(
                localized: String.LocalizationValue(card.titleKey),
                table: SidePlaneTable.name,
            )))
            .accessibilityValue(Text(isOpen
                ? String(localized: "Expanded", table: SidePlaneTable.name)
                : String(localized: "Collapsed", table: SidePlaneTable.name)))
            .accessibilityHint(Text(String(localized: "Shows or hides this card", table: SidePlaneTable.name)))
            .accessibilityIdentifier("sessionInfo.card.\(card.rawValue)")

            if isOpen {
                content()
                    .transition(.opacity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous),
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5),
        )
    }

    private func toggle(_ card: Card) {
        if expanded.contains(card) {
            expanded.remove(card)
        } else {
            expanded.insert(card)
        }
    }

    // MARK: - Environment

    @ViewBuilder
    private func environmentRows(_ snapshot: SessionInfoSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row(String(localized: "Directory", table: SidePlaneTable.name), snapshot.workspace)
            row(String(localized: "Model", table: SidePlaneTable.name), snapshot.model)
            row(
                String(localized: "Session", table: SidePlaneTable.name),
                snapshot.sessionTitle
                    ?? String(localized: "Untitled session", table: SidePlaneTable.name),
            )
            row(String(localized: "Status", table: SidePlaneTable.name), statusText(snapshot))
        }
        .accessibilityIdentifier("sessionInfo.environment")
    }

    /// A label on the left, its value on the right, and a stacked fallback for
    /// the 320-pt phone where two columns cannot both be read.
    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        let shown = value ?? String(localized: "Unknown", table: SidePlaneTable.name)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                valueText(shown)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                valueText(shown)
            }
        }
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .font(.subheadline)
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .truncationMode(.tail)
            // VoiceOver reads the whole value even when the line truncates.
            .accessibilityLabel(Text(value))
    }

    // MARK: - Context

    /// The card's right-hand figure: `42% used`, or that occupancy is unknown.
    private func occupancyLabel(_ snapshot: SessionInfoSnapshot) -> String {
        guard let percent = snapshot.occupancy.percent else {
            return String(localized: "Occupancy unknown", table: SidePlaneTable.name)
        }
        return String(format: String(localized: "%lld%% used", table: SidePlaneTable.name), percent)
    }

    @ViewBuilder
    private func contextBody(_ snapshot: SessionInfoSnapshot) -> some View {
        let occupancy = snapshot.occupancy
        let composition = snapshot.composition
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Spacer(minLength: 0)
                Text(usedWindowLabel(occupancy))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if let composition {
                CompositionBar(composition: composition, occupancy: occupancy)
                legend(composition)
                if composition.sampleExceedsOccupancy {
                    Text(String(localized: "Estimated — the sample is larger than the occupancy", table: SidePlaneTable.name))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(String(localized: "No composition for this session.", table: SidePlaneTable.name))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("sessionInfo.context")
    }

    /// `~365K / 1M`, with either end allowed to be unknown.
    private func usedWindowLabel(_ occupancy: ContextOccupancy) -> String {
        let used = occupancy.used.map { "~" + SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        let window = occupancy.window.map { SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        return "\(used) / \(window)"
    }

    @ViewBuilder
    private func legend(_ composition: ContextComposition) -> some View {
        let kinds = composition.segments
            .map(\.kind)
            .filter { $0 != .remaining }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(kinds, id: \.rawValue) { kind in
                HStack(spacing: 8) {
                    Circle()
                        .fill(CompositionBar.color(for: kind))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(CompositionBar.name(of: kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(composition.tokens(of: kind).map { SessionInfoFormat.compactTokens($0) } ?? "—")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(percentText(composition.fraction(of: kind)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 42, alignment: .trailing)
                }
            }
            if let remaining = occupancyRemaining(composition) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(CompositionBar.color(for: .remaining))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(String(localized: "Remaining", table: SidePlaneTable.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(SessionInfoFormat.compactTokens(remaining))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(percentText(composition.fraction(of: .remaining)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
        .accessibilityIdentifier("sessionInfo.context.legend")
    }

    private func occupancyRemaining(_ composition: ContextComposition) -> Int? {
        composition.tokens(of: .remaining)
    }

    private func percentText(_ fraction: Double) -> String {
        let percent = Int((fraction * 100).rounded())
        return "\(percent)%"
    }

    // MARK: - Usage

    @ViewBuilder
    private func usageRows(_ snapshot: SessionInfoSnapshot) -> some View {
        let usage = snapshot.usage
        VStack(alignment: .leading, spacing: 8) {
            usageRow("Input", usage.uncachedInput)
            usageRow("Output", usage.output)
            usageRow("Cache read", usage.cacheRead)
            usageRow("Cache write", usage.cacheWrite)
            Divider().opacity(0.5)
            usageRow("Total", usage.total)
            if usage.inconsistent {
                Text(String(localized: "Total unavailable — the host's figures do not add up.", table: SidePlaneTable.name))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("sessionInfo.usage")
    }

    @ViewBuilder
    private func usageRow(_ key: String, _ value: Int?) -> some View {
        let label = String(localized: String.LocalizationValue(key), table: SidePlaneTable.name)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(value.map { SessionInfoFormat.compactTokens($0) }
                    ?? String(localized: "Unknown", table: SidePlaneTable.name))
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value.map { SessionInfoFormat.compactTokens($0) }
                    ?? String(localized: "Unknown", table: SidePlaneTable.name))
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Sentences

    private func statusText(_ snapshot: SessionInfoSnapshot) -> String {
        let base: String
        switch snapshot.status {
        case .replying:
            base = String(localized: "Replying", table: SidePlaneTable.name)
        case .awaitingApproval:
            base = String(localized: "Waiting for approval", table: SidePlaneTable.name)
        case .completed:
            base = String(localized: "Completed", table: SidePlaneTable.name)
        case .idle:
            base = String(localized: "Idle", table: SidePlaneTable.name)
        case .unknown:
            base = String(localized: "Status unknown", table: SidePlaneTable.name)
        }
        guard snapshot.offline else { return base }
        // Offline first, because that is the fact that changed; the last known
        // activity follows it, marked as what it is.
        return String(
            format: String(localized: "Offline — last: %@", table: SidePlaneTable.name),
            base,
        )
    }

    // MARK: - Empty

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "info.circle")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(String(localized: "Select a session to see its information.", table: SidePlaneTable.name))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier("sessionInfo.empty")
    }
}

// MARK: - The composition bar

/// The window, as one bar: used composition on the left, the remainder as track.
///
/// Widths come from a geometry reader because the segments are fractions of the
/// container, and the whole point is that the bar spans the window exactly. The
/// bar is `accessibilityElement(children: .ignore)` with one summary value --
/// five colour slivers are not five things to read.
private struct CompositionBar: View {
    let composition: ContextComposition
    let occupancy: ContextOccupancy

    /// A height that reads as a bar at every type size without growing.
    private static let height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(composition.segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(Self.color(for: segment.kind))
                        .frame(width: max(0, geo.size.width * segment.fraction))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .clipShape(Capsule())
        }
        .frame(height: Self.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Context usage", table: SidePlaneTable.name)))
        .accessibilityValue(Text(summary))
        .accessibilityIdentifier("sessionInfo.context.bar")
    }

    /// The one sentence the bar reads out.
    private var summary: String {
        let used = occupancy.used.map { SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        let window = occupancy.window.map { SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        let percent = occupancy.percent.map { "\($0)%" }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        let remaining = occupancy.remaining.map { SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        return String(
            format: String(localized: "Used %@ of %@, %@, remaining %@", table: SidePlaneTable.name),
            used, window, percent, remaining,
        )
    }

    /// The segment colours: the shell's own accents, not five new ones.
    ///
    /// System prompt reads as neutral text, tools take the system's indigo (the
    /// nearest hue the app already draws elsewhere), messages take the accent,
    /// "used but unclassified" is a dimmed ink, and the remainder is the track.
    static func color(for kind: ContextComposition.Kind) -> Color {
        switch kind {
        case .system: Color.primary.opacity(0.45)
        case .tools: Color.indigo
        case .messages: Color.accentColor
        case .unclassified: Color.primary.opacity(0.22)
        case .remaining: Color.primary.opacity(0.07)
        }
    }

    static func name(of kind: ContextComposition.Kind) -> String {
        switch kind {
        case .system: String(localized: "System prompt", table: SidePlaneTable.name)
        case .tools: String(localized: "Tools", table: SidePlaneTable.name)
        case .messages: String(localized: "Messages", table: SidePlaneTable.name)
        case .unclassified: String(localized: "Used but unclassified", table: SidePlaneTable.name)
        case .remaining: String(localized: "Remaining", table: SidePlaneTable.name)
        }
    }
}
