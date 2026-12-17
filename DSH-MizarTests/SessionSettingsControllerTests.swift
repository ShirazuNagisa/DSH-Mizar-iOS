//
//  SessionSettingsControllerTests.swift
//  DSH-MizarTests
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Session settings controller wire")
struct SessionSettingsControllerTests {
    private func scope() -> RemoteSessionScope {
        let agent = RemoteAgentScope.selfHosted(
            origin: "https://relay.example",
            hostId: "welcome-host",
            agentId: "claude-cli",
        )!
        return RemoteSessionScope(agent: agent, sessionId: "session-1")
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-settings-controller-\(UUID().uuidString)")
    }

    private func configuration(
        permission: String,
    ) -> SessionTurnConfiguration {
        SessionTurnConfiguration(
            model: ModelSelection(
                provider: "provider-a",
                model: "model-a",
                reasoningEffort: "high",
            ),
            permissionPreset: permission,
        )
    }

    nonisolated private static func settingsGet(
        scope: RemoteSessionScope,
        configuration: SessionTurnConfiguration,
        revision: String,
        permissionGeneration: String?,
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
        var fields: [String: JSONValue] = [
            "sessionId": .string(scope.sessionId),
            "revision": .string(revision),
            "configuration": .object([
                "model": model,
                "permissionPreset": configuration.permissionPreset
                    .map(JSONValue.string) ?? .null,
            ]),
        ]
        if let permissionGeneration {
            fields["permissionGeneration"] = .string(permissionGeneration)
        }
        return .object(fields)
    }

    @Test("authority GET works without a pending operation and keeps revision as a string")
    func authorityGetWithoutPendingOperation() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope()
        let controller = SessionSettingsController(
            outbox: SessionOperationOutbox(
                fileURL: directory.appendingPathComponent("outbox.json"),
            ),
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        await controller.focus(scope: scope)

        let rpc = SessionSettingsRPC { method, _ in
            #expect(method == SessionSettingsWireMethod.get)
            return .object([
                "sessionId": .string(scope.sessionId),
                "revision": .string("18446744073709551615"),
                "configuration": .object([
                    "model": .object([
                        "provider": .string("provider-a"),
                        "model": .string("model-a"),
                        "reasoningEffort": .string("high"),
                    ]),
                    "permissionPreset": .string("workspace-write"),
                ]),
            ])
        }

        let adopted = await controller.refreshFromAuthority(
            scope: scope,
            rpc: rpc,
            supportsSettingsV1: true,
        )
        #expect(adopted)
        #expect(controller.confirmedRevision == "18446744073709551615")
        #expect(controller.confirmedConfiguration?.model?.model == "model-a")
        #expect(controller.confirmedConfiguration?.model?.reasoningEffort == "high")
        #expect(controller.confirmedConfiguration?.permissionPreset == "workspace-write")
        #expect(controller.pendingConfiguration == nil)
        #expect(controller.phase == .confirmed)
    }

