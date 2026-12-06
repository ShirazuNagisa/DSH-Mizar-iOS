//
//  SessionQueueRunnerTests.swift
//  DSH-MizarTests
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Session queue runner")
struct SessionQueueRunnerTests {
    private actor FakeRPC: SessionQueueRPC {
        private(set) var calls: [String] = []
        private(set) var payloads: [(String, JSONValue?)] = []
        let dispatchResponse: JSONValue
        let statusResponse: JSONValue
        let createResponse: JSONValue?

        init(
            dispatchResponse: JSONValue,
            statusResponse: JSONValue,
            createResponse: JSONValue? = nil,
        ) {
            self.dispatchResponse = dispatchResponse
            self.statusResponse = statusResponse
            self.createResponse = createResponse
        }

        func request(
            _ method: String,
            _ payload: JSONValue?,
        ) async throws -> JSONValue? {
            calls.append(method)
            payloads.append((method, payload))
            let operationID = payload?["operationId"]?.stringValue
            switch method {
            case "session.queue.dispatch":
                return Self.withOperationID(operationID, in: dispatchResponse)
            case "session.operation.status":
                return Self.withOperationID(operationID, in: statusResponse)
            case "session.create":
                guard let createResponse else {
                    throw MizarError(
                        code: "NOT_IMPLEMENTED",
                        message: "unexpected fake create",
                    )
                }
                return Self.withOperationID(operationID, in: createResponse)
            default:
                throw MizarError(
                    code: "NOT_IMPLEMENTED",
                    message: "unexpected fake call \(method)",
                )
            }
        }

        private static func withOperationID(
            _ operationID: String?,
            in value: JSONValue,
        ) -> JSONValue {
            guard let operationID,
                  case .object(var fields) = value else {
                return value
            }
            fields["operationId"] = .string(operationID)
            return .object(fields)
        }
    }

    private func scope() -> RemoteSessionScope {
        let agent = RemoteAgentScope.selfHosted(
            origin: "https://relay.example",
            hostId: "welcome-host",
            agentId: "codex-cli",
        )!
        return RemoteSessionScope(agent: agent, sessionId: "session-1")
    }

