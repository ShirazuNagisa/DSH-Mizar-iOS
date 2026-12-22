//
//  SessionInfoPanel.swift
//  DSH-Mizar
//
//  The drawer's information page: identity, context and usage, open and
//  scrolling as one column. The figures come from `SessionInfoSnapshot`.
//  Nothing here asks the computer for another frame.
//

import MizarKit
import SwiftUI
import UIKit

struct SessionInfoPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(TurnIndex.self) private var index

    var body: some View {
        Group {
            if let snapshot {
                SessionInfoContentView(
                    snapshot: snapshot,
                    hostName: model.host?.displayName,
                    engine: resolvedEngine(for: snapshot.identity.sessionId),
                    provenance: model.narrativeProvenance(for: snapshot.identity.sessionId),
                    cwd: directoryPath(for: snapshot.identity.sessionId),
                )
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("sessionInfo.page")
    }

    private var snapshot: SessionInfoSnapshot? {
        guard let sessionId = model.selectedSessionId,
              let hostId = model.host?.hostId else { return nil }
        let identity = SessionInfoIdentity(hostId: hostId, sessionId: sessionId)
        guard identity.isValid else { return nil }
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

    private func directoryPath(for sessionId: String) -> String? {
        model.sessions.first { $0.sessionId == sessionId }?.cwd
    }

    private func resolvedEngine(for sessionId: String) -> AgentEngine {
        let fallback = model.agentTarget?.engine
            ?? model.host?.engine.flatMap(AgentEngine.init(rawValue:))
            ?? .dsh
        return HomeSessionMark.engine(sessionId: sessionId, fallback: fallback)
    }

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
        .padding(.top, SessionSidePlane.FloatingTab.pageChromeTop)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier("sessionInfo.empty")
    }
}

/// The three cards, drawn from values a test can supply without a host.
struct SessionInfoContentView: View {
    let snapshot: SessionInfoSnapshot
    var hostName: String?
    var engine: AgentEngine
    var provenance: DelegationProvenance?
    var cwd: String?
    /// Air the floating segmented control occupies above this page. The scroll
    /// view fills the drawer and keeps this inset in the top safe-area bar, so
    /// the soft edge stays behind the control and the first card stays sharp.
    var topChromeInset: CGFloat = SessionSidePlane.FloatingTab.pageChromeTop

    @State private var copyTick = 0
    @State private var showingCopied = false
    @State private var pulse = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                identityCard
                contextCard
                usageCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        .safeAreaBar(edge: .top, spacing: 0) {
            Text(verbatim: " ")
                .font(.system(size: 1))
                .frame(maxWidth: .infinity)
                .frame(height: topChromeInset)
                .blendMode(.destinationOver)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Text(verbatim: " ")
                .font(.system(size: 1))
                .frame(height: 1)
                .blendMode(.destinationOver)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .overlay(alignment: .bottom) {
            if showingCopied {
                Text(String(localized: "Copied", table: SidePlaneTable.name))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidCapsule(interactive: false)
                    .padding(.bottom, 18)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityIdentifier("sessionInfo.copied")
            }
        }
        .animation(.snappy(duration: 0.25), value: showingCopied)
        .mizarFeedback(.success, trigger: copyTick)
        .task(id: showingCopied) {
            guard showingCopied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            showingCopied = false
        }
    }

    // MARK: - Identity

    private var identityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                AgentMark(engine: engine, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.model ?? String(localized: "Unknown", table: SidePlaneTable.name))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(snapshot.sessionTitle ?? String(localized: "Untitled session", table: SidePlaneTable.name))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .onLongPressGesture(minimumDuration: 0.35) {
                            copy(snapshot.sessionTitle)
                        }
                    if snapshot.offline {
                        Text(offlineLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                statusCapsule
            }
            VStack(spacing: 0) {
                copyRow(
                    title: String(localized: "Directory", table: SidePlaneTable.name),
                    value: snapshot.workspace ?? String(localized: "Unknown", table: SidePlaneTable.name),
                    monospaced: false,
                    identifier: "sessionInfo.copy.directory",
                    copied: cwd ?? snapshot.workspace,
                    hint: String(localized: "Copy directory", table: SidePlaneTable.name),
                )
                if let hostName, !hostName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hairline
                    detailRow(
                        title: String(localized: "Host", table: SidePlaneTable.name),
                        value: hostName,
                        monospaced: false,
                    )
                    .accessibilityIdentifier("sessionInfo.host")
                }
                if let provenance {
                    hairline
                    detailRow(
                        title: String(localized: "Delegated From", table: SidePlaneTable.name),
                        value: delegationLine(provenance),
                        monospaced: false,
                    )
                    .accessibilityIdentifier("sessionInfo.provenance")
                }
                hairline
                copyRow(
                    title: String(localized: "Session ID", table: SidePlaneTable.name),
                    value: snapshot.identity.sessionId,
                    monospaced: true,
                    identifier: "sessionInfo.copy.sessionId",
                    copied: snapshot.identity.sessionId,
                    hint: String(localized: "Copy session identifier", table: SidePlaneTable.name),
                )
            }
        }
        .infoCard(colorScheme: colorScheme)
        .accessibilityIdentifier("sessionInfo.environment")
    }

    private var statusCapsule: some View {
        HStack(spacing: 6) {
            if snapshot.status == .replying, !snapshot.offline {
                Circle()
                    .fill(Theme.running)
                    .frame(width: 7, height: 7)
                    .opacity(pulse ? 1 : 0.4)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                            pulse = true
                        }
                    }
                    .accessibilityHidden(true)
            }
            Text(statusWord)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(statusInk)
        .background(statusFill, in: Capsule())
        .accessibilityIdentifier("sessionInfo.status")
    }

    private var statusWord: String {
        switch snapshot.status {
        case .replying: String(localized: "Replying", table: SidePlaneTable.name)
        case .awaitingApproval: String(localized: "Waiting for approval", table: SidePlaneTable.name)
        case .completed: String(localized: "Completed", table: SidePlaneTable.name)
        case .idle: String(localized: "Idle", table: SidePlaneTable.name)
        case .unknown: String(localized: "Status unknown", table: SidePlaneTable.name)
        }
    }

    private var offlineLine: String {
        String(format: String(localized: "Offline — last: %@", table: SidePlaneTable.name), statusWord)
    }

    private var statusInk: Color {
        if snapshot.offline { return .secondary }
        switch snapshot.status {
        case .replying: return Theme.running
        case .awaitingApproval: return Theme.waiting
        case .completed, .idle, .unknown: return .secondary
        }
    }

    private var statusFill: Color {
        if snapshot.offline { return Color.primary.opacity(0.06) }
        switch snapshot.status {
        case .replying: return Theme.running.opacity(0.14)
        case .awaitingApproval: return Theme.waiting.opacity(0.16)
        case .completed, .idle, .unknown: return Color.primary.opacity(0.06)
        }
    }

    private func delegationLine(_ provenance: DelegationProvenance) -> String {
        let engineName = AgentEngine(rawValue: provenance.callerEngine)?.title ?? provenance.callerEngine
        if provenance.callerHostName.isEmpty { return engineName }
        if engineName.isEmpty { return provenance.callerHostName }
        return "\(provenance.callerHostName) · \(engineName)"
    }

    private func copyRow(
        title: String,
        value: String,
        monospaced: Bool,
        identifier: String,
        copied: String?,
        hint: String,
    ) -> some View {
        detailRow(title: title, value: value, monospaced: monospaced)
            .contentShape(.rect)
            .onTapGesture { copy(copied) }
            .onLongPressGesture(minimumDuration: 0.35) { copy(copied) }
            .accessibilityIdentifier(identifier)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text(hint))
    }

    private func detailRow(title: String, value: String, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .subheadline)
                .foregroundStyle(monospaced ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(monospaced ? .middle : .tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }

    private func copy(_ value: String?) {
        guard let value, !value.isEmpty else { return }
        UIPasteboard.general.string = value
        copyTick += 1
        showingCopied = true
    }

    // MARK: - Context

    private var contextCard: some View {
        let occupancy = snapshot.occupancy
        let composition = snapshot.composition
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "Context", table: SidePlaneTable.name))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if occupancy.used != nil || occupancy.window != nil {
                    Text(usedWindowLabel(occupancy))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            Text(heroPercent(occupancy))
                .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(heroColor(occupancy.percent))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if occupancy.percent == nil {
                Text(String(localized: "Occupancy unknown", table: SidePlaneTable.name))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let composition {
                CompositionBar(composition: composition, occupancy: occupancy)
                legend(composition, percent: occupancy.percent)
                if composition.sampleExceedsOccupancy {
                    Text(String(localized: "Estimated — the sample is larger than the occupancy", table: SidePlaneTable.name))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if occupancy.percent != nil {
                OccupancyFillBar(fraction: fillFraction(occupancy), tint: messageTint(occupancy.percent))
                Text(String(localized: "Composition was not reported.", table: SidePlaneTable.name))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .infoCard(colorScheme: colorScheme)
        .accessibilityIdentifier("sessionInfo.context")
    }

    private func heroPercent(_ occupancy: ContextOccupancy) -> String {
        guard let percent = occupancy.percent else { return "—" }
        return "\(percent)%"
    }

    private func heroColor(_ percent: Int?) -> Color {
        guard let percent else { return .primary }
        if percent >= 90 { return Theme.failed }
        if percent >= 75 { return Theme.waiting }
        return .primary
    }

    private func messageTint(_ percent: Int?) -> Color {
        guard let percent else { return Color.accentColor }
        if percent >= 90 { return Theme.failed }
        if percent >= 75 { return Theme.waiting }
        return Color.accentColor
    }

    private func fillFraction(_ occupancy: ContextOccupancy) -> Double {
        if let fraction = occupancy.usedFraction { return fraction }
        guard let percent = occupancy.percent else { return 0 }
        return min(max(Double(percent) / 100, 0), 1)
    }

    private func usedWindowLabel(_ occupancy: ContextOccupancy) -> String {
        let used = occupancy.used.map { "~" + SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        let window = occupancy.window.map { SessionInfoFormat.compactTokens($0) }
            ?? String(localized: "Unknown", table: SidePlaneTable.name)
        return "\(used) / \(window)"
    }

    @ViewBuilder
    private func legend(_ composition: ContextComposition, percent: Int?) -> some View {
        let kinds = composition.segments.map(\.kind).filter { $0 != .remaining }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(kinds, id: \.rawValue) { kind in
                legendRow(
                    name: CompositionBar.name(of: kind),
                    color: CompositionBar.color(for: kind, percent: percent),
                    tokens: composition.tokens(of: kind).map { SessionInfoFormat.compactTokens($0) } ?? "—",
                    fraction: composition.fraction(of: kind),
                )
            }
            if let remaining = composition.tokens(of: .remaining) {
                legendRow(
                    name: String(localized: "Remaining", table: SidePlaneTable.name),
                    color: CompositionBar.color(for: .remaining, percent: percent),
                    tokens: SessionInfoFormat.compactTokens(remaining),
                    fraction: composition.fraction(of: .remaining),
                )
            }
        }
        .accessibilityIdentifier("sessionInfo.context.legend")
    }

    private func legendRow(name: String, color: Color, tokens: String, fraction: Double) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(name)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(tokens)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(percentText(fraction))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 42, alignment: .trailing)
        }
    }

    private func percentText(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    // MARK: - Usage

    private var usageCard: some View {
        let usage = snapshot.usage
        return VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Usage", table: SidePlaneTable.name))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(usage.total.map { SessionInfoFormat.compactTokens($0) }
                    ?? String(localized: "Unknown", table: SidePlaneTable.name))
                    .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                if let hit = cacheHitPercent(usage) {
                    Text(String(format: String(localized: "Cache Hit %lld%%", table: SidePlaneTable.name), Int64(hit)))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .accessibilityIdentifier("sessionInfo.usage.cacheHit")
                }
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                ],
                spacing: 8,
            ) {
                usageTile("Input", usage.uncachedInput)
                usageTile("Output", usage.output)
                usageTile("Cache read", usage.cacheRead)
                usageTile("Cache write", usage.cacheWrite)
            }
            if usage.inconsistent {
                Text(String(localized: "Total unavailable — the host's figures do not add up.", table: SidePlaneTable.name))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .infoCard(colorScheme: colorScheme)
        .accessibilityIdentifier("sessionInfo.usage")
    }

    /// `cacheRead / (uncachedInput + cacheRead)`, hidden unless the read is real.
    private func cacheHitPercent(_ usage: UsageTotals) -> Int? {
        guard let cacheRead = usage.cacheRead, cacheRead > 0,
              let uncached = usage.uncachedInput else { return nil }
        let denominator = uncached + cacheRead
        guard denominator > 0 else { return nil }
        let percent = Int((Double(cacheRead) / Double(denominator) * 100).rounded())
        guard percent > 0 else { return nil }
        return percent
    }

    private func usageTile(_ key: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(localized: String.LocalizationValue(key), table: SidePlaneTable.name))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value.map { SessionInfoFormat.compactTokens($0) }
                ?? String(localized: "Unknown", table: SidePlaneTable.name))
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            Color(.quaternarySystemFill),
            in: RoundedRectangle(cornerRadius: Theme.concentric(26, inset: 12), style: .continuous),
        )
    }
}

