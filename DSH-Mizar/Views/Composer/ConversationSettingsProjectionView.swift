//
//  ConversationSettingsProjectionView.swift
//  DSH-Mizar
//
//  The user-visible state of one conversation's exact settings.
//

import MizarKit
import SwiftUI

/// The one sentence the composer shows for the current settings authority.
enum ConversationSettingsProjectionState: Equatable {
    case cached
    case selectedLocally
    case sendingSettings
    case checking
    case confirmed
    case waitingToSend
    case rejected
    case conflict
    case needsUpdate
    case agentUnsupported
    case offline
    case queryOnlySupport

    static func resolve(
        phase: SessionSettingsAuthorityPhase,
        capability: RemoteFeatureCapability,
        isConnected: Bool,
        hasCachedAuthority: Bool,
        hasQueuedMessage: Bool = false,
    ) -> Self {
        switch phase {
        case .rejected:
            return .rejected
        case .conflict:
            return .conflict
        case .unsupportedHost:
            return .needsUpdate
        case .queryOnly:
            return .checking
        case .submitting:
            return .sendingSettings
        case .localPending:
            return .selectedLocally
        default:
            break
        }

        switch capability {
        case .hostMissing:
            return .needsUpdate
        case .agentUnsupported:
            return .agentUnsupported
        case .unknown:
            return .queryOnlySupport
        case .supported:
            break
        }

        switch phase {
        case .confirmed:
            return hasQueuedMessage ? .waitingToSend : .confirmed
        case .cacheOnly:
            if !isConnected { return .offline }
            return hasCachedAuthority ? .cached : .checking
        case .unavailable:
            return .offline
        case .noScope:
            return .queryOnlySupport
        case .rejected, .conflict, .unsupportedHost, .queryOnly,
             .submitting, .localPending:
            return .checking
        }
    }
}

/// A compact, testable projection of the two settings groups that matter while
/// a turn is running: what started it and what the next turn will use.
struct ConversationSettingsTurnProjection: Equatable {
    let currentModel: ModelSelection?
    let currentPermission: String?
    let nextModel: ModelSelection?
    let nextPermission: String?

    static func resolve(
        stats: SessionStatsFrame?,
        pending: SessionTurnConfiguration?,
        confirmed: SessionTurnConfiguration?,
    ) -> Self {
        let fallbackModel = stats?.model?.next
        let fallbackPermission = stats?.permissionPreset
        let nextModel = pending?.model ?? confirmed?.model ?? fallbackModel
        let nextPermission = pending?.permissionPreset
            ?? confirmed?.permissionPreset
            ?? fallbackPermission
        return Self(
            currentModel: stats?.model?.lastUsed,
            currentPermission: stats?.permissionPreset,
            nextModel: nextModel,
            nextPermission: nextPermission,
        )
    }
}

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

/// The settings state directly above the composer.
struct ConversationSettingsProjectionView: View {
    let stats: SessionStatsFrame?
    let running: Bool
    var onReviewModel: () -> Void = {}
    var onReviewPermission: () -> Void = {}
    var onRefresh: () async -> Void = {}

    @Environment(AppModel.self) private var model
    @State private var refreshing = false

    private var isRemote: Bool {
        !model.isLocalAgentMode
    }

    private var hasCachedAuthority: Bool {
        model.sessionSettings.lastKnownAt != nil
            || model.sessionSettings.stats != nil
            || model.sessionSettings.modelCatalog != nil
            || model.sessionSettings.permissionCatalog != nil
    }

    private var projectionState: ConversationSettingsProjectionState {
        ConversationSettingsProjectionState.resolve(
            phase: model.sessionSettingsPhase,
            capability: model.sessionSettingsCapability,
            isConnected: model.isConnected,
            hasCachedAuthority: hasCachedAuthority,
            hasQueuedMessage: hasActiveQueuedMessage,
        )
    }

    private var hasActiveQueuedMessage: Bool {
        model.queuedComposerOperations.contains { operation in
            switch operation.state {
            case .localIntent, .ready, .submitting, .awaitingQuery, .accepted,
                 .executing, .awaitingConfirmation, .paused:
                return true
            case .completed, .rejected, .conflict, .canceled:
                return false
            }
        }
    }

    private var turns: ConversationSettingsTurnProjection {
        .resolve(
            stats: stats ?? model.sessionSettings.stats,
            pending: model.pendingSessionSettings,
            confirmed: model.confirmedSessionSettings,
        )
    }

