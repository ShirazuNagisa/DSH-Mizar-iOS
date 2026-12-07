import Foundation
import Testing
@testable import MizarKit

@Suite("Live Activity freshness")
struct LiveActivityFreshnessTests {
    @Test("the shared window is three heartbeats")
    func windowIsThreeHeartbeats() {
        #expect(LiveActivityFreshness.heartbeat == 60)
        #expect(LiveActivityFreshness.staleAfter == 180)
        #expect(LiveActivityFreshness.disconnectGrace == 3)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(LiveActivityFreshness.staleDate(from: now) == now.addingTimeInterval(180))
    }

    @Test("a stale card makes every running row offline")
    func staleRowsAreOffline() {
        let row = LiveActivityRow(
            id: "session-1",
            prompt: "",
            title: "Refactor",
            elapsed: 42,
            countingSince: Date(timeIntervalSince1970: 1_700_000_000),
            hostId: "host-a",
            hostName: "Mac",
            status: .running,
        )
        let state = LiveActivityState(rows: [row])
        #expect(state.effectiveStatus(of: row, isStale: false) == .running)
        #expect(state.effectiveStatus(of: row, isStale: true) == .offline)
    }

    @Test("a live card keeps a per-row offline status")
    func perRowOfflineSurvivesALiveCard() {
        let offline = LiveActivityRow(
            id: "session-1",
            prompt: "",
            title: "One host is gone",
            elapsed: 42,
            countingSince: Date(timeIntervalSince1970: 1_700_000_000),
            hostId: "host-a",
            hostName: "Mac",
            status: .offline,
        )
        let running = LiveActivityRow(
            id: "session-2",
            prompt: "",
            title: "Another host is alive",
            elapsed: 7,
            countingSince: Date(timeIntervalSince1970: 1_700_000_100),
            hostId: "host-b",
            hostName: "Mac mini",
            status: .running,
        )
        let state = LiveActivityState(rows: [offline, running])
        #expect(state.effectiveStatus(of: offline, isStale: false) == .offline)
        #expect(state.effectiveStatus(of: running, isStale: false) == .running)
    }
}