// MARK: - Card surface

private struct InfoCardModifier: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        lineWidth: 0.5,
                    )
            }
            .shadow(
                color: colorScheme == .dark ? .clear : Color.black.opacity(0.04),
                radius: 12,
                y: 4,
            )
    }
}

private extension View {
    func infoCard(colorScheme: ColorScheme) -> some View {
        modifier(InfoCardModifier(colorScheme: colorScheme))
    }
}

// MARK: - Bars

private struct CompositionBar: View {
    let composition: ContextComposition
    let occupancy: ContextOccupancy

    var body: some View {
        GeometryReader { geo in
            let nonZero = composition.segments.filter { $0.fraction > 0 }
            let usableWidth = max(0, geo.size.width - CGFloat(max(0, nonZero.count - 1)) * 1)
            HStack(spacing: 1) {
                ForEach(Array(nonZero.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(Self.color(for: segment.kind, percent: occupancy.percent))
                        .frame(width: max(0, usableWidth * segment.fraction))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
            .clipShape(Capsule())
        }
        .frame(height: 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Context usage", table: SidePlaneTable.name)))
        .accessibilityValue(Text(summary))
        .accessibilityIdentifier("sessionInfo.context.bar")
    }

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

    static func color(for kind: ContextComposition.Kind, percent: Int?) -> Color {
        switch kind {
        case .system: return Color.primary.opacity(0.45)
        case .tools: return Color.indigo
        case .messages:
            if let percent, percent >= 90 { return Theme.failed }
            if let percent, percent >= 75 { return Theme.waiting }
            return Color.accentColor
        case .unclassified: return Color.primary.opacity(0.22)
        case .remaining: return Color.primary.opacity(0.07)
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

private struct OccupancyFillBar: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 12)
        .accessibilityIdentifier("sessionInfo.context.bar")
    }
}
