//
//  ScopedSessionSettingsCacheTests.swift
//  MizarKitTests
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Scoped session settings cache")
struct ScopedSessionSettingsCacheTests {
    private func scope(
        origin: String = "https://relay-a.example",
        sessionId: String = "session-1",
    ) -> RemoteSessionScope {
        let agent = RemoteAgentScope.selfHosted(
            origin: origin,
            hostId: "host-1",
            agentId: "dsh",
        )!
        return RemoteSessionScope(agent: agent, sessionId: sessionId)
    }

    private func modelCatalog() throws -> ModelCatalog {
        let json = """
        {
          "default": {
            "provider": "provider-a",
            "model": "model-a",
            "reasoningEffort": "high"
          },
          "providers": [{
            "id": "provider-a",
            "name": "Provider A",
            "models": [{
              "id": "model-a",
              "name": "Model A",
              "efforts": [{
                "id": "high",
                "name": "High"
              }],
              "defaultEffort": "high"
            }]
          }],
          "failures": []
        }
        """
        return try JSONDecoder().decode(ModelCatalog.self, from: Data(json.utf8))
    }

    private func permissionCatalog() throws -> PermissionCatalog {
        let json = """
        {
          "options": [{
            "value": "workspace-write",
            "name": "Workspace write"
          }],
          "defaults": [{
            "value": "workspace-write",
            "name": "Workspace write"
          }],
          "defaultPreset": "workspace-write"
        }
        """
        return try JSONDecoder().decode(PermissionCatalog.self, from: Data(json.utf8))
    }

    private func fullStats() -> SessionStatsFrame {
        SessionStatsFrame(
            model: ModelSelectionPair(
                lastUsed: ModelSelection(
                    provider: "provider-a",
                    model: "model-a",
                    reasoningEffort: "high",
                ),
            ),
            permissionPreset: "workspace-write",
            title: "Known title",
        )
    }

    @Test("catalogues and stats survive restart and null fields do not erase them")
    func lastKnownRoundTrip() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("cache.json")
        let scope = scope()
        let cache = ScopedSessionSettingsCache(fileURL: file)

        _ = try await cache.record(
            scope: scope,
            modelCatalog: modelCatalog(),
            permissionCatalog: permissionCatalog(),
            stats: fullStats(),
            capabilities: SessionFeatureCapabilities(
                settings: .supported,
                queue: .unknown,
            ),
        )
        _ = try await cache.record(
            scope: scope,
            stats: SessionStatsFrame(title: nil),
        )

        let reopened = ScopedSessionSettingsCache(fileURL: file)
        let read = try #require(await reopened.snapshot(for: scope))
        #expect(read.modelCatalog?.providers.first?.models.first?.id == "model-a")
        #expect(read.permissionCatalog?.defaultPreset == "workspace-write")
        #expect(read.stats?.model?.lastUsed?.model == "model-a")
        #expect(read.stats?.permissionPreset == "workspace-write")
        #expect(read.stats?.title == "Known title")
        #expect(read.capabilities?.settings == .supported)
        #expect(read.capabilities?.queue == .unknown)
    }

    @Test("capability declarations separate old host, old agent and unknown")
    func capabilityResolution() {
        #expect(
            RemoteFeatureCapability.resolve(
                hostAdvertises: false,
                engineSupport: true,
            ) == .hostMissing,
        )
        #expect(
            RemoteFeatureCapability.resolve(
                hostAdvertises: true,
                engineSupport: false,
            ) == .agentUnsupported,
        )
        #expect(
            RemoteFeatureCapability.resolve(
                hostAdvertises: true,
                engineSupport: nil,
            ) == .unknown,
        )
    }

    @Test("an identical session under another canonical origin is another record")
    func canonicalOriginIsolation() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ScopedSessionSettingsCache(
            fileURL: directory.appendingPathComponent("cache.json"),
        )
        let first = scope(origin: "https://relay-a.example")
        let second = scope(origin: "https://relay-b.example")

        _ = try await cache.record(scope: first, stats: fullStats())
        #expect(try await cache.snapshot(for: second) == nil)
        #expect(try await cache.snapshot(for: first)?.stats?.title == "Known title")
    }

    @Test("removing one scope leaves another untouched")
    func removeScope() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mizar-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ScopedSessionSettingsCache(
            fileURL: directory.appendingPathComponent("cache.json"),
        )
        let first = scope(sessionId: "session-a")
        let second = scope(sessionId: "session-b")
        _ = try await cache.record(scope: first, stats: fullStats())
        _ = try await cache.record(scope: second, stats: fullStats())

        try await cache.remove(scope: first)
        #expect(try await cache.snapshot(for: first) == nil)
        #expect(try await cache.snapshot(for: second) != nil)
    }
}
