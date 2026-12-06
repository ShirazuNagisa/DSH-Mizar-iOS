//
//  SessionQueueRunner.swift
//  DSH-Mizar
//
//  The authenticated transport pump for durable sends.
//

import Foundation
import MizarKit

/// Wire access required by the durable queue pump.
protocol SessionQueueRPC: Sendable {
    func request(
        _ method: String,
        _ payload: JSONValue?,
    ) async throws -> JSONValue?
}

struct MizarConnectionSessionQueueRPC: SessionQueueRPC {
    let connection: MizarConnection

    func request(
        _ method: String,
        _ payload: JSONValue?,
    ) async throws -> JSONValue? {
        try await connection.request(method, payload: payload)
    }
}

enum SessionQueueRunOutcome: Equatable, Sendable {
    case noWork
    case waiting(SessionOperationID)
    case accepted(operationID: SessionOperationID, turnId: String?)
    case queryOnly(SessionOperationID)
    case rejected(operationID: SessionOperationID, code: String)
    case unsupported(SessionOperationID?, code: String)
    /// The selected conversation cannot be pumped yet: no socket, no account
    /// scope, or the computer has not reported queue support. The pump retries.
    case deferred
}

enum SessionCreateRecoveryOutcome: Equatable, Sendable {
    case noWork
    case waiting(SessionDraftID)
    case recovered(SessionDraft, targetScope: RemoteSessionScope)
    case rejected(SessionDraftID, code: String)
}

/// One serial pump step for one exact selected conversation.
@MainActor
final class SessionQueueRunner {
    private let controller: SessionSettingsController

    init(controller: SessionSettingsController) {
        self.controller = controller
    }

    /// Process at most one queue operation.
    ///
    /// Preparing is durable before the dispatch call. Any unknown result moves
    /// the operation to query-only, and subsequent calls use
    /// `session.operation.status` rather than dispatching it again.
    func run(
        scope: RemoteSessionScope,
        rpc: any SessionQueueRPC,
        settingsCapability: RemoteFeatureCapability,
        queueCapability: RemoteFeatureCapability,
    ) async -> SessionQueueRunOutcome {
        await controller.refreshQueueProjection(scope: scope)
        guard let operation = controller.queuedOperations.first(where: {
            $0.scope == scope
        }) else {
            return .noWork
        }

        switch queueCapability {
        case .hostMissing:
            return .unsupported(operation.id, code: "SESSION_QUEUE_V1_MISSING")
        case .agentUnsupported:
            return .unsupported(operation.id, code: "AGENT_QUEUE_UNSUPPORTED")
        case .unknown:
            return .unsupported(operation.id, code: "SESSION_QUEUE_UNPROVEN")
        case .supported:
            break
        }

        switch operation.state {
        case .accepted, .executing, .awaitingQuery:
            return await query(
                operation,
                scope: scope,
                rpc: rpc,
            )
        case .ready, .localIntent:
            break
        case .submitting, .awaitingConfirmation, .paused, .rejected, .conflict,
             .completed, .canceled:
            return .waiting(operation.id)
        }

        if case .failure(let outcome) = await uploadPendingAttachments(
            operation,
            scope: scope,
            rpc: rpc,
        ) {
            return outcome
        }

        if let dependency = await incompleteSettingsDependency(
            operation,
            scope: scope,
        ) {
            guard settingsCapability != .hostMissing,
                  settingsCapability != .agentUnsupported else {
                return .waiting(dependency)
            }
            let settingsRPC = SessionSettingsRPC { method, payload in
                try await rpc.request(method, payload)
            }
            _ = await controller.refreshFromAuthority(
                scope: scope,
                rpc: settingsRPC,
                supportsSettingsV1: true,
            )
            _ = await controller.applyPending(
                scope: scope,
                rpc: settingsRPC,
                supportsSettingsV1: true,
            )
            return .waiting(dependency)
        }

        let prepared: SessionQueuedOperation
        do {
            prepared = try await controller.prepareQueuedMessage(
                scope: scope,
                operationID: operation.id,
            )
        } catch SessionOperationOutboxError.dependencyNotComplete(let dependency) {
            return .waiting(dependency)
        } catch {
            return .waiting(operation.id)
        }
        guard let payload = Self.dispatchPayload(prepared) else {
            return .waiting(operation.id)
        }

        do {
            let value = try await rpc.request("session.queue.dispatch", payload)
            let receipt = try Self.decodeReceipt(value)
            return await reconcile(
                receipt,
                operationID: operation.id,
                scope: scope,
            )
        } catch {
            return await handleDispatchFailure(
                error,
                operationID: operation.id,
                scope: scope,
            )
        }
    }

