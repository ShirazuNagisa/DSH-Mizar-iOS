//
//  SessionOperationOutboxTests.swift
//  MizarKitTests
//
//  Durable intent and the rules that keep an uncertain host response from
//  turning into a second send.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Session operation outbox")
struct SessionOperationOutboxTests {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private final class TestStorage: SessionOutboxStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Data?
        private var failWrites = false

        func load() throws -> Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func save(_ data: Data) throws {
            lock.lock()
            defer { lock.unlock() }
            if failWrites {
                throw TestStorageError.write
            }
            stored = data
        }

        func setFailWrites(_ value: Bool) {
            lock.lock()
            defer { lock.unlock() }
            failWrites = value
        }

        func replace(_ data: Data?) {
            lock.lock()
            defer { lock.unlock() }
            stored = data
        }

        var data: Data? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private enum TestStorageError: Error {
        case write
    }

    private var agent: RemoteAgentScope {
        RemoteAgentScope.local(hostId: "iphone-1", agentId: "agent-1")!
    }

    private func scope(_ sessionId: String = "session-1") -> RemoteSessionScope {
        RemoteSessionScope(agent: agent, sessionId: sessionId)
    }

    private func configuration(
        model: String? = "model-a",
        effort: String? = "high",
        permission: String? = "workspace-write",
    ) -> SessionTurnConfiguration {
        SessionTurnConfiguration(
            model: model.map {
                ModelSelection(
                    provider: "provider-1",
                    model: $0,
                    reasoningEffort: effort,
                )
            },
            permissionPreset: permission,
        )
    }

    private func makeOutbox(
        storage: TestStorage,
        at date: Date? = nil,
    ) async throws -> SessionOperationOutbox {
        let fixed = date ?? base
        let outbox = SessionOperationOutbox(storage: storage, now: { fixed })
        try await outbox.restore()
        return outbox
    }

    private func settingOperation(
        in operations: [SessionQueuedOperation],
    ) -> SessionQueuedOperation? {
        operations.first {
            if case .updateSettings = $0.kind { return true }
            return false
        }
    }

    private func messageOperation(
        in operations: [SessionQueuedOperation],
    ) -> SessionQueuedOperation? {
        operations.first {
            if case .sendMessage = $0.kind { return true }
            return false
        }
    }

    private func createOperation(
        in operations: [SessionQueuedOperation],
    ) -> SessionQueuedOperation? {
        operations.first {
            if case .createSession = $0.kind { return true }
            return false
        }
    }

    @Test("unsent selections merge, then a bound message starts the next generation")
    func selectionMergeAndFreeze() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let firstChoice = configuration(model: "model-a")
        let frozenChoice = configuration(model: "model-b", effort: "medium")
        let nextChoice = configuration(model: "model-c", effort: "low")

        let first = try await outbox.recordSelection(
            scope: scope,
            configuration: firstChoice,
        )
        let second = try await outbox.recordSelection(
            scope: scope,
            configuration: frozenChoice,
        )
        #expect(first.settingOperationID == second.settingOperationID)
        #expect(second.generation == 2)

        let queued = try await outbox.queueMessage(
            scope: scope,
            text: "ship the change",
            expectedRevision: "revision-1",
            expectedTurnConfig: frozenChoice,
        )
        #expect(queued.snapshot == frozenChoice)

        let third = try await outbox.recordSelection(
            scope: scope,
            configuration: nextChoice,
        )
        #expect(third.settingOperationID != second.settingOperationID)
        #expect(third.boundMessageIDs.isEmpty)

