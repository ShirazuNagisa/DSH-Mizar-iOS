//
//  AgentTargetTests.swift
//  DSH-MizarTests
//
//  The phone's Agent picker has six destinations: DSH, CC GUI, CC CLI,
//  Codex GUI, Codex CLI and OpenCode. The host scopes by engine, so the
//  GUI/CLI bit is the phone's own filter over `SessionRow.source`.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
struct AgentTargetTests {
    @Test func thePickerHasSixDestinationsInOrder() {
        #expect(AgentTarget.all.map(\.title) == [
            "DSH", "CC GUI", "CC CLI", "Codex GUI", "Codex CLI", "OpenCode",
        ])
        #expect(AgentTarget.all.map(\.id) == [
            "dsh", "claude-gui", "claude-cli", "codex-gui", "codex-cli", "opencode",
        ])
        #expect(AgentTarget.all.count == 6)
    }

    @Test func dshAndOpenCodeAreEnginesWithNoSurface() {
        #expect(AgentTarget.all.filter { $0.surface == nil }.map(\.engine) == [.dsh, .opencode])
    }

    @Test func openCodeHasNoSurfaceAndIsAKnownAgentPrefix() {
        let opencode = AgentTarget(engine: .opencode, surface: nil)
        #expect(opencode.id == "opencode")
        #expect(opencode.surface == nil)
        #expect(opencode.isExperimental)
        #expect(!AgentEngine.opencode.hasSurfaces)
        #expect(AgentEngine.opencode.wireName == "opencode")
        // Only the coding agents with a GUI transcript split into two rows.
        #expect(AgentEngine.claude.hasSurfaces)
        #expect(AgentEngine.codex.hasSurfaces)
        #expect(WorkspaceCatalog.knownAgents.contains("opencode"))
        let session = SessionRow(
            sessionId: "opencode:s1", updatedAt: 1, running: false, blank: false,
            agentAvailable: true, cwd: "/tmp",
        )
        #expect(session.namedEngine == "opencode")
    }

    @Test func fiveTargetsAreMarkedExperimental() {
        #expect(AgentTarget.all.filter(\.isExperimental).count == 5)
        #expect(AgentTarget.all.first?.isExperimental == false)
        let gui = AgentTarget(engine: .claude, surface: .gui)
        #expect(gui.experimentalTitle.contains(gui.experimentalSuffix))
        #expect(gui.experimentalTitle.hasPrefix("CC GUI"))
        let opencode = AgentTarget(engine: .opencode, surface: nil)
        #expect(opencode.experimentalTitle.hasPrefix("OpenCode"))
        #expect(opencode.experimentalTitle.contains(opencode.experimentalSuffix))
    }

    @Test func sourceDecodesFromTheHostRow() throws {
        let json = """
        {"sessionId":"claude:s1","updatedAt":1,"running":false,"blank":false,
         "agentAvailable":true,"cwd":"/tmp","origin":null,
         "engine":"claude","source":"claude_desktop"}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(SessionRow.self, from: json)
        #expect(row.source == "claude_desktop")
        #expect(row.namedEngine == "claude")
    }

    @Test func theLampFollowsPersistentBridgeNotRunningTurns() {
        let target = AgentTarget(engine: .claude, surface: .cli)
        let bridged = HostEngine(
            id: "claude",
            label: "Claude Code",
            connected: true,
            engaged: true,
            available: true,
            configured: true,
        )
        #expect(AppModel.agentAvailable(target, presence: bridged, choices: [.claude]))
        let idleButUnbridged = HostEngine(
            id: "claude",
            label: "Claude Code",
            connected: true,
            engaged: false,
            available: true,
            configured: true,
        )
        #expect(!AppModel.agentAvailable(target, presence: idleButUnbridged, choices: [.claude]))
        let missing = HostEngine(
            id: "claude",
            label: "Claude Code",
            connected: false,
            engaged: false,
            available: false,
            configured: true,
        )
        #expect(!AppModel.agentAvailable(target, presence: missing, choices: [.claude]))
    }

    @Test func anOlderHostWithoutBridgeFieldsKeepsTheMembershipFallback() {
        let target = AgentTarget(engine: .claude, surface: .cli)
        let old = HostEngine(id: "claude", label: "Claude Code", connected: true)
        #expect(AppModel.agentAvailable(target, presence: old, choices: [.claude]))
        #expect(!AppModel.agentAvailable(target, presence: old, choices: [.dsh]))
    }

    @Test func guiAndCLISplitOneEnginesRows() {
        let rows = [
            SessionRow(
                sessionId: "claude:gui", updatedAt: 3, running: false, blank: false,
                agentAvailable: true, cwd: "/tmp", source: "claude_desktop",
            ),
            SessionRow(
                sessionId: "claude:cli", updatedAt: 2, running: false, blank: false,
                agentAvailable: true, cwd: "/tmp", source: nil,
            ),
            SessionRow(
                sessionId: "codex:gui", updatedAt: 1, running: false, blank: false,
                agentAvailable: true, cwd: "/tmp", source: "codex_desktop",
            ),
        ]
        #expect(AppModel.surfaced(rows, to: .gui).map(\.sessionId) == [
            "claude:gui", "codex:gui",
        ])
        #expect(AppModel.surfaced(rows, to: .cli).map(\.sessionId) == ["claude:cli"])
        #expect(AppModel.surfaced(rows, to: nil).count == 3)
    }

    @Test func disconnectedHostReportsEveryAgentOfflineAndStillSwitchesTargets() async throws {
        let hostId = "host-offline"
        let origin = "https://offline.example.test"
        let suite = "AgentTargetTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(storage: UserDefaultsSettingsStorage(defaults: defaults))
        settings.values.serverMode = .selfHosted
        settings.values.selfHostedOrigin = origin
        let model = AppModel(
            credentials: InMemoryCredentialStore(),
            conversations: InMemoryConversationCache(),
            index: InMemorySessionIndexStore(),
            settings: settings,
            accountStore: InMemoryAccountStore(),
        )
        RelayTier.setCustomOrigin(nil)
        defer { RelayTier.setCustomOrigin(nil) }
        let scope = try #require(RemoteAgentScope(
            serverMode: .selfHosted,
            canonicalOrigin: origin,
            hostId: hostId,
            agentId: "dsh",
        ))
        let snapshot = try #require(FirstScreenSnapshot(
            scope: scope,
            hostCapabilities: [],
            agents: [FirstScreenAgent(id: "dsh")],
            sessions: [],
            workspaces: [],
            usage: .unsupported,
            modelCatalog: nil,
            permissionsCatalog: nil,
            savedAt: Date(),
        ))
        let opened = await model.applyOnboardingFirstScreen(
            snapshot,
            host: PairedHost(
                hostId: hostId,
                hostName: "Mac",
                authority: nil,
                deviceId: hostId,
                deviceToken: "",
                baseURL: nil,
                engine: "dsh",
                knownEngines: ["dsh", "claude", "codex"],
            ),
        )
        try #require(opened)
        #expect(!model.isConnected)
        for target in AgentTarget.all {
            #expect(!model.isAgentAvailable(target))
        }
        let codexGUI = AgentTarget(engine: .codex, surface: .gui)
        await model.chooseAgent(codexGUI)
        #expect(model.agentTarget == codexGUI)
        #expect(model.browsingOfflineAgent)
        let codexCLI = AgentTarget(engine: .codex, surface: .cli)
        await model.chooseAgent(codexCLI)
        #expect(model.agentTarget == codexCLI)
    }
}
