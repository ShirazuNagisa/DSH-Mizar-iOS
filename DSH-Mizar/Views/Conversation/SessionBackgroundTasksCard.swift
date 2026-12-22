//
//  SessionBackgroundTasksCard.swift
//  DSH-Mizar
//
//  A read-only census of the session's background tasks. The host is the
//  only writer. This card watches.
//

import SwiftUI
import MizarKit

/// Background tasks for the open session.
struct SessionBackgroundTasksCard: View {
    let tasks: [SessionBackgroundTask]
    var onCollapse: (() -> Void)? = nil

    private var design = ConversationDesign()
    private static let scrollLimit = 6
    private static let scrollHeight: CGFloat = 240

    private var ordered: [SessionBackgroundTask] {
        SessionBackgroundTask.ordered(tasks)
    }

    var body: some View {
        let rows = ordered
        let running = rows.contains(where: \.isRunning)
        VStack(alignment: .leading, spacing: 12) {
            header(rows)
            if rows.count > Self.scrollLimit {
                ScrollView {
                    bodyRows(rows, ticking: running)
                }
                .frame(maxHeight: Self.scrollHeight)
            } else {
                bodyRows(rows, ticking: running)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionCardMaterial(apple: design.isApple))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("backgroundTasks.card")
    }

    private func header(_ rows: [SessionBackgroundTask]) -> some View {
        let running = rows.filter(\.isRunning).count
        let title = HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.caption.weight(.semibold))
                .foregroundStyle(headerTint(running: running, rows: rows))
            Text("Background tasks")
                .font(.footnote.weight(.semibold))
            Spacer(minLength: 0)
            Text(countLine(running: running, total: rows.count))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        return Group {
            if design.isApple, let onCollapse {
                Button(action: onCollapse) { title }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Hide background tasks"))
            } else {
                title
            }
        }
    }

    private func headerTint(running: Int, rows: [SessionBackgroundTask]) -> Color {
        if running > 0 { return Theme.accentText }
        if rows.contains(where: { $0.status == .failed }) { return Theme.waiting }
        return .secondary
    }

    private func countLine(running: Int, total: Int) -> String {
        if running > 0 {
            return String(format: String(localized: "%lld running"), running)
        }
        return String(format: String(localized: "%lld done"), total)
    }

    @ViewBuilder
    private func bodyRows(_ rows: [SessionBackgroundTask], ticking: Bool) -> some View {
        if ticking {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                stack(rows, now: context.date)
            }
        } else {
            stack(rows, now: .now)
        }
    }

    private func stack(_ rows: [SessionBackgroundTask], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { task in
                row(task, now: now)
            }
        }
    }

    private func row(_ task: SessionBackgroundTask, now: Date) -> some View {
        HStack(alignment: .top, spacing: 10) {
            node(task.status)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                Text(title(task))
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(meta(task, now: now))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("backgroundTask.row.\(task.id)")
    }

    private func title(_ task: SessionBackgroundTask) -> String {
        let label = task.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty { return label }
        let kind = task.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kind.isEmpty { return kind }
        return task.id
    }

    private func meta(_ task: SessionBackgroundTask, now: Date) -> String {
        var parts = [statusText(task.status), TurnIndexFormat.spell(elapsed(task, now: now))]
        let kind = task.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !kind.isEmpty, kind != title(task) {
            parts.append(kind)
        }
        if !task.isRunning {
            if let code = task.exitCode {
                parts.append(String(format: String(localized: "Exit %lld"), code))
            } else if let detail = task.detail, !detail.isEmpty {
                parts.append(detail)
            }
        }
        return parts.joined(separator: " · ")
    }

    private func statusText(_ status: SessionBackgroundTaskStatus) -> String {
        switch status {
        case .running: String(localized: "Running")
        case .completed: String(localized: "Done")
        case .failed: String(localized: "Failed")
        case .killed: String(localized: "Killed")
        }
    }

    private func elapsed(_ task: SessionBackgroundTask, now: Date) -> TimeInterval {
        let end = task.finishedAt ?? (task.isRunning ? now : task.startedAt)
        return max(0, end.timeIntervalSince(task.startedAt))
    }

    @ViewBuilder
    private func node(_ status: SessionBackgroundTaskStatus) -> some View {
        switch status {
        case .running:
            MizarRing(ink: 15, motion: .running)
                .padding(.top, 2)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.running)
                .padding(.top, 2)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.waiting)
                .padding(.top, 2)
        case .killed:
            Image(systemName: "stop.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }
}