        let reopened = try await makeOutbox(storage: storage)
        let latest = try #require(await reopened.latestIntent(for: scope))
        #expect(latest.configuration == nextChoice)
        let operations = try await reopened.operations(for: scope)
        let message = try #require(messageOperation(in: operations))
        guard case .sendMessage(_, let snapshot, _, _, _, _) = message.kind else {
            Issue.record("expected a message operation")
            return
        }
        #expect(snapshot == frozenChoice)
    }

    @Test("a draft id binds to the assigned session in one durable scope change")
    func stableDraftBinding() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let selected = configuration()
        let draft = try await outbox.beginDraft(
            agent: agent,
            text: "first prompt",
            configuration: selected,
            expectedRevision: "revision-0",
        )
        #expect(draft.scope.sessionId.hasPrefix("draft-"))

        let draftOperations = try await outbox.operations(for: draft.scope)
        let create = try #require(createOperation(in: draftOperations))
        #expect(create.id == draft.createOperationID)
        let draftSettings = try #require(settingOperation(in: draftOperations))
        #expect(draftSettings.dependsOn == [create.id])

        await #expect(throws: SessionOperationOutboxError.operationNotReady) {
            try await outbox.prepareSubmission(
                scope: draft.scope,
                operationID: draftSettings.id,
            )
        }

        _ = try await outbox.prepareSubmission(
            scope: draft.scope,
            operationID: create.id,
        )
        try await outbox.recordHostResult(
            scope: draft.scope,
            operationID: create.id,
            result: .accepted,
        )
        try await outbox.recordHostResult(
            scope: draft.scope,
            operationID: create.id,
            result: .completed,
        )

        let target = scope("session-assigned")
        let bound = try await outbox.bindDraft(draft.id, to: target)
        #expect(bound.id == draft.id)
        #expect(bound.scope == target)

        let boundOperations = try await outbox.operations(for: target)
        #expect(boundOperations.map(\.id).contains(create.id))
        #expect(boundOperations.allSatisfy { $0.scope == target })
        #expect(try await outbox.operations(for: draft.scope).isEmpty)
        _ = try await outbox.prepareSubmission(
            scope: target,
            operationID: draftSettings.id,
        )
    }

    @Test("binding refuses another agent and a draft cannot submit settings first")
    func bindingAndScopeGuards() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let draft = try await outbox.beginDraft(
            agent: agent,
            text: "draft",
            configuration: configuration(),
        )
        let otherAgent = RemoteAgentScope.local(hostId: "iphone-2", agentId: "agent-1")!
        let otherScope = RemoteSessionScope(agent: otherAgent, sessionId: "session-1")

        await #expect(throws: SessionOperationOutboxError.agentMismatch) {
            try await outbox.bindDraft(draft.id, to: otherScope)
        }
        #expect(try await outbox.draft(for: draft.scope)?.id == draft.id)
    }

    @Test("a failed journal write leaves both memory and the prior snapshot intact")
    func persistenceFailureRollsBack() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        _ = try await outbox.recordSelection(
            scope: scope,
            configuration: configuration(),
        )
        let operations = try await outbox.operations(for: scope)
        let settings = try #require(settingOperation(in: operations))

        storage.setFailWrites(true)
        await #expect(throws: SessionOperationOutboxError.persistenceFailed) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: settings.id,
            )
        }

        let afterFailure = try await outbox.operations(for: scope)
        #expect(afterFailure.first { $0.id == settings.id }?.state == .ready)
        #expect(afterFailure.first { $0.id == settings.id }?.submissionCount == 0)

        storage.setFailWrites(false)
        await #expect(throws: SessionOperationOutboxError.persistenceFailed) {
            storage.setFailWrites(true)
            _ = try await outbox.recordSelection(
                scope: scope,
                configuration: configuration(model: "model-never-saved"),
            )
        }
        storage.setFailWrites(false)
        let latest = try #require(await outbox.latestIntent(for: scope))
        #expect(latest.configuration.model?.model == "model-a")
    }

    @Test("an unknown model remains nil and does not block the first message")
    func hostDefaultModelRemainsUnknown() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let unknown = SessionTurnConfiguration()

        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: unknown,
        )
        #expect(intent.configuration.model == nil)
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "use the remote default",
            expectedRevision: "revision-default",
            expectedTurnConfig: unknown,
        )
        #expect(message.snapshot.model == nil)
        _ = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )
        _ = try await outbox.recordSettingsCompletion(
            scope: scope,
            operationID: intent.settingOperationID,
            configuration: unknown,
            revision: "revision-default-confirmed",
        )
        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        #expect(submitted.state == .submitting)

        let reopened = try await makeOutbox(storage: storage)
        let operations = try await reopened.operations(for: scope)
        let stored = try #require(operations.first { $0.id == message.operationID })
        guard case .sendMessage(_, let snapshot, _, let expected, _, _) = stored.kind else {
            Issue.record("expected a stored message")
            return
        }
        #expect(snapshot.model == nil)
        #expect(expected.model == nil)
    }

    @Test("an ordinary cached-configuration send needs no synthetic settings intent")
    func ordinarySendUsesAuthoritySnapshot() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let authority = configuration(model: "model-a")

        let message = try await outbox.queueMessage(
            scope: scope,
            text: "ordinary send",
            expectedRevision: "18446744073709551615",
            expectedTurnConfig: authority,
        )
        #expect(message.dependsOn.isEmpty)

        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        guard case .sendMessage(_, let snapshot, let revision, _, _, _) = submitted.kind else {
            Issue.record("expected a direct message")
            return
        }
        #expect(snapshot == authority)
        #expect(revision == "18446744073709551615")
    }

    @Test("attachment-only messages persist local refs until verified upload")
    func attachmentOnlyWaitsForVerifiedUpload() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let authority = configuration()
        let local = SessionQueuedAttachment(
            id: "local-1",
            localReference: "Application Support/Attachments/local-1.png",
            kind: .image,
            name: "local-1.png",
            mediaType: "image/png",
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "",
            expectedRevision: "revision-1",
            expectedTurnConfig: authority,
            attachments: [local],
        )
        #expect(message.attachments == [local])

        await #expect(throws: SessionOperationOutboxError.attachmentsNotUploaded) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
            )
        }
        _ = try await outbox.markAttachmentUploading(
            scope: scope,
            messageID: message.operationID,
            attachmentID: local.id,
        )
        _ = try await outbox.recordAttachmentUploaded(
            scope: scope,
            messageID: message.operationID,
            attachmentID: local.id,
            ref: AttachmentRef(
                attachmentId: "host-1",
                kind: .image,
                name: "local-1.png",
                mediaType: "image/png",
                byteSize: 42,
            ),
        )
        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        guard case .sendMessage(_, _, _, _, let attachments, _) = submitted.kind else {
            Issue.record("expected the attachment-only message")
            return
        }
        #expect(
            attachments.first?.upload
                == .uploaded(attachmentId: "host-1", byteSize: 42),
        )

        let reopened = try await makeOutbox(storage: storage)
        let persisted = try #require(
            try await reopened.operations(for: scope).first {
                $0.id == message.operationID
            },
        )
        guard case .sendMessage(_, _, _, _, let persistedAttachments, _) = persisted.kind else {
            Issue.record("expected the persisted attachment operation")
            return
        }
        #expect(
            persistedAttachments.first?.localReference
                == "Application Support/Attachments/local-1.png",
        )
        #expect(
            persistedAttachments.first?.upload
                == .uploaded(attachmentId: "host-1", byteSize: 42),
        )
    }

    @Test("a completed settings dependency contributes its confirmed revision")
    func settingsDependencyRevisionAdvances() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let authority = configuration(model: "model-a")
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: authority,
            expectedRevision: "revision-old",
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "after settings",
            expectedRevision: "revision-old",
            expectedTurnConfig: authority,
        )
        _ = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )
        _ = try await outbox.recordSettingsCompletion(
            scope: scope,
            operationID: intent.settingOperationID,
            configuration: authority,
            revision: "revision-confirmed",
        )

        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        guard case .sendMessage(_, _, let revision, let expected, _, _) = submitted.kind else {
            Issue.record("expected a dependent message")
            return
        }
        #expect(revision == "revision-confirmed")
        #expect(expected == authority)
    }

    @Test("nil settings fields accept the host-selected defaults at submission")
    func settingsDependencyFillsNilFields() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let intended = SessionTurnConfiguration()
        let observed = configuration(
            model: "host-default-model",
            effort: "medium",
            permission: "read-only",
        )
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: intended,
            expectedRevision: "revision-old",
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "use remote defaults",
            expectedRevision: "revision-old",
            expectedTurnConfig: intended,
        )
        _ = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )
        _ = try await outbox.recordSettingsCompletion(
            scope: scope,
            operationID: intent.settingOperationID,
            configuration: observed,
            revision: "revision-observed",
        )

        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        guard case .sendMessage(_, let snapshot, let revision, let expected, _, _)
                = submitted.kind else {
            Issue.record("expected the queued message")
            return
        }
        #expect(snapshot == observed)
        #expect(expected == observed)
        #expect(revision == "revision-observed")
    }

    @Test("a corrupt journal cannot be replaced by an empty queue")
    func corruptJournalStaysUnavailable() async throws {
        let storage = TestStorage()
        storage.replace(Data("not json".utf8))
        let outbox = SessionOperationOutbox(storage: storage, now: { base })

        await #expect(throws: SessionOperationOutboxError.corruptJournal) {
            try await outbox.restore()
        }
        await #expect(throws: SessionOperationOutboxError.notRestored) {
            _ = try await outbox.recordSelection(
                scope: scope(),
                configuration: configuration(),
            )
        }
        #expect(storage.data == Data("not json".utf8))
    }

    @Test("a known permission downgrade pauses older unsent messages")
    func downgradePausesOlderMessages() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let high = configuration(permission: "danger-full-access")
        let low = configuration(permission: "workspace-write")

        _ = try await outbox.recordSelection(
            scope: scope,
            configuration: high,
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "high permission work",
            expectedRevision: "revision-1",
            expectedTurnConfig: high,
        )
        _ = try await outbox.recordSelection(
            scope: scope,
            configuration: low,
            permissionChange: .knownDowngrade,
        )

        let operations = try await outbox.operations(for: scope)
        let queued = try #require(operations.first { $0.id == message.operationID })
        guard case .paused(.permissionDowngraded(
            expected: "danger-full-access",
            current: "workspace-write",
        )) = queued.state else {
            Issue.record("the old message must wait for a person after downgrade")
            return
        }
        await #expect(throws: SessionOperationOutboxError.operationNotReady) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
            )
        }
    }

    @Test("offline permission widening waits for an explicit online verification")
    func permissionVerificationGate() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let intended = configuration(permission: "danger-full-access")
        let observed = configuration(permission: "workspace-write")

        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: intended,
            permissionChange: .pendingVerification,
            expectedRevision: "revision-local",
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "offline request",
            expectedRevision: "revision-local",
            expectedTurnConfig: intended,
        )

        await #expect(
            throws: SessionOperationOutboxError.dependencyNotComplete(
                intent.settingOperationID,
            ),
        ) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
            )
        }

        try await outbox.resolvePermissionVerification(
            scope: scope,
            generation: intent.generation,
            verification: .confirmedAtObserved(
                SessionObservedSettings(
                    configuration: observed,
                    revision: "revision-observed",
                    permissionGeneration: "permission-generation-2",
                ),
            ),
        )

        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        guard case .sendMessage(_, let snapshot, let revision, _, _, _) = submitted.kind else {
            Issue.record("expected the pending message")
            return
        }
        #expect(snapshot == observed)
        #expect(revision == "revision-observed")
    }

    @Test("permission verification adopts only the explicitly observed settings")
    func permissionVerificationAdoptionIsExplicit() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let intended = configuration(permission: "danger-full-access")
        let observed = configuration(permission: "read-only")
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: intended,
            permissionChange: .pendingVerification,
            expectedRevision: "revision-old",
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "explicit permission review",
            expectedRevision: "revision-old",
            expectedTurnConfig: intended,
        )

        _ = try await outbox.resolvePermissionAction(
            scope: scope,
            operationID: intent.settingOperationID,
            action: .acceptObserved(
                SessionObservedSettings(
                    configuration: observed,
                    revision: "revision-observed",
                ),
            ),
        )

        let operations = try await outbox.operations(for: scope)
        let setting = try #require(operations.first {
            $0.id == intent.settingOperationID
        })
        #expect(setting.state == .completed)
        guard case .updateSettings(let settingConfiguration, let settingRevision)
                = setting.kind else {
            Issue.record("expected the resolved settings operation")
            return
        }
        #expect(settingConfiguration == observed)
        #expect(settingRevision == "revision-observed")

        let queued = try #require(operations.first { $0.id == message.operationID })
        guard case .sendMessage(_, let snapshot, let revision, _, _, _) = queued.kind else {
            Issue.record("expected the bound message")
            return
        }
        #expect(snapshot == observed)
        #expect(revision == "revision-observed")
        #expect(queued.state == .ready)

        let prepared = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        #expect(prepared.id == message.operationID)
        guard case .sendMessage(_, let preparedSnapshot, let preparedRevision, _, _, _)
            = prepared.kind else {
            Issue.record("expected the unlocked message")
            return
        }
        #expect(preparedSnapshot == observed)
        #expect(preparedRevision == "revision-observed")
    }

    @Test("a stale permission conflict retries the local intent at the observed revision")
    func stalePermissionRevisionRequiresExplicitRetry() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let local = configuration(permission: "workspace-write")
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: local,
            expectedRevision: "revision-stale",
        )
        _ = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )
        try await outbox.recordHostResult(
            scope: scope,
            operationID: intent.settingOperationID,
            result: .conflict(
                SessionOperationConflict(
                    reason: "SETTINGS_CONFLICT",
                    expectedRevision: "revision-stale",
                    observedRevision: "revision-current",
                    expectedConfiguration: local,
                    observedConfiguration: local,
                ),
            ),
        )

        let resolved = try await outbox.resolvePermissionAction(
            scope: scope,
            operationID: intent.settingOperationID,
            action: .keepLocalAtObservedRevision("revision-current"),
        )
        guard case .updateSettings(let configuration, let revision) = resolved.kind else {
            Issue.record("expected a retryable settings operation")
            return
        }
        #expect(configuration == local)
        #expect(revision == "revision-current")
        #expect(resolved.state == .ready)
    }

    @Test("a lost response becomes query-only and survives restart")
    func responseLossRequiresQuery() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: configuration(),
        )
        let first = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )
        #expect(first.state == .submitting)
        #expect(first.submissionCount == 1)

        try await outbox.recordHostResult(
            scope: scope,
            operationID: intent.settingOperationID,
            result: .responseLost,
        )

        let reopened = try await makeOutbox(storage: storage)
        let operations = try await reopened.operations(for: scope)
        #expect(
            operations.first { $0.id == intent.settingOperationID }?.state
                == .awaitingQuery,
        )
        await #expect(throws: SessionOperationOutboxError.responsePending) {
            try await reopened.prepareSubmission(
                scope: scope,
                operationID: intent.settingOperationID,
            )
        }
    }

    @Test("model and permission conflicts use one field direction across the chain")
    func settingsConflictCascades() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let expected = configuration(model: "model-a", permission: "workspace-write")
        let observed = configuration(model: "model-b", permission: "read-only")
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: expected,
            expectedRevision: "revision-a",
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "conflicting settings",
            expectedRevision: "revision-a",
            expectedTurnConfig: expected,
        )
        _ = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )

        let conflict = SessionOperationConflict(
            reason: "settings advanced",
            expectedRevision: "revision-a",
            observedRevision: "revision-b",
            expectedConfiguration: expected,
            observedConfiguration: observed,
        )
        try await outbox.recordHostResult(
            scope: scope,
            operationID: intent.settingOperationID,
            result: .conflict(conflict),
        )

        let operations = try await outbox.operations(for: scope)
        let setting = try #require(operations.first {
            $0.id == intent.settingOperationID
        })
        let queuedMessage = try #require(operations.first {
            $0.id == message.operationID
        })
        guard case .conflict(let settingConflict) = setting.state,
              case .conflict(let messageConflict) = queuedMessage.state else {
            Issue.record("both setting and bound message must expose the conflict")
            return
        }
        #expect(settingConflict == messageConflict)
        #expect(settingConflict.expectedRevision == "revision-a")
        #expect(settingConflict.observedRevision == "revision-b")
        #expect(settingConflict.expectedConfiguration?.model == expected.model)
        #expect(settingConflict.expectedConfiguration?.permissionPreset == "workspace-write")
        #expect(settingConflict.observedConfiguration?.model == observed.model)
        #expect(settingConflict.observedConfiguration?.permissionPreset == "read-only")
    }

    @Test("an unsubmitted message needs explicit acknowledgement after 24 hours")
    func staleMessageNeedsConfirmation() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let selected = configuration()
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: selected,
        )
        _ = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
        )
        _ = try await outbox.recordSettingsCompletion(
            scope: scope,
            operationID: intent.settingOperationID,
            configuration: selected,
            revision: "revision-confirmed",
        )

        let message = try await outbox.queueMessage(
            scope: scope,
            text: "later",
            expectedRevision: "revision-1",
            expectedTurnConfig: selected,
        )
        let afterOneDay = base.addingTimeInterval(
            SessionOperationOutbox.staleUnsubmittedInterval,
        )
        let stale = try await outbox.recoverUnsubmitted(now: afterOneDay)
        #expect(stale == [message.operationID])

        let operations = try await outbox.operations(for: scope)
        #expect(
            operations.first { $0.id == message.operationID }?.state
                == .awaitingConfirmation(.unsubmittedLongerThan24Hours),
        )
        await #expect(throws: SessionOperationOutboxError.confirmationRequired) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
                now: afterOneDay,
            )
        }

        _ = try await outbox.confirmUnsubmitted(
            scope: scope,
            operationID: message.operationID,
            now: afterOneDay,
        )
        let submitted = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
            now: afterOneDay,
        )
        #expect(submitted.state == .submitting)
    }

    @Test("the 24 hour gate never freezes settings or bypasses message dependencies")
    func staleGateAppliesOnlyToMessages() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let selected = configuration()
        let intent = try await outbox.recordSelection(
            scope: scope,
            configuration: selected,
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "waits for settings",
            expectedRevision: "revision-1",
            expectedTurnConfig: selected,
        )
        let afterOneDay = base.addingTimeInterval(
            SessionOperationOutbox.staleUnsubmittedInterval,
        )

        let stale = try await outbox.recoverUnsubmitted(now: afterOneDay)
        #expect(stale == [message.operationID])

        await #expect(throws: SessionOperationOutboxError.confirmationRequired) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
                now: afterOneDay,
            )
        }
        _ = try await outbox.confirmUnsubmitted(
            scope: scope,
            operationID: message.operationID,
            now: afterOneDay,
        )
        await #expect(
            throws: SessionOperationOutboxError.dependencyNotComplete(
                intent.settingOperationID,
            ),
        ) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
                now: afterOneDay,
            )
        }

        let setting = try await outbox.prepareSubmission(
            scope: scope,
            operationID: intent.settingOperationID,
            now: afterOneDay,
        )
        #expect(setting.state == .submitting)
    }

    @Test("cancel keeps the exact message text as an editable draft")
    func cancelRestoresDraft() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let scope = scope()
        let selected = configuration()
        _ = try await outbox.recordSelection(
            scope: scope,
            configuration: selected,
        )
        let message = try await outbox.queueMessage(
            scope: scope,
            text: "keep this exact prompt",
            expectedRevision: "revision-1",
            expectedTurnConfig: selected,
        )

        let canceled = try await outbox.cancel(
            scope: scope,
            operationID: message.operationID,
        )
        #expect(canceled.state == .canceled)
        #expect(try await outbox.draft(for: scope)?.text == "keep this exact prompt")

        await #expect(throws: SessionOperationOutboxError.terminalOperation) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
            )
        }
    }

    @Test("an operation cannot receive a result from another scope")
    func scopeCannotChangeTarget() async throws {
        let storage = TestStorage()
        let outbox = try await makeOutbox(storage: storage)
        let firstScope = scope("session-a")
        let secondScope = scope("session-b")
        let intent = try await outbox.recordSelection(
            scope: firstScope,
            configuration: configuration(),
        )
        _ = try await outbox.prepareSubmission(
            scope: firstScope,
            operationID: intent.settingOperationID,
        )

        await #expect(throws: SessionOperationOutboxError.scopeMismatch) {
            try await outbox.recordHostResult(
                scope: secondScope,
                operationID: intent.settingOperationID,
                result: .responseLost,
            )
        }
        let operations = try await outbox.operations(for: firstScope)
        #expect(
            operations.first { $0.id == intent.settingOperationID }?.state
                == .submitting,
        )
    }
}