    static func dispatchPayload(
        _ operation: SessionQueuedOperation,
    ) -> JSONValue? {
        guard case .sendMessage(
            let text,
            let snapshot,
            let expectedRevision,
            _,
            let attachments,
            let mode,
        ) = operation.kind,
            let expectedRevision,
            attachments.allSatisfy({
                if case .uploaded = $0.upload { return true }
                return false
            }) else {
            return nil
        }
        let attachmentIDs = attachments.compactMap { attachment -> String? in
            if case .uploaded(let attachmentId, _) = attachment.upload {
                return attachmentId
            }
            return nil
        }
        var fields: [String: JSONValue] = [
            "operationId": .string(operation.id.rawValue),
            "sessionId": .string(operation.scope.sessionId),
            "expectedRevision": .string(expectedRevision),
            "configuration": configurationJSON(snapshot),
            "attachmentIds": .array(attachmentIDs.map(JSONValue.string)),
            "mode": .string(mode.rawValue),
        ]
        if !text.isEmpty {
            fields["text"] = .string(text)
        }
        return .object(fields)
    }

    private func uploadPendingAttachments(
        _ operation: SessionQueuedOperation,
        scope: RemoteSessionScope,
        rpc: any SessionQueueRPC,
    ) async -> SessionQueueStep {
        guard case .sendMessage(_, _, _, _, let attachments, _) = operation.kind else {
            return .success
        }
        for attachment in attachments {
            if case .uploaded = attachment.upload { continue }
            guard let data = try? Data(
                contentsOf: URL(fileURLWithPath: attachment.localReference),
            ) else {
                try? await controller.recordQueuedAttachmentUploadFailure(
                    scope: scope,
                    operationID: operation.id,
                    attachmentID: attachment.id,
                    code: "LOCAL_ATTACHMENT_MISSING",
                )
                return .failure(.rejected(
                    operationID: operation.id,
                    code: "LOCAL_ATTACHMENT_MISSING",
                ))
            }
            do {
                try await controller.markQueuedAttachmentUploading(
                    scope: scope,
                    operationID: operation.id,
                    attachmentID: attachment.id,
                )
                let uploader = AttachmentUploader { method, payload in
                    try await rpc.request(method, payload)
                }
                let ref = try await uploader.upload(
                    sessionId: scope.sessionId,
                    kind: attachment.kind,
                    name: attachment.name,
                    mediaType: attachment.mediaType,
                    data: data,
                )
                try await controller.recordQueuedAttachmentUploaded(
                    scope: scope,
                    operationID: operation.id,
                    attachmentID: attachment.id,
                    ref: ref,
                )
            } catch {
                let code = (error as? MizarError)?.code ?? "UPLOAD_FAILED"
                try? await controller.recordQueuedAttachmentUploadFailure(
                    scope: scope,
                    operationID: operation.id,
                    attachmentID: attachment.id,
                    code: code,
                )
                return .failure(.rejected(
                    operationID: operation.id,
                    code: code,
                ))
            }
        }
        return .success
    }

    private func incompleteSettingsDependency(
        _ operation: SessionQueuedOperation,
        scope: RemoteSessionScope,
    ) async -> SessionOperationID? {
        for dependencyID in operation.dependsOn {
            guard let dependency = await controller.operation(
                scope: scope,
                operationID: dependencyID,
            ) else {
                return dependencyID
            }
            if case .updateSettings = dependency.kind,
               dependency.state != .completed {
                return dependencyID
            }
        }
        return nil
    }

    private func query(
        _ operation: SessionQueuedOperation,
        scope: RemoteSessionScope,
        rpc: any SessionQueueRPC,
    ) async -> SessionQueueRunOutcome {
        let payload = JSONValue.object([
            "operationId": .string(operation.id.rawValue),
            "sessionId": .string(scope.sessionId),
        ])
        do {
            let value = try await rpc.request("session.operation.status", payload)
            let receipt = try Self.decodeReceipt(value)
            return await reconcile(
                receipt,
                operationID: operation.id,
                scope: scope,
            )
        } catch {
            return .waiting(operation.id)
        }
    }

