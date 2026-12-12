//
//  ComposerMessageProjection.swift
//  DSH-Mizar
//
//  The visible state of the messages this phone has not yet delivered.
//

import MizarKit
import SwiftUI

/// The visible delivery stage of one durable composer message.
enum QueuedComposerMessageProjectionState: Equatable {
    case savedLocally
    case sending
    case checking
    case waitingForDesktop
    case completed
    case rejected
    case conflict
    case confirmBeforeSending
    case permissionReduced
    case permissionReview
    case paused

    static func resolve(_ operation: SessionQueuedOperation) -> Self {
        switch operation.state {
        case .localIntent, .ready:
            return .savedLocally
        case .submitting:
            return .sending
        case .awaitingQuery:
            return .checking
        case .accepted, .executing:
            return .waitingForDesktop
        case .completed:
            return .completed
        case .rejected:
            return .rejected
        case .conflict:
            return .conflict
        case .awaitingConfirmation:
            return .confirmBeforeSending
        case .paused(.permissionDowngraded):
            return .permissionReduced
        case .paused(.permissionVerificationRequired):
            return .permissionReview
        case .paused:
            return .paused
        case .canceled:
            return .paused
        }
    }
}

/// Locally durable composer messages, shown above the editor until the desktop
/// has a terminal answer or the operator cancels them back into the draft.
struct QueuedComposerMessagesView: View {
    let operations: [SessionQueuedOperation]
    let onCancel: (SessionQueuedOperation) async -> Void
    var onReviewPermission: () -> Void = {}
    var onReviewModel: () -> Void = {}

    @Environment(AppModel.self) private var model
    @State private var busy: Set<SessionOperationID> = []
    @State private var reviewingPermission: SessionOperationID?
    @State private var permissionReviews: [SessionOperationID: SessionPermissionReviewProjection] = [:]
    @State private var permissionReviewFailures: Set<SessionOperationID> = []

    private var visibleOperations: [SessionQueuedOperation] {
        operations.filter { operation in
            if case .canceled = operation.state { return false }
            return true
        }
    }

