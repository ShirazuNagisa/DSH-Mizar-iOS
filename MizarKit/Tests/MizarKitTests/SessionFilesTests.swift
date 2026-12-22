//
//  SessionFilesTests.swift
//  MizarKitTests
//
//  The files page's folding rules, and the preview history they read.
//

import Foundation
import Testing
@testable import MizarKit

@Suite("Session files")
struct SessionFilesTests {
    // MARK: - Preview history

    @Test("history is newest first, and opening the same path again moves it to the front")
    func historyOrdersNewestFirstAndRefreshesADuplicatePath() async throws {
        let directory = try temporaryDirectory()
        let store = PreviewHistoryStore(directory: directory)
        let opened = Date(timeIntervalSince1970: 1_700_000_000)
        let again = opened.addingTimeInterval(90)

        await store.remember(target("s", "notes.md"), at: opened)
        await store.remember(target("s", "docs/a.md", detail: "first"), at: opened.addingTimeInterval(10))
        await store.remember(target("s", "./docs/a.md", detail: "again"), at: again)
        await store.remember(target("other", "elsewhere.md"), at: opened)

        let list = await store.list(for: "s")
        #expect(list.map(\.target.path) == ["./docs/a.md", "notes.md"])
        #expect(list[0].viewedAt == again)
        #expect(list[0].target.detail == "again")
        #expect(list[0].target.sessionId == "s")
        #expect(await store.last(for: "s")?.path == "./docs/a.md")
        #expect(await store.list(for: "other").map(\.target.path) == ["elsewhere.md"])
    }

    @Test("one session remembers at most 50 opens")
    func historyCapsAtFifty() async throws {
        let directory = try temporaryDirectory()
        let store = PreviewHistoryStore(directory: directory)
        for index in 0..<51 {
            await store.remember(
                target("s", "f\(index).txt"),
                at: Date(timeIntervalSince1970: TimeInterval(index)),
            )
        }

        let list = await store.list(for: "s")
        #expect(list.count == PreviewHistoryStore.limit)
        #expect(list.count == 50)
        #expect(list.first?.target.path == "f50.txt")
        #expect(list.last?.target.path == "f1.txt")
        #expect(list.contains { $0.target.path == "f0.txt" } == false)
    }

    @Test("removing one id leaves the rest of the session")
    func historyRemovesOneItem() async throws {
        let directory = try temporaryDirectory()
        let store = PreviewHistoryStore(directory: directory)
        await store.remember(target("s", "a.md"), at: Date(timeIntervalSince1970: 1))
        await store.remember(target("s", "b.md"), at: Date(timeIntervalSince1970: 2))
        await store.remember(target("kept", "c.md"), at: Date(timeIntervalSince1970: 3))
        let removed = try #require(await store.list(for: "s").first { $0.target.path == "a.md" })

        await store.remove(id: removed.id, in: "s")
        await store.remove(id: "missing", in: "s")

        #expect(await store.list(for: "s").map(\.target.path) == ["b.md"])
        #expect(await store.list(for: "kept").map(\.target.path) == ["c.md"])
    }

    @Test("clearing one session leaves every other session's history")
    func historyClearsOneSession() async throws {
        let directory = try temporaryDirectory()
        let store = PreviewHistoryStore(directory: directory)
        await store.remember(target("s", "a.md"), at: Date(timeIntervalSince1970: 1))
        await store.remember(target("s", "b.md"), at: Date(timeIntervalSince1970: 2))
        await store.remember(target("kept", "c.md"), at: Date(timeIntervalSince1970: 3))

        await store.clear(sessionId: "s")
        await store.clear(sessionId: "missing")

        #expect(await store.list(for: "s").isEmpty)
        #expect(await store.last(for: "s") == nil)
        #expect(await store.last(for: "kept")?.path == "c.md")
    }