    private func reconcile(
        _ receipt: SessionOperationReceipt,
        operationID: SessionOperationID,
        scope: RemoteSessionScope,
    ) async -> SessionQueueRunOutcome {
        guard receipt.operationId == nil
                || receipt.operationId == operationID.rawValue,
              receipt.sessionId == nil || receipt.sessionId == scope.sessionId else {
            return .waiting(operationID)
        }
        switch receipt.effectiveStatus {
        case "accepted", "reserved", "enqueued", "running", "executing":
            do {
                try await controller.recordQueuedMessageResult(
                    scope: scope,
                    operationID: operationID,
                    result: .accepted,
                )
                return .accepted(operationID: operationID, turnId: nil)
            } catch {
                return .waiting(operationID)
            }
        case "completed":
            do {
                try await controller.recordQueuedMessageResult(
                    scope: scope,
                    operationID: operationID,
                    result: .accepted,
                )
                try await controller.recordQueuedMessageResult(
                    scope: scope,
                    operationID: operationID,
                    result: .completed,
                )
                return .accepted(
                    operationID: operationID,
                    turnId: receipt.confirmedTurnId,
                )
            } catch {
                return .waiting(operationID)
            }
        case "failed":
            let code = receipt.failureCode ?? "REMOTE_ERROR"
            do {
                try await controller.recordQueuedMessageResult(
                    scope: scope,
                    operationID: operationID,
                    result: .rejected(reason: code),
                )
                return .rejected(operationID: operationID, code: code)
            } catch {
                return .waiting(operationID)
            }
        case "unknown":
            do {
                try await controller.recordQueuedMessageResult(
                    scope: scope,
                    operationID: operationID,
                    result: .responseLost,
                )
                return .queryOnly(operationID)
            } catch {
                return .waiting(operationID)
            }
        default:
            return .waiting(operationID)
        }
    }

    private func handleDispatchFailure(
        _ error: any Error,
        operationID: SessionOperationID,
        scope: RemoteSessionScope,
    ) async -> SessionQueueRunOutcome {
        let code = (error as? MizarError)?.code ?? "REMOTE_ERROR"
        if (error as? MizarError)?.retryable == true
            || !(error is MizarError) {
            try? await controller.recordQueuedMessageResult(
                scope: scope,
                operationID: operationID,
                result: .responseLost,
            )
            return .queryOnly(operationID)
        }
        do {
            try await controller.recordQueuedMessageResult(
                scope: scope,
                operationID: operationID,
                result: .rejected(reason: code),
            )
            return .rejected(operationID: operationID, code: code)
        } catch {
            return .queryOnly(operationID)
        }
    }

    private static func decodeReceipt(
        _ value: JSONValue?,
    ) throws -> SessionOperationReceipt {
        guard let value else {
            throw SessionOperationOutboxError.operationNotFound
        }
        return try value.decoded(as: SessionOperationReceipt.self)
    }

    private static func configurationJSON(
        _ configuration: SessionTurnConfiguration,
    ) -> JSONValue {
        let model: JSONValue
        if let selection = configuration.model {
            model = .object([
                "provider": .string(selection.provider),
                "model": .string(selection.model),
                "reasoningEffort": selection.reasoningEffort.map(JSONValue.string) ?? .null,
            ])
        } else {
            model = .null
        }
        return .object([
            "model": model,
            "permissionPreset": configuration.permissionPreset.map(JSONValue.string) ?? .null,
        ])
    }

    private enum SessionQueueStep {
        case success
        case failure(SessionQueueRunOutcome)
    }
}

/// Recover creates that were durably submitted before a relaunch but have not
/// yet yielded a session id.
@MainActor
final class SessionCreateRecoveryRunner {
    private let controller: SessionSettingsController

    init(controller: SessionSettingsController) {
        self.controller = controller
    }