    var body: some View {
        if !visibleOperations.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(visibleOperations, id: \.id) { operation in
                    row(operation)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 9)
            .padding(.bottom, 3)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.queuedMessages")
        }
    }

    private func row(_ operation: SessionQueuedOperation) -> some View {
        let state = QueuedComposerMessageProjectionState.resolve(operation)
        let copy = copy(for: state, operation: operation)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: copy.systemImage)
                    .foregroundStyle(copy.tone)
                    .accessibilityHidden(true)
                Text(messageText(operation))
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                Spacer(minLength: 6)
                if busy.contains(operation.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                }
            }
            Text(copy.title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(copy.tone)
            Text(copy.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let attachmentStatus = attachmentStatus(operation) {
                Text(attachmentStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            actionRow(operation, state: state)
            if reviewingPermission == operation.id {
                permissionReview(operation)
                    .transition(.rise(distance: -6, blur: 3))
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                .fill(Color(.tertiarySystemFill).opacity(0.7))
        )
        .accessibilityIdentifier("composer.queued.\(operation.id.rawValue)")
    }

    @ViewBuilder
    private func actionRow(
        _ operation: SessionQueuedOperation,
        state: QueuedComposerMessageProjectionState,
    ) -> some View {
        HStack(spacing: 10) {
            switch state {
            case .confirmBeforeSending:
                Button(conversationSettingsCopy("Confirm send")) {
                    resume(operation)
                }
                .disabled(busy.contains(operation.id) || !model.isConnected)
                Button(conversationSettingsCopy("Cancel")) {
                    cancel(operation)
                }
                .disabled(busy.contains(operation.id))
            case .permissionReduced, .permissionReview, .conflict:
                Button(conversationSettingsCopy("Review current settings")) {
                    withMizarAnimation(.mizarSmooth) {
                        reviewingPermission = reviewingPermission == operation.id
                            ? nil
                            : operation.id
                    }
                    loadPermissionReview(operation)
                }
                Button(conversationSettingsCopy("Cancel")) {
                    cancel(operation)
                }
                .disabled(busy.contains(operation.id))
            case .rejected:
                Button(conversationSettingsCopy("Review settings")) {
                    onReviewModel()
                }
                Button(conversationSettingsCopy("Cancel")) {
                    cancel(operation)
                }
                .disabled(busy.contains(operation.id))
            case .savedLocally:
                Button(conversationSettingsCopy("Cancel")) {
                    cancel(operation)
                }
                .disabled(busy.contains(operation.id))
            case .sending, .checking, .waitingForDesktop, .completed, .paused:
                EmptyView()
            }
            Spacer(minLength: 0)
        }
        .font(.caption2.weight(.semibold))
        .buttonStyle(.borderless)
    }

    private func permissionReview(_ operation: SessionQueuedOperation) -> some View {
        let projection = permissionReviews[operation.id]
        return VStack(alignment: .leading, spacing: 7) {
            if let projection {
                Text(conversationSettingsCopy("Your queued setting"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(settingsSummary(projection.localConfiguration))
                    .font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)

                Text(conversationSettingsCopy("Computer's current settings"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(settingsSummary(projection.observed.configuration))
                    .font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)

                Text(conversationSettingsCopy("Choose how this queued message should continue. The computer's current revision has been re-read."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    if projection.canAdoptObserved {
                        Button(conversationSettingsCopy("Use current settings")) {
                            resolvePermission(
                                operation,
                                action: .acceptObserved(projection.observed),
                            )
                        }
                        .disabled(busy.contains(operation.id) || !model.isConnected)
                    }
                    if projection.canRetryLocalAtObservedRevision {
                        Button(conversationSettingsCopy("Keep my setting")) {
                            resolvePermission(
                                operation,
                                action: .keepLocalAtObservedRevision(projection.observed.revision),
                            )
                        }
                        .disabled(busy.contains(operation.id) || !model.isConnected)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderless)
            } else if permissionReviewFailures.contains(operation.id) {
                Text(conversationSettingsCopy("The computer's current settings could not be read. Reconnect, then try the review again."))
                    .font(.caption2)
                    .foregroundStyle(Theme.failed)
                    .fixedSize(horizontal: false, vertical: true)
                Button(conversationSettingsCopy("Try review again")) {
                    loadPermissionReview(operation)
                }
                .buttonStyle(.borderless)
                .disabled(busy.contains(operation.id) || !model.isConnected)
            } else {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(conversationSettingsCopy("Reading the computer's current settings"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button(conversationSettingsCopy("Open permissions")) {
                    onReviewPermission()
                }
                Spacer(minLength: 0)
            }
            .font(.caption2.weight(.semibold))
            .buttonStyle(.borderless)
        }
        .padding(.top, 4)
        .padding(.horizontal, 4)
        .accessibilityIdentifier("composer.permissionReview")
    }

    private func loadPermissionReview(_ operation: SessionQueuedOperation) {
        guard reviewingPermission == operation.id,
              permissionReviews[operation.id] == nil,
              !busy.contains(operation.id),
              model.isConnected else {
            if reviewingPermission == operation.id, !model.isConnected {
                permissionReviewFailures.insert(operation.id)
            }
            return
        }
        busy.insert(operation.id)
        permissionReviewFailures.remove(operation.id)
        Task {
            let review = await model.reviewQueuedPermission(
                operationID: operation.id,
                sessionId: operation.scope.sessionId,
            )
            busy.remove(operation.id)
            if let review {
                permissionReviews[operation.id] = review
            } else {
                permissionReviewFailures.insert(operation.id)
            }
        }
    }

    private func resolvePermission(
        _ operation: SessionQueuedOperation,
        action: SessionPermissionResolutionAction,
    ) {
        guard busy.insert(operation.id).inserted else { return }
        Task {
            let accepted = await model.resolveSessionPermission(
                operationID: operation.id,
                sessionId: operation.scope.sessionId,
                action: action,
            )
            busy.remove(operation.id)
            if accepted {
                permissionReviews.removeValue(forKey: operation.id)
                permissionReviewFailures.remove(operation.id)
                withMizarAnimation(.mizarSmooth) { reviewingPermission = nil }
            } else {
                permissionReviewFailures.insert(operation.id)
            }
        }
    }

    private func settingsSummary(_ configuration: SessionTurnConfiguration?) -> String {
        guard let configuration else {
            return conversationSettingsCopy("No settings were recorded for this message.")
        }
        let modelName: String
        if let selection = configuration.model {
            modelName = model.modelCatalog?.providers
                .first { $0.id == selection.provider }?
                .models.first { $0.id == selection.model }?
                .name ?? selection.model
        } else {
            modelName = conversationSettingsCopy("Computer default")
        }
        let permission: String
        if let preset = configuration.permissionPreset {
            permission = PermissionOption.title(for: preset) ?? preset
        } else {
            permission = conversationSettingsCopy("Computer default")
        }
        return "\(modelName) · \(permission)"
    }

    private func cancel(_ operation: SessionQueuedOperation) {
        guard busy.insert(operation.id).inserted else { return }
        Task {
            await onCancel(operation)
            busy.remove(operation.id)
        }
    }

    private func resume(_ operation: SessionQueuedOperation) {
        guard busy.insert(operation.id).inserted else { return }
        Task {
            _ = await model.resumeQueuedComposerMessage(
                operation.id,
                sessionId: operation.scope.sessionId,
            )
            busy.remove(operation.id)
        }
    }

    private func messageText(_ operation: SessionQueuedOperation) -> String {
        guard case .sendMessage(let text, _, _, _, let attachments, _) = operation.kind else {
            return conversationSettingsCopy("Message")
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return clean }
        return String(
            format: conversationSettingsCopy("%lld attachments"),
            attachments.count,
        )
    }

    private func attachmentStatus(_ operation: SessionQueuedOperation) -> String? {
        guard case .sendMessage(_, _, _, _, let attachments, _) = operation.kind,
              !attachments.isEmpty else { return nil }
        if attachments.contains(where: {
            if case .failed = $0.upload { return true }
            return false
        }) {
            return conversationSettingsCopy("An attachment could not be uploaded. The message stays on this phone.")
        }
        if attachments.contains(where: {
            if case .uploading = $0.upload { return true }
            return false
        }) {
            return conversationSettingsCopy("Uploading attachments")
        }
        if attachments.allSatisfy({
            if case .uploaded = $0.upload { return true }
            return false
        }) {
            return conversationSettingsCopy("Attachments ready for the computer")
        }
        return conversationSettingsCopy("Attachments saved on this phone")
    }

    private func copy(
        for state: QueuedComposerMessageProjectionState,
        operation: SessionQueuedOperation,
    ) -> ProjectionCopy {
        switch state {
        case .savedLocally:
            return ProjectionCopy(
                title: conversationSettingsCopy("Saved on this phone"),
                detail: conversationSettingsCopy("No message has reached the computer yet. The durable queue keeps it across restarts."),
                systemImage: "internaldrive",
                tone: Theme.waiting,
            )
        case .sending:
            return ProjectionCopy(
                title: conversationSettingsCopy("Sending message"),
                detail: conversationSettingsCopy("The request has left this phone. Mizar will query its status instead of sending it twice."),
                systemImage: "arrow.up.circle",
                tone: Theme.waiting,
            )
        case .checking:
            return ProjectionCopy(
                title: conversationSettingsCopy("Checking message status"),
                detail: conversationSettingsCopy("The result is unknown. This message will not be blindly resent."),
                systemImage: "magnifyingglass",
                tone: Theme.waiting,
            )
        case .waitingForDesktop:
            return ProjectionCopy(
                title: conversationSettingsCopy("Waiting for the desktop to execute"),
                detail: conversationSettingsCopy("The computer accepted the stable operation ID. Execution is not confirmed yet."),
                systemImage: "desktopcomputer",
                tone: Theme.waiting,
            )
        case .completed:
            return ProjectionCopy(
                title: conversationSettingsCopy("Executed by the computer"),
                detail: conversationSettingsCopy("The computer's authoritative result confirms this message."),
                systemImage: "checkmark.circle",
                tone: Theme.running,
            )
        case .rejected:
            return ProjectionCopy(
                title: conversationSettingsCopy("The computer rejected this message"),
                detail: rejectedReason(for: operation),
                systemImage: "xmark.circle",
                tone: Theme.failed,
            )
        case .conflict:
            return ProjectionCopy(
                title: conversationSettingsCopy("Settings conflict"),
                detail: conversationSettingsCopy("The computer's settings changed before this message ran. Review the current values or cancel."),
                systemImage: "exclamationmark.triangle",
                tone: Theme.waiting,
            )
        case .confirmBeforeSending:
            return ProjectionCopy(
                title: conversationSettingsCopy("Confirm before sending"),
                detail: conversationSettingsCopy("This message has waited more than 24 hours. It will not be sent without your confirmation."),
                systemImage: "clock.badge.exclamationmark",
                tone: Theme.waiting,
            )
        case .permissionReduced:
            return ProjectionCopy(
                title: conversationSettingsCopy("Paused after a permission reduction"),
                detail: conversationSettingsCopy("Review the computer's current permission or cancel this message."),
                systemImage: "lock.slash",
                tone: Theme.waiting,
            )
        case .permissionReview:
            return ProjectionCopy(
                title: conversationSettingsCopy("Permission change needs review"),
                detail: conversationSettingsCopy("This message may rely on expanded access. Confirm the computer's current permission before it resumes."),
                systemImage: "lock.shield",
                tone: Theme.waiting,
            )
        case .paused:
            return ProjectionCopy(
                title: conversationSettingsCopy("Message paused"),
                detail: conversationSettingsCopy("A required earlier operation is not complete. Review the queue before trying again."),
                systemImage: "pause.circle",
                tone: Theme.waiting,
            )
        }
    }

    private func rejectedReason(for operation: SessionQueuedOperation) -> String {
        guard case .rejected(let reason) = operation.state,
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return conversationSettingsCopy("Review the queued message or cancel it back into the draft.")
        }
        return reason
    }
}

/// A receipt that can only exist after the computer names the turn it accepted.
/// An accepted or running operation without a turn id is deliberately not
/// representable.
struct ConfirmedComposerTurnReceipt: Equatable, Sendable {
    let operationID: SessionOperationID
    let turnID: String

    init?(operationID: SessionOperationID, turnID: String?) {
        let clean = turnID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty else { return nil }
        self.operationID = operationID
        self.turnID = clean
    }

    var receipt: ComposerReceipt {
        ComposerReceipt(
            text: String(
                format: conversationSettingsCopy("Turn %@ accepted"),
                turnID,
            ),
            allowed: true,
        )
    }
}

private struct ProjectionCopy {
    let title: String
    let detail: String
    let systemImage: String
    let tone: Color
}

func conversationSettingsCopy(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: "ConversationSettings")
}
