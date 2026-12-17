import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
struct AgentSwitchCoordinatorTests {
    @Test func onlineOpenCodeUsesLocalHistoryOnlyWhenDSHIsKnownOffline() {
        func route(_ available: Bool?, account: Bool = true) -> AgentSwitchPolicy.Route {
            AgentSwitchPolicy.route(
                isOpenHost: true,
                isAccountHost: account,
                isSelfHosted: !account,
                currentEngine: .opencode,
                targetEngine: .dsh,
                targetAvailable: available,
            )
        }
        #expect(route(false) == .cachedDirectory)
        #expect(route(false, account: false) == .cachedDirectory)
        #expect(route(true) == .accountReconnect)
        #expect(route(nil) == .accountReconnect)
        #expect(route(nil, account: false) == .storedReconnect)
    }

    @Test func duplicateSwitchIsRejectedAndOldTicketCannotFinishTheNewOne() throws {
        let coordinator = AgentSwitchCoordinator()
        let codexGUI = AgentTarget(engine: .codex, surface: .gui)
        let first = try #require(coordinator.begin(codexGUI))

        #expect(coordinator.begin(AgentTarget(engine: .dsh, surface: nil)) == nil)
        #expect(coordinator.finish(first))
        #expect(!coordinator.finish(first))

        let second = try #require(coordinator.begin(codexGUI))
        #expect(!coordinator.isCurrent(first))
        #expect(!coordinator.finish(first))
        #expect(coordinator.isCurrent(second))
    }

    @Test func retryStartsOnlyAfterThePreviousTicketFinished() throws {
        let coordinator = AgentSwitchCoordinator()
        let target = AgentTarget(engine: .claude, surface: .cli)
        let first = try #require(coordinator.begin(target))
        #expect(coordinator.begin(target) == nil)
        #expect(coordinator.finish(first))

        let retry = try #require(coordinator.begin(target))
        #expect(retry.id > first.id)
        #expect(coordinator.isCurrent(retry))
    }

    @Test func accountRouteNeverFallsThroughWhenTheDirectoryHasNoRowYet() {
        #expect(
            AgentSwitchPolicy.isAccountPairing(
                isSelfHosted: false,
                deviceId: "account-device",
                hostId: "account-device",
                usesAccountRelay: true,
            ),
        )
        #expect(
            AgentSwitchPolicy.route(
                isOpenHost: true,
                isAccountHost: true,
                isSelfHosted: false,
                currentEngine: .dsh,
                targetEngine: .codex,
            ) == .accountReconnect,
        )
    }

    @Test func accountPairingRequiresOfficialOrDeveloperOriginAndMatchingDeviceId() {
        #expect(
            !AgentSwitchPolicy.isAccountPairing(
                isSelfHosted: false,
                deviceId: "manual-host",
                hostId: "canonical-host",
                usesAccountRelay: true,
            ),
        )
        #expect(
            !AgentSwitchPolicy.isAccountPairing(
                isSelfHosted: true,
                deviceId: "account-device",
                hostId: "account-device",
                usesAccountRelay: true,
            ),
        )
        #expect(
            !AgentSwitchPolicy.isAccountPairing(
                isSelfHosted: false,
                deviceId: "account-device",
                hostId: "account-device",
                usesAccountRelay: false,
            ),
        )
    }

    @Test func sameEngineSurfaceSharesTheSocket() {
        #expect(
            AgentSwitchPolicy.route(
                isOpenHost: true,
                isAccountHost: true,
                isSelfHosted: false,
                currentEngine: .codex,
                targetEngine: .codex,
            ) == .sameEngineSurface,
        )
    }

    @Test func storedHostStillRedialsWithoutAnAccountRoster() {
        #expect(
            AgentSwitchPolicy.route(
                isOpenHost: true,
                isAccountHost: false,
                isSelfHosted: false,
                currentEngine: .dsh,
                targetEngine: .claude,
            ) == .storedReconnect,
        )
    }

    @Test func hostScopeConfirmationDistinguishesMatchLegacyAndMismatch() {
        #expect(
            AgentSwitchPolicy.confirmation(engine: .codex, reported: "codex")
                == .matches,
        )
        #expect(
            AgentSwitchPolicy.confirmation(engine: .codex, reported: nil)
                == .legacyWithoutScope,
        )
        #expect(
            AgentSwitchPolicy.confirmation(engine: .codex, reported: "claude")
                == .mismatch,
        )
        #expect(
            AgentSwitchPolicy.confirmation(engine: .codex, reported: "unexpected")
                == .mismatch,
        )
    }

    @Test func surfaceSwitchFiltersTheCompleteDirectoryWithoutDroppingTheOtherSurfaceData() {
        let rows = [
            SessionRow(
                sessionId: "codex:gui",
                updatedAt: 2,
                running: false,
                blank: false,
                agentAvailable: true,
                cwd: "/tmp",
                source: "codex_desktop",
            ),
            SessionRow(
                sessionId: "codex:cli",
                updatedAt: 1,
                running: false,
                blank: false,
                agentAvailable: true,
                cwd: "/tmp",
                source: nil,
            ),
        ]

        #expect(AppModel.surfaced(rows, to: .gui).map(\.sessionId) == ["codex:gui"])
        #expect(AppModel.surfaced(rows, to: .cli).map(\.sessionId) == ["codex:cli"])
        #expect(AppModel.surfaced(rows, to: nil).count == rows.count)
    }
}
