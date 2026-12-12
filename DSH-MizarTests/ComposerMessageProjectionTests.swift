//
//  ComposerMessageProjectionTests.swift
//  DSH-MizarTests
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@Suite("Composer message projection")
struct ComposerMessageProjectionTests {
    @Test("queued delivery stages distinguish local, unknown, waiting, and executed")
    func queuedDeliveryStages() {
        #expect(projection(.ready) == .savedLocally)
        #expect(projection(.submitting) == .sending)
        #expect(projection(.awaitingQuery) == .checking)
        #expect(projection(.accepted) == .waitingForDesktop)
        #expect(projection(.executing) == .waitingForDesktop)
        #expect(projection(.completed) == .completed)
    }

    @Test("permission and elapsed-time pauses have distinct user states")
    func queuedMessagePauses() {
        #expect(
            projection(.awaitingConfirmation(.unsubmittedLongerThan24Hours))
                == .confirmBeforeSending
        )
        #expect(
            projection(.paused(.permissionDowngraded(
                expected: "workspace-write",
                current: "read-only",
            ))) == .permissionReduced
        )
        #expect(
            projection(.paused(.permissionVerificationRequired))
                == .permissionReview
        )
    }

    @Test("unsupported engine is distinct from an unpublished capability")
    func engineAvailability() {
        #expect(
            ComposerEngineAvailability.resolve(
                isLocalAgent: false,
                sessionRow: nil,
            ) == .unknown
        )
        let unavailable = SessionRow(
            sessionId: "dsh:unavailable",
            updatedAt: 0,
            running: false,
            blank: false,
            agentAvailable: false,
            cwd: nil,
        )
        #expect(
            ComposerEngineAvailability.resolve(
                isLocalAgent: false,
                sessionRow: unavailable,
            ) == .unsupported
        )
        // DSH has no durable queue; that must not make the agent itself
        // unavailable. The same rule covers a session whose settings cannot be
        // read: text still sends, and the model/permission controls gate
        // themselves.
        let dsh = SessionRow(
            sessionId: "dsh:session-1",
            updatedAt: 0,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: nil,
        )
        #expect(
            ComposerEngineAvailability.resolve(
                isLocalAgent: false,
                sessionRow: dsh,
            ) == .available
        )
        #expect(
            ComposerEngineAvailability.resolve(
                isLocalAgent: true,
                sessionRow: nil,
            ) == .available
        )
    }

    @Test("attachments fail closed when queue or engine support is absent")
    func attachmentAvailability() {
        #expect(
            ComposerAttachmentAvailability.resolve(
                isLocalAgent: false,
                engine: .available,
                agentSupportsAttachments: nil,
                queueCapability: .hostMissing,
                advancedFeaturesUnlocked: true,
            ) == .hostQueueMissing
        )
        #expect(
            ComposerAttachmentAvailability.resolve(
                isLocalAgent: false,
                engine: .available,
                agentSupportsAttachments: nil,
                queueCapability: .unknown,
                advancedFeaturesUnlocked: true,
            ) == .queueUnknown
        )
        #expect(
            ComposerAttachmentAvailability.resolve(
                isLocalAgent: false,
                engine: .unsupported,
                agentSupportsAttachments: nil,
                queueCapability: .supported,
                advancedFeaturesUnlocked: true,
            ) == .engineUnsupported
        )
        #expect(
            ComposerAttachmentAvailability.resolve(
                isLocalAgent: false,
                engine: .available,
                agentSupportsAttachments: false,
                queueCapability: .supported,
                advancedFeaturesUnlocked: true,
            ) == .agentAttachmentsUnsupported
        )
        // DSH accepts images through session.prompt without a queue.
        #expect(
            ComposerAttachmentAvailability.resolve(
                isLocalAgent: false,
                engine: .available,
                agentSupportsAttachments: true,
                queueCapability: .agentUnsupported,
                advancedFeaturesUnlocked: true,
            ) == .available
        )
        #expect(
            ComposerAttachmentAvailability.resolve(
                isLocalAgent: false,
                engine: .available,
                agentSupportsAttachments: true,
                queueCapability: .agentUnsupported,
                advancedFeaturesUnlocked: false,
            ) == .paidAccountRequired
        )
    }

    @Test("a queued turn receipt requires a non-empty confirmed turn id")
    func confirmedTurnReceipt() {
        let operationID = SessionOperationID("operation-1")
        #expect(
            ConfirmedComposerTurnReceipt(
                operationID: operationID,
                turnID: nil,
            ) == nil
        )
        #expect(
            ConfirmedComposerTurnReceipt(
                operationID: operationID,
                turnID: "   ",
            ) == nil
        )
        let receipt = ConfirmedComposerTurnReceipt(
            operationID: operationID,
            turnID: "turn-17",
        )
        #expect(receipt?.turnID == "turn-17")
        #expect(receipt?.receipt.allowed == true)
    }

    private func projection(
        _ state: SessionOperationState,
    ) -> QueuedComposerMessageProjectionState {
        let agent = RemoteAgentScope.selfHosted(
            origin: "https://relay.example",
            hostId: "host-1",
            agentId: "codex-cli",
        )!
        let scope = RemoteSessionScope(agent: agent, sessionId: "session-1")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let operation = SessionQueuedOperation(
            id: SessionOperationID("operation-1"),
            scope: scope,
            kind: .sendMessage(
                text: "hello",
                snapshot: SessionTurnConfiguration(),
                expectedRevision: nil,
                expectedTurnConfig: SessionTurnConfiguration(),
                attachments: [],
                mode: .queue,
            ),
            dependsOn: [],
            createdAt: now,
            updatedAt: now,
            submissionCount: 0,
            state: state,
        )
        return QueuedComposerMessageProjectionState.resolve(operation)
    }
}