    @Test("apply payload preserves the opaque decimal revision and optional model")
    func applyPayloadShape() throws {
        let scope = scope()
        let configuration = SessionTurnConfiguration(
            model: ModelSelection(
                provider: "provider-a",
                model: "model-a",
                reasoningEffort: "high",
            ),
            permissionPreset: "read-only",
        )
        let payload = try SessionSettingsController.applyPayload(
            operationID: SessionOperationID("operation-1"),
            scope: scope,
            expectedRevision: "900719925474099312345",
            configuration: configuration,
        )

        #expect(payload["operationId"]?.stringValue == "operation-1")
        #expect(payload["sessionId"]?.stringValue == "session-1")
        #expect(payload["expectedRevision"]?.stringValue == "900719925474099312345")
        #expect(
            payload["configuration"]?["model"]?["provider"]?.stringValue
                == "provider-a",
        )
        #expect(
            payload["configuration"]?["model"]?["reasoningEffort"]?.stringValue
                == "high",
        )
        #expect(
            payload["configuration"]?["permissionPreset"]?.stringValue
                == "read-only",
        )
    }

    @Test("an unresolved remote scope cannot fall through to the local legacy setter")
    func unresolvedRemoteNeverUsesLegacy() {
        let route = SessionSettingsSetterRoute(
            isLocalAgentMode: false,
            scope: nil,
        )
        #expect(route == .unavailableRemote)
    }

    @Test("pre-session operation status names the authenticated engine")
    func preSessionStatusPayload() throws {
        let payload = try #require(
            SessionSettingsController.operationStatusPayload(
                operationID: SessionOperationID("operation-1"),
                sessionId: nil,
                engineId: "codex",
            ),
        )
        #expect(payload["operationId"]?.stringValue == "operation-1")
        #expect(payload["sessionId"] == nil)
        #expect(payload["engineId"]?.stringValue == "codex")
    }

    @Test("a turn id is confirmed only by a completed operation receipt")
    func turnIdRequiresCompletionProof() throws {
        let running = try JSONValue.object([
            "operationId": .string("queue-1"),
            "status": .string("running"),
            "turnId": .string("turn-1"),
        ]).decoded(as: SessionOperationReceipt.self)
        #expect(running.confirmedTurnId == nil)

        let completed = try JSONValue.object([
            "operationId": .string("queue-1"),
            "status": .string("completed"),
            "turnId": .string("turn-1"),
        ]).decoded(as: SessionOperationReceipt.self)
        #expect(completed.confirmedTurnId == "turn-1")
    }

    @Test("an integer revision still decodes as revision text")
    func integerRevisionDecodesAsText() throws {
        let data = Data(
            #"{"operationId":"queue-1","status":"completed","turnId":"turn-1","acceptedRevision":0}"#
                .utf8,
        )
        let receipt = try JSONDecoder().decode(SessionOperationReceipt.self, from: data)
        #expect(receipt.acceptedRevision == "0")
        #expect(receipt.confirmedTurnId == "turn-1")

        let text = try JSONValue.object([
            "status": .string("running"),
            "revision": .string("12"),
        ]).decoded(as: SessionOperationReceipt.self)
        #expect(text.revision == "12")
        #expect(text.confirmedTurnId == nil)
    }

    @Test("a known permission downgrade pauses an older queued message")
    func knownDowngradePausesOlderMessage() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope()
        let outbox = SessionOperationOutbox(
            fileURL: directory.appendingPathComponent("outbox.json"),
        )
        let controller = SessionSettingsController(
            outbox: outbox,
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        await controller.focus(scope: scope)

        let high = configuration(permission: "danger-full-access")
        _ = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "danger-full-access",
            expectedRevision: "revision-1",
            permissionChange: .knownUpgrade,
        )
        let message = try await controller.enqueueMessage(
            scope: scope,
            text: "older high-permission work",
            expectedRevision: "revision-1",
            expectedTurnConfig: high,
        )
        let intent = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "workspace-write",
            expectedRevision: "revision-1",
            permissionChange: .knownDowngrade,
        )

        #expect(intent.permissionChange == .knownDowngrade)
        let operations = try await outbox.operations(for: scope)
        let queued = try #require(operations.first { $0.id == message.operationID })
        guard case .paused(.permissionDowngraded(
            expected: "danger-full-access",
            current: "workspace-write",
        )) = queued.state else {
            Issue.record("the older message must wait after a known downgrade")
            return
        }
    }

    @Test("an unclassified permission change stays pending verification")
    func unclassifiedChangeStaysPendingVerification() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope()
        let outbox = SessionOperationOutbox(
            fileURL: directory.appendingPathComponent("outbox.json"),
        )
        let controller = SessionSettingsController(
            outbox: outbox,
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        await controller.focus(scope: scope)

        _ = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "read-only",
            expectedRevision: "revision-1",
            permissionChange: .knownUpgrade,
        )
        let pending = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "danger-full-access",
            expectedRevision: "revision-1",
        )
        let message = try await controller.enqueueMessage(
            scope: scope,
            text: "widening needs review",
            expectedRevision: "revision-1",
            expectedTurnConfig: configuration(permission: "danger-full-access"),
        )

        #expect(pending.permissionChange == .pendingVerification)
        await #expect(
            throws: SessionOperationOutboxError.dependencyNotComplete(
                pending.settingOperationID,
            ),
        ) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
            )
        }
    }

    @Test("a same-permission update is unchanged and does not pause older work")
    func samePermissionDoesNotPause() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope()
        let outbox = SessionOperationOutbox(
            fileURL: directory.appendingPathComponent("outbox.json"),
        )
        let controller = SessionSettingsController(
            outbox: outbox,
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        await controller.focus(scope: scope)

        let high = configuration(permission: "danger-full-access")
        _ = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "danger-full-access",
            expectedRevision: "revision-1",
            permissionChange: .knownUpgrade,
        )
        let message = try await controller.enqueueMessage(
            scope: scope,
            text: "same permission work",
            expectedRevision: "revision-1",
            expectedTurnConfig: high,
        )
        let intent = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "danger-full-access",
            expectedRevision: "revision-1",
        )

        #expect(intent.permissionChange == .unchanged)
        let operations = try await outbox.operations(for: scope)
        #expect(
            operations.first { $0.id == message.operationID }?.state == .ready,
        )
    }

    @Test("only an exact fresh generation and revision unlocks a paused message")
    func exactFreshReceiptUnlocks() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope()
        let outbox = SessionOperationOutbox(
            fileURL: directory.appendingPathComponent("outbox.json"),
        )
        let controller = SessionSettingsController(
            outbox: outbox,
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        await controller.focus(scope: scope)

        let pending = try await controller.recordPermissionSelection(
            scope: scope,
            permissionPreset: "danger-full-access",
            expectedRevision: "revision-local",
            permissionChange: .pendingVerification,
        )
        let message = try await controller.enqueueMessage(
            scope: scope,
            text: "offline permission widening",
            expectedRevision: "revision-local",
            expectedTurnConfig: configuration(permission: "danger-full-access"),
        )
        let observedConfiguration = configuration(permission: "workspace-write")
        let missingGenerationRPC = SessionSettingsRPC { _, _ in
            Self.settingsGet(
                scope: scope,
                configuration: observedConfiguration,
                revision: "revision-observed",
                permissionGeneration: nil,
            )
        }
        let missingGeneration = await controller.observePendingPermission(
            scope: scope,
            operationID: message.operationID,
            rpc: missingGenerationRPC,
        )
        #expect(missingGeneration == nil)

        let exactRPC = SessionSettingsRPC { method, _ in
            #expect(method == SessionSettingsWireMethod.get)
            return Self.settingsGet(
                scope: scope,
                configuration: observedConfiguration,
                revision: "revision-observed",
                permissionGeneration: "permission-generation-2",
            )
        }
        let fetched = await controller.observePendingPermission(
            scope: scope,
            operationID: message.operationID,
            rpc: exactRPC,
        )
        let observation = try #require(fetched)
        #expect(observation.resolutionOperationID == pending.settingOperationID)
        #expect(observation.observed.revision == "revision-observed")
        #expect(observation.observed.permissionGeneration == "permission-generation-2")
        #expect(
            observation.observed.configuration == observedConfiguration,
        )

        let stale = SessionObservedSettings(
            configuration: observedConfiguration,
            revision: "revision-observed",
            permissionGeneration: "permission-generation-stale",
        )
        await #expect(
            throws: SessionOperationOutboxError.invalidPermissionVerification,
        ) {
            try await controller.resolvePermissionAction(
                scope: scope,
                operationID: message.operationID,
                action: .acceptObserved(stale),
                rpc: exactRPC,
            )
        }
        await #expect(
            throws: SessionOperationOutboxError.dependencyNotComplete(
                pending.settingOperationID,
            ),
        ) {
            try await outbox.prepareSubmission(
                scope: scope,
                operationID: message.operationID,
            )
        }

        let resolved = try await controller.resolvePermissionAction(
            scope: scope,
            operationID: message.operationID,
            action: .acceptObserved(observation.observed),
            rpc: exactRPC,
        )
        #expect(resolved.id == pending.settingOperationID)
        let prepared = try await outbox.prepareSubmission(
            scope: scope,
            operationID: message.operationID,
        )
        #expect(prepared.id == message.operationID)
    }
}