    private func setup() async throws -> (
        SessionSettingsController,
        SessionQueueRunner,
        RemoteSessionScope,
        URL
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-queue-runner-\(UUID().uuidString)")
        let controller = SessionSettingsController(
            outbox: SessionOperationOutbox(
                fileURL: directory.appendingPathComponent("outbox.json"),
            ),
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        let scope = scope()
        await controller.focus(scope: scope)
        let configuration = SessionTurnConfiguration(
            model: ModelSelection(
                provider: "provider-a",
                model: "model-a",
                reasoningEffort: "high",
            ),
            permissionPreset: "workspace-write",
        )
        _ = try await controller.enqueueMessage(
            scope: scope,
            text: "run once",
            expectedRevision: "revision-1",
            expectedTurnConfig: configuration,
        )
        return (
            controller,
            SessionQueueRunner(controller: controller),
            scope,
            directory
        )
    }

    @Test("dispatch persists, then status supplies the proven turn id")
    func dispatchThenQuery() async throws {
        let (_, runner, scope, directory) = try await setup()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeRPC(
            dispatchResponse: .object([
                "operationId": .string("queue-1"),
                "sessionId": .string("session-1"),
                "status": .string("running"),
            ]),
            statusResponse: .object([
                "operationId": .string("queue-1"),
                "status": .string("completed"),
                "turnId": .string("turn-1"),
            ]),
        )

        let first = await runner.run(
            scope: scope,
            rpc: fake,
            settingsCapability: .supported,
            queueCapability: .supported,
        )
        #expect(first == .accepted(operationID: first.operationID!, turnId: nil))
        let afterDispatch = await fake.calls
        #expect(afterDispatch == ["session.queue.dispatch"])

        let second = await runner.run(
            scope: scope,
            rpc: fake,
            settingsCapability: .supported,
            queueCapability: .supported,
        )
        #expect(second == .accepted(operationID: first.operationID!, turnId: "turn-1"))
        let afterQuery = await fake.calls
        #expect(afterQuery == ["session.queue.dispatch", "session.operation.status"])
        #expect(!afterQuery.contains("session.prompt"))
    }

    @Test("an unknown result becomes query-only and is never dispatched twice")
    func unknownNeverRedispatches() async throws {
        let (_, runner, scope, directory) = try await setup()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeRPC(
            dispatchResponse: .object([
                "operationId": .string("queue-1"),
                "status": .string("unknown"),
            ]),
            statusResponse: .object([
                "operationId": .string("queue-1"),
                "status": .string("unknown"),
            ]),
        )

        let first = await runner.run(
            scope: scope,
            rpc: fake,
            settingsCapability: .supported,
            queueCapability: .supported,
        )
        let operationID = first.operationID!
        #expect(first == .queryOnly(operationID))

        let second = await runner.run(
            scope: scope,
            rpc: fake,
            settingsCapability: .supported,
            queueCapability: .supported,
        )
        #expect(second == .queryOnly(operationID))
        let calls = await fake.calls
        #expect(calls == ["session.queue.dispatch", "session.operation.status"])
    }

    @Test("unproven queue capability fails closed without dispatch")
    func unknownCapabilityFailsClosed() async throws {
        let (_, runner, scope, directory) = try await setup()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeRPC(
            dispatchResponse: .object(["status": .string("running")]),
            statusResponse: .object(["status": .string("unknown")]),
        )

        let outcome = await runner.run(
            scope: scope,
            rpc: fake,
            settingsCapability: .supported,
            queueCapability: .unknown,
        )
        guard case .unsupported(_, let code) = outcome else {
            Issue.record("unknown queue capability must not dispatch")
            return
        }
        #expect(code == "SESSION_QUEUE_UNPROVEN")
        let calls = await fake.calls
        #expect(calls.isEmpty)
    }

    @Test("a lost create response is recovered by original id after cold relaunch")
    func coldRelaunchQueriesAndBindsOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-create-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = scope()
        let configuration = SessionTurnConfiguration(
            model: ModelSelection(
                provider: "provider-a",
                model: "model-a",
                reasoningEffort: "high",
            ),
            permissionPreset: nil,
        )
        let first = SessionSettingsController(
            outbox: SessionOperationOutbox(
                fileURL: directory.appendingPathComponent("outbox.json"),
            ),
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        let draft = try await first.beginSessionDraft(
            agent: scope.agent,
            text: "first prompt",
            configuration: configuration,
            workspacePath: "/tmp/project",
        )
        let createID = try #require(draft.createOperationID)
        _ = try await first.prepareCreateOperation(
            draftScope: draft.scope,
            operationID: createID,
        )
        try await first.recordCreateResult(
            scope: draft.scope,
            operationID: createID,
            result: .responseLost,
        )

        let restarted = SessionSettingsController(
            outbox: SessionOperationOutbox(
                fileURL: directory.appendingPathComponent("outbox.json"),
            ),
            cache: ScopedSessionSettingsCache(
                fileURL: directory.appendingPathComponent("cache.json"),
            ),
        )
        let runner = SessionCreateRecoveryRunner(controller: restarted)
        let fake = FakeRPC(
            dispatchResponse: .null,
            statusResponse: .object([
                "status": .string("completed"),
                "sessionId": .string("session-recovered"),
            ]),
        )

        let outcome = await runner.run(
            agent: scope.agent,
            engineId: "codex",
            rpc: fake,
        )
        guard case .recovered(let recovered, let target) = outcome else {
            Issue.record("expected the submitted create to recover")
            return
        }
        #expect(target.sessionId == "session-recovered")
        #expect(recovered.scope == target)
        #expect(recovered.text == "first prompt")
        #expect(recovered.workspacePath == "/tmp/project")
        await restarted.focus(scope: target)
        #expect(restarted.enqueueConfiguration == configuration)

        let second = await runner.run(
            agent: scope.agent,
            engineId: "codex",
            rpc: fake,
        )
        #expect(second == .noWork)
    }

    @Test("status unknown stays query-only and does not replay create")
    func coldRelaunchUnknownDoesNotReplay() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-create-replay-\(UUID().uuidString)")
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
        let draft = try await controller.beginSessionDraft(
            agent: scope.agent,
            text: "retry safely",
            configuration: SessionTurnConfiguration(),
            workspacePath: "/tmp/project",
        )
        let createID = try #require(draft.createOperationID)
        _ = try await controller.prepareCreateOperation(
            draftScope: draft.scope,
            operationID: createID,
        )
        try await controller.recordCreateResult(
            scope: draft.scope,
            operationID: createID,
            result: .responseLost,
        )
        let fake = FakeRPC(
            dispatchResponse: .null,
            statusResponse: .object([
                "status": .string("unknown"),
            ]),
        )
        let runner = SessionCreateRecoveryRunner(controller: controller)

        let outcome = await runner.run(
            agent: scope.agent,
            engineId: "codex",
            rpc: fake,
        )
        #expect(outcome == .waiting(draft.id))
        let calls = await fake.calls
        #expect(calls == ["session.operation.status"])
    }

