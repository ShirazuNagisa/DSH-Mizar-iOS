//
//  WorkspaceGitDetailTests.swift
//  DSH-MizarTests
//
//  Stage 1 of Git Detail & Native Unified Diff: the unified-diff parser, the
//  entitlement rule on AppModel (free official relay must return `.locked`
//  before any connection I/O), and the 320pt layout of the detail card.
//

import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
struct WorkspaceGitDetailTests {
    // MARK: - Unified diff parser

    private static let multiHunkPatch = """
    diff --git a/src/main.rs b/src/main.rs
    index 1234567..89abcde 100644
    --- a/src/main.rs
    +++ b/src/main.rs
    @@ -1,3 +1,4 @@ fn main() {
     fn main() {
    -    old()
    +    new()
    +    added()
     }
    @@ -10 +11,2 @@
    -removed line
    +first added
    +second added
    \\ No newline at end of file
    """

    @Test
    func parserTracksOldAndNewLineNumbersAcrossHunks() {
        let lines = UnifiedDiffParser.parse(Self.multiHunkPatch)

        // Noisy git headers are dropped; the sheet already shows path/status.
        #expect(!lines.contains { $0.text.contains("diff --git") })
        #expect(!lines.contains { $0.text.hasPrefix("index ") })
        #expect(!lines.contains { $0.text.hasPrefix("--- ") })
        #expect(!lines.contains { $0.text.hasPrefix("+++ ") })

        let hunkHeaders = lines.filter { $0.kind == .hunkHeader }
        #expect(hunkHeaders.count == 2)
        #expect(hunkHeaders[0].text.contains("@@ -1,3 +1,4 @@"))
        #expect(hunkHeaders[0].text.contains("fn main()"))
        #expect(hunkHeaders[1].text == "@@ -10 +11,2 @@")

        let context = lines.filter { $0.kind == .context }
        #expect(context.map(\.text) == ["fn main() {", "}"])
        #expect(context[0].oldLine == 1)
        #expect(context[0].newLine == 1)
        #expect(context[1].oldLine == 3)
        #expect(context[1].newLine == 4)

        let deletions = lines.filter { $0.kind == .deletion }
        #expect(deletions.map(\.text) == ["    old()", "removed line"])
        #expect(deletions[0].oldLine == 2)
        #expect(deletions[0].newLine == nil)
        #expect(deletions[1].oldLine == 10)
        #expect(deletions[1].newLine == nil)

        let additions = lines.filter { $0.kind == .addition }
        #expect(additions.map(\.text) == ["    new()", "    added()", "first added", "second added"])
        #expect(additions.map(\.newLine) == [2, 3, 11, 12])
        #expect(additions.allSatisfy { $0.oldLine == nil })

        let meta = lines.filter { $0.kind == .meta }
        #expect(meta.count == 1)
        #expect(meta[0].text == "\\ No newline at end of file")
        #expect(meta[0].oldLine == nil)
        #expect(meta[0].newLine == nil)

        let identifiers = lines.map(\.id)
        #expect(Set(identifiers).count == identifiers.count)
    }

    @Test
    func parserHandlesSingleLineHunksWithoutComma() {
        let patch = """
        @@ -1 +1,2 @@
        -old
        +new
        +more
        """
        let lines = UnifiedDiffParser.parse(patch)
        #expect(lines.first?.kind == .hunkHeader)
        let addition = lines.first { $0.kind == .addition }
        #expect(addition?.newLine == 1)
        let deletion = lines.first { $0.kind == .deletion }
        #expect(deletion?.oldLine == 1)
        let lastAddition = lines.last { $0.kind == .addition }
        #expect(lastAddition?.newLine == 2)
    }

    @Test
    func splitPathSeparatesFileNameAndDirectory() {
        let nested = UnifiedDiffParser.splitPath("a/b/Foo.swift")
        #expect(nested.fileName == "Foo.swift")
        #expect(nested.directory == "a/b")

        let root = UnifiedDiffParser.splitPath("README.md")
        #expect(root.fileName == "README.md")
        #expect(root.directory == nil)

        let deep = UnifiedDiffParser.splitPath("Sources/App/Views/Card.swift")
        #expect(deep.fileName == "Card.swift")
        #expect(deep.directory == "Sources/App/Views")
    }

