import Foundation
import Testing
@testable import MizarKit

@Suite("Host engine presence")
struct HostEnginePresenceTests {
    @Test("host.info decodes the bridge fields the lamp reads")
    func decodesBridgeFields() throws {
        let json = """
        {
          "id": "claude",
          "label": "Claude Code",
          "connected": true,
          "engaged": true,
          "available": true,
          "configured": true,
          "detail": "Claude Code hooks are installed"
        }
        """.data(using: .utf8)!
        let engine = try JSONDecoder().decode(HostEngine.self, from: json)
        #expect(engine.connected == true)
        #expect(engine.engaged == true)
        #expect(engine.available == true)
        #expect(engine.configured == true)
    }

    @Test("an engine_status event's capabilities do not break the lamp decode")
    func decodesEngineStatusCapabilities() throws {
        let json = """
        {"id":"claude","label":"Claude Code","connected":true,"engaged":true,
         "available":true,"configured":true,"detail":"hooks",
         "capabilities":{"attachments":true,"filePreview":true,"models":false}}
        """.data(using: .utf8)!
        let engine = try JSONDecoder().decode(HostEngine.self, from: json)
        #expect(engine.engaged == true)
        #expect(engine.capabilities?.settings == nil)
        #expect(engine.capabilities?.queue == nil)
    }

    @Test("an older host's row omits the bridge fields without failing")
    func oldHostOmitsBridgeFields() throws {
        let json = """
        {"id":"dsh","label":"DSH","connected":true}
        """.data(using: .utf8)!
        let engine = try JSONDecoder().decode(HostEngine.self, from: json)
        #expect(engine.connected == true)
        #expect(engine.engaged == nil)
        #expect(engine.available == nil)
        #expect(engine.configured == nil)
    }

    @Test("a live engine_status frame decodes without waiting for host.info")
    func decodesLiveEngineStatusFrame() throws {
        // Captured from the desktop WebSocket cross-check on 2026-12-14.
        let json = """
        {"type":"event","v":1,"event":"engine_status","data":{"status":{"available":true,"capabilities":{"activity":false,"archive":false,"attachments":false,"balance":false,"file_preview":false,"fork":false,"models":false,"permissions":false},"configured":true,"connected":true,"detail":"cross-check connected","engaged":true,"engine":"codex","sessions":0}}}
        """.data(using: .utf8)!
        let frame = try JSONDecoder().decode(ServerFrame.self, from: json)
        guard case .event("engine_status", let data) = frame else {
            Issue.record("expected an engine_status event")
            return
        }
        let event = try data.decoded(as: HostEngineStatusEvent.self)
        #expect(event.status.engine == "codex")
        #expect(event.status.engaged == true)
        #expect(event.status.capabilities?.attachments == false)
        #expect(event.status.sessions == 0)
    }

    @Test("engine_status decodes every engine and the legacy id spelling")
    func decodesEveryEngineAndLegacyID() throws {
        for id in ["dsh", "claude", "codex", "opencode", "grok", "antigravity"] {
            let current = try sessionStatus(
                id: id,
                key: "engine",
                engaged: true,
                attachments: true,
            )
            let legacy = try sessionStatus(
                id: id,
                key: "id",
                engaged: false,
                attachments: false,
            )
            #expect(current.status.id == id)
            #expect(current.status.engaged == true)
            #expect(current.status.capabilities?.attachments == true)
            #expect(legacy.status.id == id)
            #expect(legacy.status.engaged == false)
        }
    }

    @Test("an unknown engine decodes for a client newer than this build")
    func decodesUnknownEngine() throws {
        let event = try sessionStatus(
            id: "future-agent",
            key: "engine",
            engaged: true,
            attachments: true,
        )
        #expect(event.status.id == "future-agent")
    }