    @Test("a legacy single-entry index still opens as one history row")
    func historyLoadsTheLegacySingleEntryIndex() async throws {
        let directory = try temporaryDirectory()
        let legacy = target("legacy", "old.md", detail: "旧")
        let data = try JSONEncoder().encode(["legacy": legacy])
        try data.write(to: directory.appendingPathComponent("index.json"), options: .atomic)

        let store = PreviewHistoryStore(directory: directory)
        let items = await store.list(for: "legacy")
        #expect(items.count == 1)
        #expect(items[0].target == legacy)
        #expect(items[0].viewedAt == .distantPast)
        #expect(await store.last(for: "legacy")?.path == "old.md")

        let reloaded = PreviewHistoryStore(directory: directory)
        #expect(await reloaded.last(for: "legacy")?.detail == "旧")
        #expect(await reloaded.list(for: "legacy").count == 1)
    }

    // MARK: - Aggregator

    @Test("paths drop a leading ./ and the workspace root")
    func normalizesPaths() {
        #expect(SessionFilesAggregator.normalizePath("  ././src/A.swift  ") == "src/A.swift")
        #expect(SessionFilesAggregator.normalizePath("/repo/src/A.swift", workspaceRoot: "/repo/") == "src/A.swift")
        #expect(SessionFilesAggregator.normalizePath("./repo/src/A.swift", workspaceRoot: "./repo") == "src/A.swift")
        #expect(SessionFilesAggregator.normalizePath("/repo", workspaceRoot: "/repo") == "")
        #expect(SessionFilesAggregator.normalizePath("src/A.swift", workspaceRoot: nil) == "src/A.swift")
    }

    @Test("a delivered file and later edits of it are one row, including nested groups")
    func mergesDeliveredAndModifiedWithoutDuplicatingLines() {
        let turn = makeTurn(2, files: [DeliveredFile(path: "./docs/report.md", detail: "根因")])
        let nested = edit(
            id: "inner",
            children: [edit(id: "e2", path: "/repo/docs/report.md", added: 5, deleted: 4)],
            kind: .group,
        )
        let outer = edit(
            id: "outer",
            children: [
                edit(id: "e1", path: "docs/report.md", added: 2, deleted: 1),
                nested,
            ],
            kind: .group,
        )
        let snapshot = SessionFilesAggregator.aggregate(
            turns: [turn],
            narrative: narrative(turn: 2, anchor: 2, items: [outer]),
            previewHistory: [],
            cachedIds: [],
            workspaceRoot: "/repo",
        )

        #expect(snapshot.outputs.count == 1)
        let file = snapshot.outputs[0]
        #expect(file.id == "docs/report.md")
        #expect(file.path == "docs/report.md")
        #expect(file.previewPath == "docs/report.md")
        #expect(file.fileName == "report.md")
        #expect(file.directory == "docs")
        #expect(file.isDelivered)
        #expect(file.isModified)
        #expect(file.isCreated == false)
        #expect(file.addedLines == 7)
        #expect(file.deletedLines == 5)
        #expect(file.detail == "根因")
        #expect(file.latestTurn == 2)
        #expect(snapshot.deliveredCount == 1)
        #expect(snapshot.modifiedCount == 1)
    }