    // MARK: - AppModel entitlement gate

    private func isolatedSettings() throws -> (settings: AppSettings, defaults: UserDefaults, suite: String) {
        let suite = "WorkspaceGitDetailTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(storage: UserDefaultsSettingsStorage(defaults: defaults))
        return (settings, defaults, suite)
    }

    private func makeModel(settings: AppSettings) -> AppModel {
        AppModel(
            credentials: InMemoryCredentialStore(),
            conversations: InMemoryConversationCache(),
            index: InMemorySessionIndexStore(),
            settings: settings,
            accountStore: InMemoryAccountStore(),
        )
    }

    @Test
    func freeOfficialRelayIsLockedWithNoNetworkRead() async throws {
        let isolated = try isolatedSettings()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
        RelayTier.setCustomOrigin(nil)
        defer { RelayTier.setCustomOrigin(nil) }

        let model = makeModel(settings: isolated.settings)

        #expect(!model.isSelfHosted)
        #expect(!model.isLocalAgentMode)
        #expect(!model.advancedFeaturesUnlocked)
        #expect(!model.workspaceGitDetailUnlocked)
        #expect(
            model.workspaceGitDetailUnlocked
                == (!model.isLocalAgentMode && model.advancedFeaturesUnlocked),
        )

        // No connection exists; `.locked` (not `.failed`) proves the
        // entitlement guard returned before the connection was consulted.
        #expect(await model.workspaceGitDetail(for: "dsh:session-1") == .locked)
        #expect(
            await model.workspaceGitDiff(for: "dsh:session-1", path: "src/main.rs") == .locked,
        )
    }

    @Test
    func selfHostedRelayUnlocksGitDetailAndDiff() async throws {
        let isolated = try isolatedSettings()
        defer { isolated.defaults.removePersistentDomain(forName: isolated.suite) }
        let settings = isolated.settings
        settings.values.serverMode = .selfHosted
        settings.values.selfHostedOrigin = "https://self-hosted.example.test"
        RelayTier.setCustomOrigin(nil)
        defer { RelayTier.setCustomOrigin(nil) }

        let model = makeModel(settings: settings)

        #expect(model.isSelfHosted)
        #expect(!model.isLocalAgentMode)
        #expect(model.advancedFeaturesUnlocked)
        #expect(model.workspaceGitDetailUnlocked)
        #expect(
            model.workspaceGitDetailUnlocked
                == (!model.isLocalAgentMode && model.advancedFeaturesUnlocked),
        )

        // Unlocked but unconnected reaches the connection guard, which is
        // `.failed` rather than `.locked`.
        #expect(await model.workspaceGitDetail(for: "dsh:session-1") == .failed)
        #expect(
            await model.workspaceGitDiff(for: "dsh:session-1", path: "src/main.rs") == .failed,
        )
    }

    // MARK: - Card layout at 320pt

    private static let width: CGFloat = 320
    private static let proposed = CGSize(width: width, height: 8_000)

    private static let entries: [WorkspaceGitFileEntry] = [
        WorkspaceGitFileEntry(
            path: "src/main.rs", status: .modified, additions: 30, deletions: 9,
        ),
        WorkspaceGitFileEntry(
            path: "src/lib.rs", status: .added, additions: 12, deletions: 0,
        ),
        WorkspaceGitFileEntry(
            path: "Sources/Old File.swift", oldPath: "Sources/OldName.swift",
            status: .renamed, additions: 0, deletions: 0,
        ),
        WorkspaceGitFileEntry(
            path: "assets/logo.png", status: .untracked, isBinary: true,
        ),
        WorkspaceGitFileEntry(
            path: "docs/very/deeply/nested/directory/with/a/long/name/report.md",
            status: .deleted, additions: 0, deletions: 14,
        ),
    ]

    private func expectFits(_ name: String, _ view: some View) {
        let controller = UIHostingController(rootView: view)
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        let fitting = controller.sizeThatFits(in: Self.proposed)
        #expect(fitting.width.isFinite && fitting.height.isFinite, "\(name) \(fitting)")
        #expect(fitting.width > 0 && fitting.width <= Self.width + 1, "\(name) width \(fitting.width)")
        #expect(fitting.height > 0 && fitting.height < Self.proposed.height, "\(name) height \(fitting.height)")
    }

    @Test
    func cardFitsAt320ForLockedLoadedAndCleanStates() {
        let summary = WorkspaceGitStatus(files: 5, additions: 42, deletions: 23)

        expectFits(
            "locked",
            SessionWorkspaceGitCard(
                summary: summary,
                detail: nil,
                loading: false,
                errorMessage: nil,
                unlocked: false,
                onRefresh: {},
                onSelectFile: { _ in },
                onCopyPath: { _ in },
                onOpenPaywall: {},
            )
            .frame(width: Self.width, alignment: .leading),
        )

        let detail = WorkspaceGitDetail(
            branch: "main",
            detached: false,
            head: "447f6cc",
            files: 5,
            additions: 42,
            deletions: 23,
            truncated: true,
            entries: Self.entries,
        )
        expectFits(
            "loaded",
            SessionWorkspaceGitCard(
                summary: summary,
                detail: detail,
                loading: false,
                errorMessage: nil,
                unlocked: true,
                onRefresh: {},
                onSelectFile: { _ in },
                onCopyPath: { _ in },
                onOpenPaywall: {},
            )
            .frame(width: Self.width, alignment: .leading),
        )

        let cleanDetail = WorkspaceGitDetail(
            branch: "main",
            detached: false,
            head: "447f6cc",
            files: 0,
            additions: 0,
            deletions: 0,
            truncated: false,
            entries: [],
        )
        expectFits(
            "clean",
            SessionWorkspaceGitCard(
                summary: WorkspaceGitStatus(files: 0, additions: 0, deletions: 0),
                detail: cleanDetail,
                loading: false,
                errorMessage: nil,
                unlocked: true,
                onRefresh: {},
                onSelectFile: { _ in },
                onCopyPath: { _ in },
                onOpenPaywall: {},
            )
            .frame(width: Self.width, alignment: .leading),
        )

        expectFits(
            "loading",
            SessionWorkspaceGitCard(
                summary: summary,
                detail: nil,
                loading: true,
                errorMessage: nil,
                unlocked: true,
                onRefresh: {},
                onSelectFile: { _ in },
                onCopyPath: { _ in },
                onOpenPaywall: {},
            )
            .frame(width: Self.width, alignment: .leading),
        )
    }

    @Test
    func cardGrowsGenerouslyForManyFilesAndStillHugsShortLists() {
        func entries(_ count: Int) -> [WorkspaceGitFileEntry] {
            (0..<count).map { index in
                WorkspaceGitFileEntry(
                    path: "Sources/Feature\(index + 1)/WorkspaceGitDetail+Part\(index + 1).swift",
                    status: index.isMultiple(of: 2) ? .modified : .added,
                    additions: 12 + index * 3,
                    deletions: 4 + index,
                )
            }
        }

        func measuredHeight(_ files: [WorkspaceGitFileEntry]) -> CGFloat {
            let additions = files.reduce(0) { $0 + $1.additions }
            let deletions = files.reduce(0) { $0 + $1.deletions }
            let detail = WorkspaceGitDetail(
                branch: "main",
                detached: false,
                head: "447f6cc",
                files: files.count,
                additions: additions,
                deletions: deletions,
                truncated: false,
                entries: files,
            )
            let card = SessionWorkspaceGitCard(
                summary: WorkspaceGitStatus(
                    files: files.count,
                    additions: additions,
                    deletions: deletions,
                ),
                detail: detail,
                loading: false,
                errorMessage: nil,
                unlocked: true,
                maxCardHeight: 680,
                onRefresh: {},
                onSelectFile: { _ in },
                onCopyPath: { _ in },
                onOpenPaywall: {},
            )
            .frame(width: Self.width, alignment: .leading)
            let controller = UIHostingController(rootView: card)
            controller.safeAreaRegions = []
            controller.view.backgroundColor = .clear
            return controller.sizeThatFits(in: Self.proposed).height
        }

        let tall = measuredHeight(entries(16))
        #expect(tall > 500, "tall Git card \(tall)")
        #expect(tall <= 681, "tall Git card capped at 680, got \(tall)")

        let short = measuredHeight(entries(3))
        #expect(short > 0, "short Git card \(short)")
        #expect(short < 360, "short Git card must hug content, got \(short)")
    }
}
