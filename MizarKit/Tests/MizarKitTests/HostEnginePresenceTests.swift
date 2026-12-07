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
}