    @Test("events merge over snapshots without losing snapshot-only fields")
    func mergesEventAndSnapshotFields() throws {
        let readCapabilities = SessionFeatureCapabilityDeclarations(
            settings: SessionFeatureCapabilityDeclaration(supported: true),
            queue: SessionFeatureCapabilityDeclaration(supported: false),
        )
        let snapshot = HostEngine(
            id: "claude",
            label: "Claude Code",
            connected: true,
            engaged: true,
            available: true,
            configured: true,
            detail: "snapshot",
            attachments: true,
            capabilities: readCapabilities,
        )
        var presence = HostEnginePresenceState()
        let token = presence.beginSnapshot()
        presence.applySnapshot([snapshot], startedAt: token)

        let offline = try sessionStatus(
            id: "claude",
            key: "engine",
            engaged: false,
            attachments: false,
        )
        let mergedOffline = presence.apply(offline)
        #expect(mergedOffline.label == "Claude Code")
        #expect(mergedOffline.engaged == false)
        #expect(mergedOffline.attachments == false)
        #expect(mergedOffline.capabilities == readCapabilities)

        _ = presence.apply(offline)
        let online = try sessionStatus(
            id: "claude",
            key: "id",
            engaged: true,
            attachments: true,
        )
        let mergedOnline = presence.apply(online)
        #expect(mergedOnline.engaged == true)
        #expect(mergedOnline.attachments == true)
        #expect(mergedOnline.label == "Claude Code")
    }

    @Test("a late snapshot cannot overwrite a newer event or hide a new engine")
    func ordersLateSnapshotBehindEvents() throws {
        var presence = HostEnginePresenceState()
        let started = presence.beginSnapshot()

        _ = presence.apply(try sessionStatus(
            id: "codex",
            key: "engine",
            engaged: true,
            attachments: false,
        ))
        _ = presence.apply(try sessionStatus(
            id: "opencode",
            key: "engine",
            engaged: true,
            attachments: true,
        ))

        presence.applySnapshot([
            HostEngine(
                id: "codex",
                label: "Codex",
                connected: false,
                engaged: false,
                available: true,
                configured: true,
                attachments: true,
            ),
        ], startedAt: started)

        let rows = Dictionary(uniqueKeysWithValues: presence.engines.map { ($0.id, $0) })
        #expect(rows["codex"]?.label == "Codex")
        #expect(rows["codex"]?.engaged == true)
        #expect(rows["codex"]?.attachments == false)
        #expect(rows["opencode"]?.engaged == true)

        let newer = presence.beginSnapshot()
        presence.applySnapshot([
            HostEngine(id: "codex", connected: false, engaged: false),
            HostEngine(id: "opencode", connected: true, engaged: false),
        ], startedAt: newer)
        let refreshed = Dictionary(
            uniqueKeysWithValues: presence.engines.map { ($0.id, $0) },
        )
        #expect(refreshed["codex"]?.engaged == false)
        #expect(refreshed["opencode"]?.engaged == false)

        presence.applySnapshot([
            HostEngine(id: "codex", connected: true, engaged: true),
        ], startedAt: started)
        let afterOldResult = Dictionary(
            uniqueKeysWithValues: presence.engines.map { ($0.id, $0) },
        )
        #expect(afterOldResult["codex"]?.engaged == false)
    }

    @Test("reset isolates a replacement connection from old presence and order")
    func resetIsolatesConnections() throws {
        var presence = HostEnginePresenceState()
        let oldSnapshot = presence.beginSnapshot()
        _ = presence.apply(try sessionStatus(
            id: "codex",
            key: "engine",
            engaged: true,
            attachments: true,
        ))

        presence.reset()
        #expect(presence.engines.isEmpty)

        let newSnapshot = presence.beginSnapshot()
        presence.applySnapshot([
            HostEngine(id: "codex", connected: true, engaged: false),
        ], startedAt: newSnapshot)
        presence.applySnapshot([
            HostEngine(id: "codex", connected: true, engaged: true),
        ], startedAt: oldSnapshot)
        #expect(presence.engines.first?.engaged == false)
    }

    private func sessionStatus(
        id: String,
        key: String,
        engaged: Bool,
        attachments: Bool,
    ) throws -> HostEngineStatusEvent {
        let json = """
        {"status":{"available":true,"capabilities":{"attachments":\(attachments)},
         "configured":true,"connected":true,"detail":"test","engaged":\(engaged),
         "\(key)":"\(id)","sessions":0}}
        """.data(using: .utf8)!
        return try JSONDecoder().decode(HostEngineStatusEvent.self, from: json)
    }
}
