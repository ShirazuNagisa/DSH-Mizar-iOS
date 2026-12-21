//
//  RemoteDelegationPortalTests.swift
//  DSH-MizarTests
//
//  The five hops a delegation arrow can take. The portal only decides;
//  the model is what opens a host.
//

import MizarKit
import Testing
@testable import DSH_Mizar

@Suite("Remote delegation portal")
struct RemoteDelegationPortalTests {
    private func target(
        hostId: String?,
        hostName: String = "Mac Studio",
        engine: String,
        sessionId: String = "codex:child",
        archived: Bool = false,
    ) -> RemoteDelegationEndpoint {
        RemoteDelegationPortal.endpoint(from: DelegationTarget(
            delegationId: "dep-1",
            route: "lan",
            targetHostId: hostId,
            targetHostName: hostName,
            targetEngine: engine,
            targetSessionId: sessionId,
            archived: archived,
        ))
    }

    @Test("the same host and engine selects the session, archived or not")
    func sameHostSameEngine() {
        let live = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "codex",
            destination: target(hostId: "mac-studio", engine: "Codex", archived: true),
            hostOnline: false,
            cacheAvailable: false,
        )
        #expect(live == .selectSession(sessionId: "codex:child", archived: true))

        let blankHost = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "dsh",
            destination: target(hostId: "  ", engine: "dsh", sessionId: "dsh:here"),
            hostOnline: false,
            cacheAvailable: false,
        )
        #expect(blankHost == .selectSession(sessionId: "dsh:here", archived: false))
    }

    @Test("the same host and another engine switches the engine and ignores offline")
    func sameHostCrossEngine() {
        let decision = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "dsh",
            destination: target(hostId: nil, engine: "claude", sessionId: "claude:other"),
            hostOnline: false,
            cacheAvailable: false,
        )
        #expect(decision == .switchEngine(
            engine: "claude",
            sessionId: "claude:other",
            archived: false,
        ))
    }

    @Test("another host that is online is a host switch")
    func crossHostOnline() {
        let decision = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "codex",
            destination: target(hostId: "mac-mini", hostName: "Mac mini", engine: "grok", sessionId: "grok:away"),
            hostOnline: true,
            cacheAvailable: false,
        )
        #expect(decision == .switchHost(
            hostId: "mac-mini",
            engine: "grok",
            sessionId: "grok:away",
            archived: false,
        ))
    }

    @Test("an offline host with a saved transcript opens that copy")
    func crossHostOfflineWithCache() {
        let decision = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "codex",
            destination: target(hostId: "mac-mini", hostName: "Mac mini", engine: "codex"),
            hostOnline: false,
            cacheAvailable: true,
        )
        #expect(decision == .openOfflineCache(
            hostId: "mac-mini",
            engine: "codex",
            sessionId: "codex:child",
            hostName: "Mac mini",
        ))
    }

    @Test("an offline host with no saved transcript stays on this page")
    func crossHostOfflineWithoutCache() {
        let named = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "codex",
            destination: target(hostId: "mac-mini", hostName: "Mac mini", engine: "codex"),
            hostOnline: false,
            cacheAvailable: false,
        )
        #expect(named == .stayOffline(hostName: "Mac mini"))

        let unnamed = RemoteDelegationPortal.decide(
            currentHostId: "mac-studio",
            currentEngine: "codex",
            destination: target(hostId: "mac-mini", hostName: "  ", engine: "codex"),
            hostOnline: false,
            cacheAvailable: false,
        )
        #expect(unnamed == .stayOffline(hostName: "mac-mini"))
    }
}
