//
//  ConversationNoticeTests.swift
//  MizarKitTests
//
//  Only compaction and model/effort changes become rules. Jobs, subagents,
//  synthetic notes and directory changes stay `.other`.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Conversation notice classification")
struct ConversationNoticeTests {
    @Test("Compaction lifecycle")
    func compaction() {
        #expect(ConversationNoticeClassifier.kind(of: "mizar:compacting") == .compacting)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: running") == .compacting)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: pending") == .compacting)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: started") == .compacting)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: in_progress") == .compacting)
        #expect(ConversationNoticeClassifier.kind(of: "compacting the history") == .compacting)

        #expect(ConversationNoticeClassifier.kind(of: "mizar:compaction-cancelled") == .compactionCancelled)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: failed") == .compactionCancelled)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: error") == .compactionCancelled)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: cancelled") == .compactionCancelled)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: canceled") == .compactionCancelled)

        #expect(ConversationNoticeClassifier.kind(of: "mizar:compacted") == .compacted)
        #expect(ConversationNoticeClassifier.kind(of: "Context compacted") == .compacted)
        #expect(ConversationNoticeClassifier.kind(of: "Compacted 42 history items") == .compacted)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: completed") == .compacted)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: done") == .compacted)
        #expect(ConversationNoticeClassifier.kind(of: "compaction: compaction") == .compacted)
        #expect(ConversationNoticeClassifier.kind(of: "auto_compact_completed") == .compacted)
    }

    @Test("Model and effort notices, including OpenCode and the old DSH sentence")
    func modelAndEffort() {
        #expect(ConversationNoticeClassifier.kind(of: "mizar:model:opencode-go/deepseek-v4")
            == .modelChanged(model: "deepseek-v4"))
        #expect(ConversationNoticeClassifier.kind(of: "mizar:effort:xhigh") == .effortChanged(effort: "max"))
        #expect(ConversationNoticeClassifier.kind(of: "mizar:model-effort:opencode-go/deepseek-v4|high")
            == .modelAndEffortChanged(model: "deepseek-v4", effort: "high"))

        let json = #"model: {"providerID":"opencode-go","modelID":"deepseek-v4"}"#
        #expect(ConversationNoticeClassifier.kind(of: json) == .modelChanged(model: "deepseek-v4"))
        #expect(ConversationNoticeClassifier.kind(of: "model: opencode-go/deepseek-v4")
            == .modelChanged(model: "deepseek-v4"))
        #expect(ConversationNoticeClassifier.kind(of: "model switched to \"claude-sonnet\"")
            == .modelChanged(model: "claude-sonnet"))
        #expect(ConversationNoticeClassifier.kind(of: "model changed to gpt-5.")
            == .modelChanged(model: "gpt-5"))
        #expect(ConversationNoticeClassifier.kind(of: "reasoning effort set to minimal")
            == .effortChanged(effort: "minimal"))
        #expect(ConversationNoticeClassifier.kind(of: "reasoning effort none")
            == .effortChanged(effort: "off"))
    }

    @Test("Names lose the provider prefix; unknown efforts pass through")
    func cleaning() {
        #expect(ConversationNoticeClassifier.cleanModelName("  \"opencode-go/deepseek-v4\" ") == "deepseek-v4")
        #expect(ConversationNoticeClassifier.cleanModelName("deepseek-v4") == "deepseek-v4")
        #expect(ConversationNoticeClassifier.normalizedEffort(" max ") == "max")
        #expect(ConversationNoticeClassifier.normalizedEffort("Custom") == "Custom")
        #expect(ConversationNoticeClassifier.kind(of: "mizar:effort:Custom") == .effortChanged(effort: "Custom"))
    }

    @Test("Jobs, subagents, synthetic notes and directory changes are not rules")
    func notRules() {
        #expect(ConversationNoticeClassifier.kind(of: "background job bash-123 started") == .other)
        #expect(ConversationNoticeClassifier.kind(of: "background job bash-123 finished (exit code: 0)") == .other)
        #expect(ConversationNoticeClassifier.kind(of: "Background subagent obagen-1 finished") == .other)
        #expect(ConversationNoticeClassifier.kind(of: "synthetic message") == .other)
        #expect(ConversationNoticeClassifier.kind(of: "Working directory changed to /tmp") == .other)
        #expect(ConversationNoticeClassifier.kind(of: "skill: review") == .other)
        #expect(ConversationNoticeClassifier.kind(of: "hello from the host") == .other)
    }
}