    func run(
        agent: RemoteAgentScope,
        engineId: String,
        rpc: any SessionQueueRPC,
    ) async -> SessionCreateRecoveryOutcome {
        let drafts: [SessionDraft]
        do {
            drafts = try await controller.sessionDrafts()
        } catch {
            return .noWork
        }
        guard let draft = drafts.first(where: { candidate in
            candidate.scope.agent == agent
                && candidate.createOperationID != nil
        }),
            let createID = draft.createOperationID,
            let operation = await controller.operation(
                scope: draft.scope,
                operationID: createID,
            ) else {
            return .noWork
        }

        let submitted: Bool
        switch operation.state {
        case .submitting, .awaitingQuery, .accepted, .executing:
            submitted = true
        case .ready, .localIntent, .awaitingConfirmation, .paused, .rejected,
             .conflict, .completed, .canceled:
            submitted = false
        }
        guard submitted else { return .noWork }

        let statusPayload = SessionSettingsController.operationStatusPayload(
            operationID: createID,
            sessionId: nil,
            engineId: engineId,
        )
        guard let statusPayload else {
            return .waiting(draft.id)
        }
        do {
            let value = try await rpc.request(
                "session.operation.status",
                statusPayload,
            )
            let receipt = try Self.decode(value)
            switch receipt.effectiveStatus {
            case "completed":
                guard let sessionId = receipt.sessionId else {
                    return .waiting(draft.id)
                }
                return await finish(
                    draft,
                    createID: createID,
                    sessionId: sessionId,
                )
            case "accepted", "reserved", "enqueued", "running", "executing":
                try? await controller.recordCreateResult(
                    scope: draft.scope,
                    operationID: createID,
                    result: .accepted,
                )
                return .waiting(draft.id)
            case "failed":
                let code = receipt.failureCode ?? "REMOTE_ERROR"
                try? await controller.recordCreateResult(
                    scope: draft.scope,
                    operationID: createID,
                    result: .rejected(reason: code),
                )
                return .rejected(draft.id, code: code)
            case "unknown":
                try? await controller.recordCreateResult(
                    scope: draft.scope,
                    operationID: createID,
                    result: .responseLost,
                )
                return .waiting(draft.id)
            case "notReceived":
                guard receipt.operationId == nil
                        || receipt.operationId == createID.rawValue else {
                    return .waiting(draft.id)
                }
                return await replayNotReceived(
                    draft,
                    createID: createID,
                    engineId: engineId,
                    rpc: rpc,
                )
            default:
                return .waiting(draft.id)
            }
        } catch {
            return .waiting(draft.id)
        }
    }

    private func replayNotReceived(
        _ draft: SessionDraft,
        createID: SessionOperationID,
        engineId: String,
        rpc: any SessionQueueRPC,
    ) async -> SessionCreateRecoveryOutcome {
        guard !engineId.isEmpty,
              engineId == draft.scope.agent.agentId,
              let cwd = draft.workspacePath,
              !cwd.isEmpty
        else {
            return .waiting(draft.id)
        }
        do {
            let value = try await rpc.request(
                "session.create",
                .object([
                    "cwd": .string(cwd),
                    "operationId": .string(createID.rawValue),
                    "engineId": .string(engineId),
                ]),
            )
            let receipt = try Self.decode(value)
            guard receipt.operationId == nil
                    || receipt.operationId == createID.rawValue else {
                return .waiting(draft.id)
            }
            if receipt.effectiveStatus == "completed",
               let sessionId = receipt.sessionId {
                return await finish(
                    draft,
                    createID: createID,
                    sessionId: sessionId,
                )
            }
            try? await controller.recordCreateResult(
                scope: draft.scope,
                operationID: createID,
                result: .responseLost,
            )
            return .waiting(draft.id)
        } catch {
            try? await controller.recordCreateResult(
                scope: draft.scope,
                operationID: createID,
                result: .responseLost,
            )
            return .waiting(draft.id)
        }
    }

    private func finish(
        _ draft: SessionDraft,
        createID: SessionOperationID,
        sessionId: String,
    ) async -> SessionCreateRecoveryOutcome {
        do {
            try await controller.recordCreateResult(
                scope: draft.scope,
                operationID: createID,
                result: .accepted,
            )
            try await controller.recordCreateResult(
                scope: draft.scope,
                operationID: createID,
                result: .completed,
            )
            let target = RemoteSessionScope(
                agent: draft.scope.agent,
                sessionId: sessionId,
            )
            let bound: SessionDraft
            if draft.scope.sessionId.hasPrefix("draft-") {
                bound = try await controller.bindSessionDraft(draft.id, to: target)
            } else {
                bound = draft
            }
            return .recovered(bound, targetScope: target)
        } catch {
            return .waiting(draft.id)
        }
    }

    private static func decode(
        _ value: JSONValue?,
    ) throws -> SessionOperationReceipt {
        guard let value else {
            throw SessionOperationOutboxError.operationNotFound
        }
        return try value.decoded(as: SessionOperationReceipt.self)
    }
}
