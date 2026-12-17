import SwiftUI
import UIKit
import MizarKit

/// Actions belong to the durable closing response, not the typewriter's visible prefix.
struct TurnResponseToolbar: View {
    let turn: ConversationTurn
    let sessionId: String
    let text: String
    let at: Date

    @Environment(AppModel.self) private var model
    private var design = ConversationDesign()
    /// The resting row is 30pt. Accessibility sizes step to a 44pt target,
    /// which is what the AX5 hit-test requires, and stop there so two actions
    /// plus the tally still fit a 320pt column.
    @ScaledMetric(relativeTo: .body) private var appleSideMetric = ConversationAppleMetrics.toolbarHeight
    @ScaledMetric(relativeTo: .body) private var appleIconMetric = ConversationAppleMetrics.toolbarIcon
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var appleSide: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 44 : appleSideMetric
    }

    private var appleIcon: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 18 : appleIconMetric
    }
    @State private var copied = false
    @State private var branching = false
    @State private var failure: String?

    private var prefix: String { "turn.\(turn.id)" }
    private var unavailableReason: String? {
        guard turn.endSeq != nil, turn.branchUnavailable != nil else {
            return String(localized: "Complete turn metadata is unavailable. Refresh or update the computer plugin.")
        }
        if turn.branchUnavailable == true {
            return String(localized: "This response is followed by tool activity or an error and cannot be branched here.")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: design.isApple ? .trailing : .leading, spacing: 4) {
            if design.isApple {
                appleActions
            } else {
                classicActions
            }
            if let failure {
                Text(failure.isEmpty ? String(localized: "The conversation was not branched. Try again.") : failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("\(prefix).branch.error")
            }
        }
    }

    /// The resting row: 30 points of ink, actions on the left, the tally on the right.
    private var appleActions: some View {
        HStack(alignment: .center, spacing: 2) {
            copyButton(side: appleSide, icon: appleIcon, apple: true)
            if !model.isLocalAgentMode {
                branchButton(side: appleSide, icon: appleIcon, apple: true)
            }
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    usage
                    Text(" · ")
                    clock
                }
                VStack(alignment: .trailing, spacing: 1) {
                    usage
                    clock
                }
            }
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(AppleToolbarButtonStyle(side: appleSide))
        .frame(maxWidth: .infinity, minHeight: appleSide, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(prefix).toolbar")
    }

    /// The row the app shipped with: 44pt targets, metadata on the left.
    private var classicActions: some View {
        HStack(alignment: .center, spacing: 4) {
            copyButton(side: 44, icon: 17, apple: false)
            if !model.isLocalAgentMode {
                branchButton(side: 44, icon: 17, apple: false)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { usage; clock }
                VStack(alignment: .leading, spacing: 2) { usage; clock }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(prefix).toolbar")
    }

    private func copyButton(side: CGFloat, icon: CGFloat, apple: Bool) -> some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
        } label: {
            copyGlyph(icon: icon, apple: apple)
                .frame(width: side, height: side)
                .contentShape(Circle().inset(by: apple ? -7 : 0))
        }
        .accessibilityLabel(copied ? Text("Response copied") : Text("Copy response"))
        .accessibilityIdentifier("\(prefix).copy")
        .mizarFeedback(.selection, trigger: copied) { _, isCopied in apple && isCopied }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    @ViewBuilder
    private func copyGlyph(icon: CGFloat, apple: Bool) -> some View {
        let mark = Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .foregroundStyle(copied && apple ? Theme.running : Color.secondary)
        if apple {
            mark
                .font(.system(size: icon, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
        } else {
            mark
        }
    }

    /// Forking is a host feature the kernel does not implement: it has the
    /// records but not the machinery to branch a session at a turn. Hidden
    /// rather than disabled, like the attachments.
    private func branchButton(side: CGFloat, icon: CGFloat, apple: Bool) -> some View {
        Button {
            guard !branching, let seq = turn.endSeq, unavailableReason == nil else { return }
            branching = true
            failure = nil
            Task { @MainActor in
                defer { branching = false }
                do {
                    try await model.forkSession(sessionId: sessionId, atSeq: seq)
                } catch let error as MizarError {
                    failure = PublicErrorPresenter.message(
                        for: error,
                        preferred: AppModel.displayMessage(for: error),
                        fallback: String(localized: "The conversation was not branched. Try again."),
                        context: .branch,
                    )
                } catch {
                    failure = PublicErrorPresenter.message(
                        for: error,
                        fallback: String(localized: "The conversation was not branched. Try again."),
                        context: .branch,
                    )
                }
            }
        } label: {
            branchGlyph(icon: icon, apple: apple)
                .frame(width: side, height: side)
                .contentShape(Circle().inset(by: apple ? -7 : 0))
        }
        .disabled(branching || unavailableReason != nil)
        .accessibilityLabel(Text("Branch in a new conversation"))
        .accessibilityHint(Text(unavailableReason ?? (branching ? String(localized: "Branching…") : "")))
        .help(unavailableReason ?? String(localized: "Branch in a new conversation"))
        .accessibilityIdentifier("\(prefix).branch")
    }

    @ViewBuilder
    private func branchGlyph(icon: CGFloat, apple: Bool) -> some View {
        let mark = Image(systemName: "arrow.triangle.branch")
            .opacity(branching ? 0.4 : 1)
        if apple {
            mark.font(.system(size: icon, weight: .semibold))
        } else {
            mark
        }
    }

    private var usage: some View {
        Group {
            if let count = turn.tokenUsage?.totalTokens {
                Text("\(Self.compactTokens(count)) tokens")
            } else {
                Text("Token usage unavailable")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .accessibilityIdentifier("\(prefix).usage")
    }

    /// `26.6M tokens`, not `26,600,000 tokens`.
    ///
    /// The footer is read at a glance and the raw figure was the widest thing
    /// on it. One decimal at most: the unit changes at a thousand, and a
    /// trailing `.0` is dropped so a round million reads `26M`, not `26.0M`.
    static func compactTokens(_ count: Int) -> String {
        guard abs(count) >= 1_000 else { return "\(count)" }
        let units: [(value: Double, suffix: String)] = [
            (1_000_000_000_000_000_000, "E"),
            (1_000_000_000_000_000, "P"),
            (1_000_000_000_000, "T"),
            (1_000_000_000, "B"),
            (1_000_000, "M"),
            (1_000, "K"),
        ]
        let unit = units.first { Double(abs(count)) >= $0.value }!
        let scaled = Double(count) / unit.value
        var text = String(format: "%.1f", scaled)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text + unit.suffix
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if at.timeIntervalSince1970.isFinite, at.timeIntervalSince1970 > 0 {
                Text(TurnResponseClock.text(at: at, now: context.date))
            } else {
                Text("Time unavailable")
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .accessibilityIdentifier("\(prefix).time")
    }
}

/// A 30pt ink circle that lights under the finger. The hit shape is wider
/// than the ink so the row does not have to be 44 points tall.
private struct AppleToolbarButtonStyle: ButtonStyle {
    var side: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed ? Color.primary.opacity(0.08) : Color.clear,
                in: Circle(),
            )
            .frame(width: side, height: side)
            .contentShape(Circle().inset(by: -7))
    }
}