    @Test("authoritative notReceived replays once with the original scope and engine")
    func coldRelaunchNotReceivedReplaysSafely() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-create-not-received-\(UUID().uuidString)")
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
        let draft = try await controller.beginSessionDraft(
            agent: scope.agent,
            text: "retry after proof",
            configuration: SessionTurnConfiguration(),
            workspacePath: "/tmp/project",
        )
        let createID = try #require(draft.createOperationID)
        _ = try await controller.prepareCreateOperation(
            draftScope: draft.scope,
            operationID: createID,
        )
        try await controller.recordCreateResult(
            scope: draft.scope,
            operationID: createID,
            result: .responseLost,
        )
        let fake = FakeRPC(
            dispatchResponse: .null,
            statusResponse: .object([
                "operationId": .string(createID.rawValue),
                "status": .string("notReceived"),
            ]),
            createResponse: .object([
                "operationId": .string(createID.rawValue),
                "status": .string("completed"),
                "sessionId": .string("session-after-proof"),
            ]),
        )
        let runner = SessionCreateRecoveryRunner(controller: controller)

        let outcome = await runner.run(
            agent: scope.agent,
            engineId: "codex-cli",
            rpc: fake,
        )
        guard case .recovered(let recovered, _) = outcome else {
            Issue.record("explicit notReceived did not recover")
            return
        }
        #expect(recovered.scope.sessionId == "session-after-proof")

        let calls = await fake.calls
        #expect(calls == ["session.operation.status", "session.create"])
        let payloads = await fake.payloads
        let createPayload = try #require(
            payloads.last(where: { $0.0 == "session.create" })?.1,
        )
        #expect(createPayload["operationId"]?.stringValue == createID.rawValue)
        #expect(createPayload["cwd"]?.stringValue == "/tmp/project")
        #expect(createPayload["engineId"]?.stringValue == "codex-cli")

        let rerun = await runner.run(
            agent: scope.agent,
            engineId: "codex-cli",
            rpc: fake,
        )
        #expect(rerun == .noWork)
    }

    @Test("an unsubmitted ready draft is not recovered as a submitted create")
    func readyDraftStaysLocal() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-create-ready-\(UUID().uuidString)")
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
        _ = try await controller.beginSessionDraft(
            agent: scope.agent,
            text: "still local",
            configuration: SessionTurnConfiguration(),
            workspacePath: "/tmp/project",
        )
        let fake = FakeRPC(
            dispatchResponse: .null,
            statusResponse: .object([
                "status": .string("completed"),
                "sessionId": .string("must-not-bind"),
            ]),
        )
        let runner = SessionCreateRecoveryRunner(controller: controller)

        let outcome = await runner.run(
            agent: scope.agent,
            engineId: "codex",
            rpc: fake,
        )
        #expect(outcome == .noWork)
        let calls = await fake.calls
        #expect(calls.isEmpty)
    }
}

private extension SessionQueueRunOutcome {
    var operationID: SessionOperationID? {
        switch self {
        case .waiting(let id), .queryOnly(let id):
            id
        case .accepted(let id, _), .rejected(let id, _):
            id
        case .unsupported(let id, _):
            id
        case .noWork, .deferred:
            nil
        }
    }
}
