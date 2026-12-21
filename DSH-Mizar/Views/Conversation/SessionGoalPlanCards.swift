//
//  SessionGoalPlanCards.swift
//  DSH-Mizar
//
//  The two cards the top row unfolds into: the goal's objective and its verbs,
//  and the plan's checklist.
//
//  Both are solid paper, not glass: they carry paragraphs and lists, and a
//  panel of reflections behind a paragraph is the one place the material is
//  wrong. The goal card is the only editable one; its actions are drawn as
//  small round buttons so the email-length objective keeps the whole width.
//

import SwiftUI
import MizarKit

// MARK: - Goal

/// The goal, what is blocking it, and what the operator can do about it.
struct SessionGoalCard: View {
    let goal: SessionGoal
    /// The moment the card is drawn, so the running duration agrees with the
    /// capsule above it.
    let now: Date
    let notice: String?
    let onEdit: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onDelete: () -> Void
    /// Apple Design: the title row is the capsule that grew, so tapping it
    /// puts the card away. Classic leaves the row as a label.
    var onCollapse: (() -> Void)? = nil

    private var design = ConversationDesign()
    @State private var confirmingDelete = false
    @State private var lightTaps = 0
    @State private var warningTaps = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Text(goal.objective)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("goal.objective")
            if goal.phase == .blocked, let reason = goal.blockedReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(Theme.waiting)
            }
            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(Theme.waiting)
                    .accessibilityIdentifier("goal.notice")
            }
            actions
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionCardMaterial(apple: design.isApple))
        .mizarFeedback(.impact(weight: .light), trigger: lightTaps)
        .mizarFeedback(.warning, trigger: warningTaps)
        .task(id: confirmingDelete) {
            guard confirmingDelete else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withMizarAnimation(.mizarSnappy) { confirmingDelete = false }
        }
    }

    private var header: some View {
        let row = HStack(spacing: 6) {
            Image(systemName: phaseIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(phaseColor)
            Text(phaseLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(phaseColor)
            Spacer(minLength: 0)
            Text(elapsed)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        return Group {
            if design.isApple, let onCollapse {
                Button(action: onCollapse) { row }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Hide goal"))
            } else {
                row
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            actionButton(
                systemImage: "pencil",
                tint: Color.secondary,
                label: "Edit goal",
                identifier: "goal.edit",
                action: onEdit,
            )
            .opacity(confirmingDelete ? 0 : 1)
            .allowsHitTesting(!confirmingDelete)

            if goal.phase == .active {
                actionButton(
                    systemImage: "pause.fill",
                    tint: Color.secondary,
                    label: "Pause goal",
                    identifier: "goal.pause",
                    action: onPause,
                )
                .opacity(confirmingDelete ? 0 : 1)
                .allowsHitTesting(!confirmingDelete)
            }
            if goal.phase == .paused {
                actionButton(
                    systemImage: "play.fill",
                    tint: Color.secondary,
                    label: "Resume goal",
                    identifier: "goal.resume",
                    action: onResume,
                )
                .opacity(confirmingDelete ? 0 : 1)
                .allowsHitTesting(!confirmingDelete)
            }

            if confirmingDelete {
                Button(action: deleteTapped) {
                    Text("Tap again to delete")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Theme.failed, in: Capsule())
                        .contentShape(.capsule)
                }
                .buttonStyle(.pressable(scale: 0.88))
                .accessibilityLabel(Text("Tap again to delete"))
                .accessibilityIdentifier("goal.delete")
            } else {
                Button(action: deleteTapped) {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.failed)
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.pressable(scale: 0.88))
                .accessibilityLabel(Text("Delete goal"))
                .accessibilityIdentifier("goal.delete")
            }
        }
    }

    private func actionButton(
        systemImage: String,
        tint: Color,
        label: String,
        identifier: String,
        action: @escaping () -> Void,
    ) -> some View {
        Button {
            lightTaps += 1
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(Color(.tertiarySystemFill), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.pressable(scale: 0.88))
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }

    /// The first tap arms the confirmation; the second deletes.
    private func deleteTapped() {
        if confirmingDelete {
            lightTaps += 1
            confirmingDelete = false
            onDelete()
        } else {
            warningTaps += 1
            withMizarAnimation(.mizarSnappy) { confirmingDelete = true }
        }
    }

    private var elapsed: String {
        let end = goal.phase == .active ? now : goal.updatedAt
        return SessionGoalDuration.text(from: goal.createdAt, to: end)
    }

    private var phaseLabel: String {
        switch goal.phase {
        case .active: String(localized: "Goal in progress")
        case .paused: String(localized: "Goal paused")
        case .blocked: String(localized: "Goal blocked")
        case .complete: String(localized: "Goal complete")
        }
    }

    private var phaseIcon: String {
        switch goal.phase {
        case .active: "target"
        case .paused: "pause.circle"
        case .blocked: "exclamationmark.triangle"
        case .complete: "checkmark.circle"
        }
    }

    private var phaseColor: Color {
        switch goal.phase {
        case .active: Theme.accentText
        case .paused: Color.secondary
        case .blocked: Theme.waiting
        case .complete: Theme.running
        }
    }
}

// MARK: - Plan

/// The plan's steps, in order, read-only.
struct SessionPlanCard: View {
    let plan: SessionPlan
    /// See ``SessionGoalCard/onCollapse``.
    var onCollapse: (() -> Void)? = nil

    private var design = ConversationDesign()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            planHeader
            if plan.steps.count > 6 {
                ScrollView {
                    steps
                }
                .frame(maxHeight: 220)
            } else {
                steps
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionCardMaterial(apple: design.isApple))
        .accessibilityIdentifier("plan.card")
    }

    private var planHeader: some View {
        let row = HStack(spacing: 6) {
            Image(systemName: "list.bullet.rectangle")
                .font(.caption.weight(.semibold))
            Text("Plan")
                .font(.footnote.weight(.semibold))
            Spacer(minLength: 0)
            Text(String(
                format: String(localized: "%lld of %lld done"),
                plan.completedCount,
                plan.steps.count,
            ))
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        return Group {
            if design.isApple, let onCollapse {
                Button(action: onCollapse) { row }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Hide plan"))
            } else {
                row
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(plan.steps.enumerated()), id: \.element.id) { index, step in
                stepRow(step)
                    .accessibilityIdentifier("plan.step.\(index)")
            }
        }
    }

    private func stepRow(_ step: SessionPlanStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon(for: step.status)
            Text(step.content)
                .font(font(for: step.status))
                .foregroundStyle(color(for: step.status))
                .strikethrough(step.status == .completed)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    private func icon(for status: SessionPlanStepStatus) -> some View {
        switch status {
        case .completed:
            glyph("checkmark.circle.fill", color: AnyShapeStyle(Theme.running))
        case .inProgress:
            if reduceMotion {
                glyph("circle.dotted", color: AnyShapeStyle(Theme.accentText))
            } else {
                glyph("circle.dotted", color: AnyShapeStyle(Theme.accentText))
                    .symbolEffect(.pulse)
            }
        case .pending:
            glyph("circle", color: AnyShapeStyle(.tertiary))
        }
    }

    private func glyph(_ name: String, color: AnyShapeStyle) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
    }

    private func font(for status: SessionPlanStepStatus) -> Font {
        switch status {
        case .completed: .subheadline
        case .inProgress: .subheadline.weight(.semibold)
        case .pending: .subheadline
        }
    }

    private func color(for status: SessionPlanStepStatus) -> Color {
        switch status {
        case .completed: Color.secondary
        case .inProgress: .primary
        case .pending: .primary
        }
    }
}

// MARK: - Remote delegation

/// Who asked this session to run, and the way back to that conversation.
struct RemoteDelegationCard: View {
    let provenance: DelegationProvenance
    var onReturn: () -> Void = {}
    /// Apple Design: the dock's own dismiss. Classic leaves the title as a label.
    var onCollapse: (() -> Void)? = nil

    private var design = ConversationDesign()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            facts
            if let preview = trimmed(provenance.promptPreview) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Task")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(action: onReturn) {
                Text("Return to Caller Session")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.pressable(scale: 0.98))
            .accessibilityIdentifier("session.remote.returnButton")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionCardMaterial(apple: design.isApple))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session.remote.card")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accentText)
            Text(RemoteDelegationPortal.peekLine(provenance: provenance))
                .font(.headline)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onCollapse {
                Button(action: onCollapse) {
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remote subagent"))
            }
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = trimmed(provenance.callerTitle) {
                fact(String(localized: "Caller session"), title)
            }
            fact(String(localized: "Caller"), display(provenance.callerHostName))
            fact(String(localized: "Route"), RemoteDelegationPortal.routeTitle(provenance.route))
            fact(String(localized: "Engine"), RemoteDelegationPortal.engineTitle(provenance.callerEngine))
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 88, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func display(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? String(localized: "On this device") : text
    }
}

/// Classic keeps the solid glass card. Apple Design's glass is poured by the
/// morph slot, at 28pt, so the card itself stays paper-clear.
private struct SessionCardMaterial: ViewModifier {
    let apple: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if apple {
            content
        } else {
            content.liquidCard(radius: Theme.Radius.lg)
        }
    }
}
