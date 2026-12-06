//
//  AgentTargetScopeTests.swift
//  DSH-MizarTests
//

import Testing
@testable import DSH_Mizar

@Suite("Agent target scope")
struct AgentTargetScopeTests {
    @Test("engine and surface produce distinct durable scope keys")
    func engineAndSurfaceAreSeparate() {
        let claudeGUI = AgentTarget(engine: .claude, surface: .gui)
        let claudeCLI = AgentTarget(engine: .claude, surface: .cli)
        let codexCLI = AgentTarget(engine: .codex, surface: .cli)

        #expect(claudeGUI.id == "claude-gui")
        #expect(claudeCLI.id == "claude-cli")
        #expect(codexCLI.id == "codex-cli")
        #expect(claudeGUI.id != claudeCLI.id)
        #expect(claudeCLI.id != codexCLI.id)
    }

    @Test("an older target without a surface keeps the reliable engine fallback")
    func legacyTargetFallsBackToEngine() {
        #expect(AgentTarget(engine: .claude, surface: nil).id == "claude")
        #expect(AgentTarget(engine: .codex, surface: nil).id == "codex")
    }
}