    @Test("delivered rows come first, then modified-only rows, each newest first")
    func ordersDeliveredBeforeModified() {
        let turns = [
            makeTurn(1, files: [DeliveredFile(path: "docs/old.md", detail: "old")]),
            makeTurn(4, files: [DeliveredFile(path: "docs/new.md", detail: "new")]),
        ]
        let narrative = NarrativeState(
            sessionId: "s",
            segments: [
                segment(id: "early", turn: 3, anchor: 3, items: [
                    edit(id: "older", path: "src/older.swift", added: 1, deleted: 1),
                ]),
                segment(id: "late", turn: 8, anchor: 8, items: [
                    edit(id: "newer", path: "src/newer.swift", added: 4, deleted: 0, kind: .write),
                ]),
            ],
        )
        let snapshot = SessionFilesAggregator.aggregate(
            turns: turns,
            narrative: narrative,
            previewHistory: [],
            cachedIds: [],
        )

        #expect(snapshot.outputs.map(\.id) == [
            "docs/new.md",
            "docs/old.md",
            "src/newer.swift",
            "src/older.swift",
        ])
        #expect(snapshot.outputs[2].isCreated)
        #expect(snapshot.outputs[2].isDelivered == false)
        #expect(snapshot.outputs[3].isModified)
        #expect(snapshot.deliveredOutputs.map(\.id) == ["docs/new.md", "docs/old.md"])
        #expect(snapshot.modifiedOutputs.map(\.id) == ["src/newer.swift", "src/older.swift"])
    }

    @Test("a basename-only legacy action matches one git path, and two matches stay unnamed")
    func matchesABasenameAgainstGitPaths() {
        let unique = SessionFilesAggregator.aggregate(
            turns: [],
            narrative: narrative(turn: 1, anchor: 1, items: [
                edit(id: "widget", target: "Widget.swift", added: 2, deleted: 0),
            ]),
            previewHistory: [],
            cachedIds: [],
            gitPaths: ["Modules/Widget.swift", "README.md"],
        )
        #expect(unique.outputs.count == 1)
        #expect(unique.outputs[0].path == "Modules/Widget.swift")
        #expect(unique.outputs[0].previewPath == "Modules/Widget.swift")
        #expect(unique.outputs[0].addedLines == 2)

        let ambiguous = SessionFilesAggregator.aggregate(
            turns: [],
            narrative: narrative(turn: 1, anchor: 1, items: [
                edit(id: "widget", target: "Widget.swift", added: 1, deleted: 0),
            ]),
            previewHistory: [],
            cachedIds: [],
            gitPaths: ["A/Widget.swift", "B/Widget.swift"],
        )
        #expect(ambiguous.outputs.count == 1)
        #expect(ambiguous.outputs[0].id == "name:Widget.swift")
        #expect(ambiguous.outputs[0].previewPath == nil)
        #expect(ambiguous.outputs[0].fileName == "Widget.swift")
    }

    @Test("preview history keeps its order and only the cached ids are flagged")
    func flagsCachedPreviewHistory() {
        let cached = historyItem("a.md", at: 20)
        let missing = historyItem("b.md", at: 10)
        let snapshot = SessionFilesAggregator.aggregate(
            turns: [],
            narrative: nil,
            previewHistory: [cached, missing],
            cachedIds: [cached.id],
        )

        #expect(snapshot.previewHistory.map(\.id) == [cached.id, missing.id])
        #expect(snapshot.previewHistory.map(\.isCachedOffline) == [true, false])
        #expect(snapshot.previewCount == 2)
        #expect(snapshot.outputs.isEmpty)
    }

    @Test("git matching prefers a normalized path, then the longest unique suffix")
    func matchesGitPaths() {
        let entries = [
            WorkspaceGitFileEntry(path: "src/A.swift", additions: 3, deletions: 1),
            WorkspaceGitFileEntry(path: "lib/util.swift", additions: 1, deletions: 0),
            WorkspaceGitFileEntry(path: "src/lib/util.swift", additions: 2, deletions: 2),
        ]

        #expect(
            SessionFilesAggregator.matchGitPath(
                "/repo/src/A.swift",
                in: entries,
                workspaceRoot: "/repo",
            )?.additions == 3,
        )
        #expect(
            SessionFilesAggregator.matchGitPath("./src/A.swift", in: entries)?.path == "src/A.swift",
        )
        #expect(
            SessionFilesAggregator.matchGitPath("/other/src/lib/util.swift", in: entries)?.path
                == "src/lib/util.swift",
        )
        #expect(SessionFilesAggregator.matchGitPath("missing.swift", in: entries) == nil)

        let tied = [
            WorkspaceGitFileEntry(path: "src/A.swift"),
            WorkspaceGitFileEntry(path: "src/A.swift"),
        ]
        #expect(SessionFilesAggregator.matchGitPath("/work/src/A.swift", in: tied) == nil)
    }

    // MARK: - Narrative action

    @Test("filePath survives a round trip, and a legacy action without it still decodes")
    func narrativeActionFilePathRoundTripAndLegacyDecode() throws {
        let action = NarrativeAction(
            id: "a1",
            kind: .edit,
            status: .done,
            presentText: "Editing A.swift",
            pastText: "Edited A.swift",
            target: "A.swift",
            filePath: "src/A.swift",
            addedLines: 4,
            deletedLines: 1,
        )
        let data = try JSONEncoder().encode(action)
        let decoded = try JSONDecoder().decode(NarrativeAction.self, from: data)
        #expect(decoded == action)
        #expect(decoded.filePath == "src/A.swift")
        #expect(String(decoding: data, as: UTF8.self).contains("\"filePath\""))

        let legacy = Data(#"{"id":"legacy","kind":"read","status":"done","target":"A.swift"}"#.utf8)
        let old = try JSONDecoder().decode(NarrativeAction.self, from: legacy)
        #expect(old.id == "legacy")
        #expect(old.kind == .read)
        #expect(old.status == .done)
        #expect(old.target == "A.swift")
        #expect(old.filePath == nil)
        #expect(old.children.isEmpty)

        let withoutPath = NarrativeAction(
            id: "plain",
            kind: .read,
            status: .done,
            presentText: "Reading",
            pastText: "Read",
            target: "B.swift",
        )
        let encoded = try JSONEncoder().encode(withoutPath)
        #expect(String(decoding: encoded, as: UTF8.self).contains("filePath") == false)
        let round = try JSONDecoder().decode(NarrativeAction.self, from: encoded)
        #expect(round.filePath == nil)
        #expect(round.target == "B.swift")
    }

    // MARK: - Fixtures

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mizar-session-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func target(_ sessionId: String, _ path: String, detail: String? = nil) -> PreviewTarget {
        PreviewTarget(
            sessionId: sessionId,
            hostId: "h",
            file: DeliveredFile(path: path, detail: detail),
        )
    }

    private func historyItem(_ path: String, at time: TimeInterval) -> PreviewHistoryItem {
        PreviewHistoryItem(
            target: target("s", path),
            viewedAt: Date(timeIntervalSince1970: time),
        )
    }

    private func makeTurn(_ number: Int, files: [DeliveredFile]) -> ConversationTurn {
        ConversationTurn(
            turn: number,
            prompts: [],
            steps: [],
            startedAt: nil,
            endedAt: nil,
            endedReason: nil,
            deliverables: files,
        )
    }

    private func edit(
        id: String,
        path: String? = nil,
        target: String? = nil,
        added: Int? = nil,
        deleted: Int? = nil,
        children: [NarrativeAction] = [],
        kind: NarrativeActionKind = .edit,
    ) -> NarrativeAction {
        NarrativeAction(
            id: id,
            kind: kind,
            status: .done,
            presentText: "Editing",
            pastText: "Edited",
            target: target,
            filePath: path,
            addedLines: added,
            deletedLines: deleted,
            children: children,
        )
    }

    private func segment(
        id: String,
        turn: Int,
        anchor: Int,
        items: [NarrativeAction],
    ) -> TurnNarrativeSegment {
        TurnNarrativeSegment(
            segmentId: id,
            turn: turn,
            anchorSeq: anchor,
            phase: .completed,
            focus: "Done",
            startedAt: 0,
            items: items,
        )
    }

    private func narrative(turn: Int, anchor: Int, items: [NarrativeAction]) -> NarrativeState {
        NarrativeState(
            sessionId: "s",
            segments: [segment(id: "seg-\(turn)", turn: turn, anchor: anchor, items: items)],
        )
    }
}
