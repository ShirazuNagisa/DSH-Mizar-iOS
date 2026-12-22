//
//  ConversationNoticeFoldTests.swift
//  DSH-MizarTests
//
//  Rules are the only notices that survive. Compaction pairs with its
//  result, and a model change beside an effort change becomes one line.
//

import Foundation
import MizarKit
import Testing
@testable import DSH_Mizar

@Suite("Conversation notice folding")
struct ConversationNoticeFoldTests {
    private func notice(_ id: String, _ text: String, at seconds: TimeInterval) -> ConversationItem {
        .notice(id: id, text: text, at: Date(timeIntervalSince1970: seconds))
    }

    private func message(_ id: String, at seconds: TimeInterval) -> ConversationItem {
        .message(id: id, role: .user, text: "prompt", at: Date(timeIntervalSince1970: seconds))
    }

    private func text(of item: ConversationItem?) -> String? {
        guard case .notice(_, let text, _) = item else { return nil }
        return text
    }

    @Test("Compaction in flight, then finished, is one finished line")
    func compactionPairs() {
        let folded = ConversationNoticeFold.fold([
            notice("n1", "mizar:compacting", at: 0),
            message("m", at: 1),
            notice("n2", "Context compacted", at: 2),
        ])
        #expect(folded.count == 2)
        #expect(text(of: folded[1]) == String(localized: "History compacted"))
    }

    @Test("A cancelled compaction removes the in-flight line and draws nothing")
    func compactionCancelled() {
        let folded = ConversationNoticeFold.fold([
            notice("n1", "compaction: running", at: 0),
            notice("n2", "compaction: cancelled", at: 1),
        ])
        #expect(folded.isEmpty)
    }

    @Test("Repeated compaction results inside the window collapse")
    func repeatedCompacted() {
        let folded = ConversationNoticeFold.fold([
            notice("n1", "mizar:compacted", at: 0),
            notice("n2", "compaction: completed", at: 2),
            notice("n3", "Context compacted", at: 20),
        ])
        #expect(folded.count == 2)
        #expect(folded.map(\.id) == ["n1", "n3"])
    }

    @Test("A model change and an effort change in the window become one line")
    func modelAndEffortMerge() {
        let folded = ConversationNoticeFold.fold([
            notice("n1", "mizar:model:opencode-go/deepseek-v4", at: 0),
            notice("n2", "mizar:effort:high", at: 1),
        ])
        #expect(folded.count == 1)
        #expect(folded.first?.id == "n1")
        let effort = ConversationNoticeFold.effortTitle("high")
        let expected = String(
            format: String(localized: "Switched to %@ · %@ reasoning"),
            "deepseek-v4",
            effort,
        )
        #expect(text(of: folded.first) == expected)
        #expect(ConversationNoticeFold.style(forDisplayText: expected) == .model)
    }

    @Test("Jobs, subagents and directory notes are not drawn")
    func othersDropped() {
        let folded = ConversationNoticeFold.fold([
            notice("n1", "background job bash-1 started", at: 0),
            notice("n2", "Background subagent obagen-1 started", at: 1),
            notice("n3", "Working directory changed to /tmp", at: 2),
            notice("n4", "synthetic message", at: 3),
            message("m", at: 4),
        ])
        #expect(folded.count == 1)
        if case .message = folded[0] {} else {
            Issue.record("the message should remain")
        }
    }

    @Test("A gap longer than the window keeps model changes apart")
    func windowExpires() {
        let folded = ConversationNoticeFold.fold([
            notice("n1", "model switched to alpha", at: 0),
            notice("n2", "model switched to beta", at: 10),
        ])
        #expect(folded.count == 2)
    }

    @Test("The live compaction line is skipped when the tail is already compacting")
    func liveCompactionDedup() {
        let history = [notice("n1", "mizar:compacting", at: 0)]
        let shown = ConversationNoticeFold.supplemental(
            history: history,
            supplements: [],
            liveCompacting: true,
        )
        #expect(shown.isEmpty)

        let after = ConversationNoticeFold.supplemental(
            history: [message("m", at: 1)],
            supplements: [],
            liveCompacting: true,
        )
        #expect(text(of: after.first) == String(localized: "Compacting history…"))
        #expect(ConversationNoticeFold.style(forDisplayText: after[0].id == "live.compacting" ? (text(of: after.first) ?? "") : "") == .compacting)
    }

    @Test("An in-memory model switch is hidden once the host sent the same one")
    func switchDedup() {
        let history = [notice("host", "model switched to deepseek-v4", at: 0)]
        let memory = [notice("mem", "mizar:model:deepseek-v4", at: 1)]
        let shown = ConversationNoticeFold.supplemental(
            history: history,
            supplements: memory,
            liveCompacting: false,
        )
        #expect(shown.isEmpty)

        let fresh = ConversationNoticeFold.supplemental(
            history: [],
            supplements: memory,
            liveCompacting: false,
        )
        #expect(text(of: fresh.first) == String(format: String(localized: "Switched to %@"), "deepseek-v4"))
    }

    @Test("Effort titles")
    func effortTitles() {
        #expect(ConversationNoticeFold.effortTitle("none") == String(localized: "Off"))
        #expect(ConversationNoticeFold.effortTitle("xhigh") == String(localized: "Max"))
        #expect(ConversationNoticeFold.effortTitle("low") == String(localized: "Low"))
        #expect(ConversationNoticeFold.effortTitle("Weird") == "Weird")
    }
}