    private var status: ProjectionCopy {
        switch projectionState {
        case .cached:
            return ProjectionCopy(
                title: conversationSettingsCopy("Showing last confirmed settings"),
                detail: conversationSettingsCopy("These values came from this phone's cache. Reconnect to check the computer again."),
                systemImage: "clock.arrow.circlepath",
                tone: Theme.waiting,
            )
        case .selectedLocally:
            return ProjectionCopy(
                title: conversationSettingsCopy("Selected on this phone"),
                detail: conversationSettingsCopy("Waiting for the computer to confirm before a message that depends on this selection can run."),
                systemImage: "iphone.and.arrow.forward",
                tone: Theme.waiting,
            )
        case .sendingSettings:
            return ProjectionCopy(
                title: conversationSettingsCopy("Sending settings"),
                detail: conversationSettingsCopy("The result is not known yet. This phone will ask the computer for the operation status."),
                systemImage: "arrow.up.circle",
                tone: Theme.waiting,
            )
        case .checking:
            return ProjectionCopy(
                title: conversationSettingsCopy("Checking the computer"),
                detail: conversationSettingsCopy("The request may have arrived. This phone will not send it again until the computer reports its status."),
                systemImage: "magnifyingglass",
                tone: Theme.waiting,
            )
        case .confirmed:
            return ProjectionCopy(
                title: conversationSettingsCopy("Settings confirmed for the next turn"),
                detail: conversationSettingsCopy("A running turn keeps its starting settings. This group applies to the next turn."),
                systemImage: "checkmark.circle",
                tone: Theme.running,
            )
        case .waitingToSend:
            return ProjectionCopy(
                title: conversationSettingsCopy("Settings confirmed. Waiting to send the message"),
                detail: conversationSettingsCopy("The computer must verify the same settings revision again before the queued message runs."),
                systemImage: "checkmark.circle",
                tone: Theme.running,
            )
        case .rejected:
            return ProjectionCopy(
                title: conversationSettingsCopy("The computer rejected the settings"),
                detail: rejectedReason,
                systemImage: "xmark.circle",
                tone: Theme.failed,
            )
        case .conflict:
            return ProjectionCopy(
                title: conversationSettingsCopy("Settings changed on the computer"),
                detail: conversationSettingsCopy("Review the computer's current settings and choose whether to use them or cancel."),
                systemImage: "exclamationmark.triangle",
                tone: Theme.waiting,
            )
        case .needsUpdate:
            return ProjectionCopy(
                title: conversationSettingsCopy("Update AGI Mizar on the computer"),
                detail: conversationSettingsCopy("This computer does not declare the session settings capability required by this version of Mizar."),
                systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                tone: Theme.failed,
            )
        case .agentUnsupported:
            return ProjectionCopy(
                title: conversationSettingsCopy("This agent does not support session settings"),
                detail: conversationSettingsCopy("Choose another agent on this computer to change its model, thinking effort, or permissions."),
                systemImage: "cpu",
                tone: Theme.failed,
            )
        case .offline:
            return ProjectionCopy(
                title: conversationSettingsCopy("Connection interrupted"),
                detail: conversationSettingsCopy("Cached settings remain available. This phone will check the computer again when the connection returns."),
                systemImage: "wifi.slash",
                tone: Theme.waiting,
            )
        case .queryOnlySupport:
            return ProjectionCopy(
                title: conversationSettingsCopy("Checking settings support"),
                detail: conversationSettingsCopy("This computer has not reported whether it supports these settings. Mizar will only query its status."),
                systemImage: "questionmark.circle",
                tone: Theme.waiting,
            )
        }
    }

    private var rejectedReason: String {
        guard case .rejected(let reason) = model.sessionSettingsPhase,
              !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return conversationSettingsCopy("Review the settings and try again.")
        }
        return reason
    }

    private var nextTurn: String {
        let model = turnModel(turns.nextModel)
        let permission = turnPermission(turns.nextPermission)
        return format(conversationSettingsCopy("Next turn: %@ · %@"), model, permission)
    }

    private var currentTurn: String {
        let model = turnModel(turns.currentModel)
        let permission = turnPermission(turns.currentPermission)
        return format(conversationSettingsCopy("This turn: %@ · %@"), model, permission)
    }

    var body: some View {
        if isRemote {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: status.systemImage)
                        .foregroundStyle(status.tone)
                        .accessibilityHidden(true)
                    Text(status.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if refreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityHidden(true)
                    }
                }

                if running, turns.currentModel != nil || turns.currentPermission != nil {
                    Text(verbatim: currentTurn)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("settings.currentTurn")
                }
                Text(verbatim: nextTurn)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("settings.nextTurn")

                Text(status.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if showsActions {
                    HStack(spacing: 8) {
                        Button(conversationSettingsCopy("Model")) {
                            onReviewModel()
                        }
                        .accessibilityIdentifier("settings.reviewModel")

                        Button(conversationSettingsCopy("Permissions")) {
                            onReviewPermission()
                        }
                        .accessibilityIdentifier("settings.reviewPermission")

                        Spacer(minLength: 0)

                        if projectionState != .confirmed, projectionState != .selectedLocally {
                            Button {
                                refresh()
                            } label: {
                                Text(conversationSettingsCopy("Check again"))
                            }
                            .disabled(refreshing || !model.isConnected)
                            .accessibilityIdentifier("settings.checkAgain")
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .buttonStyle(.borderless)
                }
            }
            // At the largest text size the note used to grow over the whole
            // conversation, and a tap on a response's copy button hit this
            // card instead.
            .frame(maxHeight: 150, alignment: .bottom)
            .clipShape(Rectangle())
            .contentShape(Rectangle())
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .padding(.horizontal, 18)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.settingsProjection")
        }
    }

    private var showsActions: Bool {
        switch projectionState {
        case .cached, .confirmed, .waitingToSend:
            return false
        case .selectedLocally, .sendingSettings, .checking, .rejected,
             .conflict, .needsUpdate, .agentUnsupported, .offline,
             .queryOnlySupport:
            return true
        }
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await model.loadCatalogs()
            await onRefresh()
            refreshing = false
        }
    }

    private func turnModel(_ selection: ModelSelection?) -> String {
        guard let selection else { return conversationSettingsCopy("Model not reported") }
        let option = model.modelCatalog?.providers
            .first { $0.id == selection.provider }?
            .models.first { $0.id == selection.model }
        return option?.name ?? selection.model
    }

    private func turnPermission(_ preset: String?) -> String {
        guard let preset else { return conversationSettingsCopy("Permission not reported") }
        return PermissionOption.title(for: preset) ?? preset
    }

    private func format(_ template: String, _ first: String, _ second: String) -> String {
        String(format: template, first, second)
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
