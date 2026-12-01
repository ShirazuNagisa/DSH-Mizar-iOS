//
//  OfflineSessionReloadTests.swift
//  DSH-MizarTests
//
//  The files page's "rebuild" and the guide's reload both replace data this
//  phone keeps. Neither may delete a byte until the computer has answered:
//  an offline operator's only copy of their history is the one on the phone.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Offline session reload")
struct OfflineSessionReloadTests {
    /// One cached page and one stored index, and no connection at all.
    private func modelWithStoredData() async -> (
        AppModel, InMemoryConversationCache, InMemorySessionIndexStore
    ) {
        let conversations = InMemoryConversationCache()
        let indexStore = InMemorySessionIndexStore()
        await conversations.save(
            CachedConversation(
                sessionId: "s1",
                items: [
                    .message(
                        id: "m1",
                        role: .user,
                        text: "keep me",
                        at: Date(timeIntervalSince1970: 10),
                    ),
                ],
                throughSeq: 1,
            ),
        )
        try? await indexStore.save(
            SessionIndex(
                hostId: "host-a",
                sessions: [
                    SessionRow(
                        sessionId: "s1",
                        updatedAt: 1_000,
                        running: false,
                        blank: false,
                        agentAvailable: true,
                        cwd: "/tmp/demo",
                    ),
                ],
                titles: ["s1": "keep me"],
            ),
        )
        let model = AppModel(
            credentials: InMemoryCredentialStore(),
            conversations: conversations,
            index: indexStore,
            accountStore: InMemoryAccountStore(),
        )
        return (model, conversations, indexStore)
    }

    /// The hard refresh with no computer behind it must be a no-op on the
    /// phone's own data, not a wipe followed by a failed read.
    @Test("a refresh with no computer keeps the cached pages and the index")
    func unreachableRefreshKeepsLocalData() async throws {
        let (model, conversations, indexStore) = await modelWithStoredData()

        let result = await model.clearSessionDataAndReload()

        #expect(result.reached == false)
        #expect(await conversations.count() == 1, "the cached conversation was deleted")
        #expect(
            await indexStore.load(hostId: "host-a")?.sessions.count == 1,
            "the stored session index was deleted",
        )
        #expect(model.lastError != nil, "the operator is not told why nothing was rebuilt")
    }
}
