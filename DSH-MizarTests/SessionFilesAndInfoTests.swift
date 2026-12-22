//
//  SessionFilesAndInfoTests.swift
//  DSH-MizarTests
//
//  Source contracts for the files page and the session-info page, plus an
//  env-gated 3x light/dark visual audit. A normal run does not boot a scene.
//

import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

struct SessionFilesAndInfoTests {
    // MARK: - Source contracts

    @Test("session info stays open, keeps its copy rows, and the composition bar fits")
    func sessionInfoSourceContract() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/SessionInfoPanel.swift")
        #expect(!source.contains("chevron.down"))
        #expect(!source.contains("expanded"))
        #expect(source.contains("sessionInfo.copy.directory"))
        #expect(source.contains("sessionInfo.copy.sessionId"))
        #expect(source.contains("fraction > 0"))
        #expect(source.contains(
            "let usableWidth = max(0, geo.size.width - CGFloat(max(0, nonZero.count - 1)) * 1)",
        ))
        #expect(source.contains("width: max(0, usableWidth * segment.fraction)"))
        #expect(source.contains("occupancy.used != nil || occupancy.window != nil"))
        #expect(source.contains(".safeAreaBar(edge: .top, spacing: 0)"))
        #expect(source.contains(".safeAreaBar(edge: .bottom, spacing: 0)"))
    }

    @Test("files page keeps filter pills, a cache-preserving clear, and the polish guards")
    func sessionFilesSourceContract() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/SessionFilesPanel.swift")
        for fragment in [
            "case all",
            "case delivered",
            "case modified",
            "case history",
            "sessionFiles.filter.",
            "Clearing preview history keeps saved copies on this phone.",
            "ScrollView {",
            ".scrollIndicators(.hidden)",
            ".scrollEdgeEffectStyle(.soft, for: .vertical)",
            ".safeAreaBar(edge: .top, spacing: 0)",
            ".safeAreaBar(edge: .bottom, spacing: 0)",
            "var topChromeInset: CGFloat",
            ".simultaneousGesture(drag)",
            "if offset < -1",
            "Remove from history",
            "guard let path = file.previewPath, !sessionId.isEmpty else { return }",
            "file.addedLines > 0 || file.deletedLines > 0",
            "\"Created\"",
            "\"Modified\"",
        ] {
            #expect(source.contains(fragment))
        }
        #expect(!source.contains("List {"))
        #expect(!source.contains("guard model.previewUnlocked"))
    }

    @Test("the preview sheet keeps its diff control and draws no divider")
    func previewSheetSourceContract() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Preview/PreviewSheet.swift")
        #expect(source.contains("\"preview.diff\""))
        #expect(!source.contains("Divider("))
    }

    @Test("every SidePlane string used by the four pages exists in both languages")
    func sidePlaneLocalizationParity() throws {
        let files = [
            "DSH-Mizar/Views/Conversation/SessionInfoPanel.swift",
            "DSH-Mizar/Views/Conversation/SessionFilesPanel.swift",
            "DSH-Mizar/Views/Conversation/SessionSidePlane.swift",
            "DSH-Mizar/Views/Preview/PreviewSheet.swift",
        ]
        var keys = Set<String>()
        for file in files {
            keys.formUnion(try literalSidePlaneKeys(in: file))
        }
        keys.formUnion(["All", "Delivered", "Modified", "Preview History", "Input", "Output", "Cache read", "Cache write"])
        let english = try AppSourceContract.text(at: "DSH-Mizar/en.lproj/SidePlane.strings")
        let chinese = try AppSourceContract.text(at: "DSH-Mizar/zh-Hans.lproj/SidePlane.strings")
        let missing = keys.filter { key in
            !english.contains("\"\(key)\" =") || !chinese.contains("\"\(key)\" =")
        }.sorted()
        #expect(missing == [])

        let translations = [
            "\"Files\" = \"文件\"",
            "\"All\" = \"全部\"",
            "\"Delivered\" = \"交付\"",
            "\"Modified\" = \"修改\"",
            "\"Created\" = \"新建\"",
            "\"Preview History\" = \"预览历史\"",
            "\"Session Outputs\" = \"本会话产出\"",
            "\"Already delivered\" = \"已交付\"",
            "\"Turn %lld\" = \"第 %lld 轮\"",
            "\"Clear\" = \"清空\"",
            "\"Cancel\" = \"取消\"",
            "\"Clear preview history?\" = \"清空预览历史？\"",
            "\"Clearing preview history keeps saved copies on this phone.\" = \"清空预览历史不会删除手机上已缓存的离线文件。\"",
            "\"View all %lld preview records\" = \"查看全部 %lld 条预览记录\"",
            "\"Cached\" = \"已缓存\"",
            "\"Remove from history\" = \"从历史移除\"",
            "\"No files in this session yet.\" = \"本会话还没有相关文件。\"",
            "\"No delivered files yet.\" = \"还没有模型交付的文件。\"",
            "\"No modified files yet.\" = \"还没有本会话修改的文件。\"",
            "\"No preview history yet.\" = \"还没有预览历史。\"",
            "\"Host\" = \"主机\"",
            "\"Delegated From\" = \"委派来源\"",
            "\"Session ID\" = \"会话 ID\"",
            "\"Copied\" = \"已复制\"",
            "\"Copy directory\" = \"复制目录\"",
            "\"Copy session identifier\" = \"复制会话 ID\"",
            "\"Composition was not reported.\" = \"此会话未上报详细组成。\"",
            "\"Cache Hit %lld%%\" = \"缓存命中 %lld%%\"",
            "\"View Diff\" = \"查看 Diff\"",
        ]
        let untranslated = translations.filter { !chinese.contains($0) }
        #expect(untranslated == [])
    }

    // MARK: - Visual audit

    @MainActor
    @Test("renders files and session-info audit frames when MIZAR_FILES_INFO_AUDIT_DIR is set")
    func renderFilesInfoAuditIfRequested() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_FILES_INFO_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }

        let output = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let busy = infoSnapshot(
            sessionId: "sess-82",
            title: "会话信息打磨",
            model: "Claude Opus 4.5",
            status: .replying,
            context: ContextPressure(
                window: 200_000,
                pressureTokens: 164_000,
                projectedTokens: 164_000,
                percent: 82,
                breakdown: ContextBreakdown(systemTokens: 18_000, toolsTokens: 26_000, messageTokens: 96_000),
            ),
            usage: TokenUsage(
                uncachedInputTokens: 16_000,
                outputTokens: 12_000,
                cacheReadTokens: 84_000,
                cacheWriteTokens: 2_000,
                billedInputTokens: 102_000,
            ),
            offline: false,
        )
        let remote = DelegationProvenance(
            delegationId: "del-remote",
            route: "remote",
            callerHostId: "host-caller",
            callerHostName: "Mac Studio",
            callerEngine: "codex",
            callerSessionId: "caller-session",
            callerTitle: "主控会话",
            promptPreview: "核对会话信息与离线说明",
        )
        let calm = infoSnapshot(
            sessionId: "sess-42",
            title: "远程委派的会话",
            model: "Codex",
            status: .replying,
            context: ContextPressure(
                window: 100_000,
                pressureTokens: 42_000,
                projectedTokens: 42_000,
                percent: 42,
                breakdown: ContextBreakdown(systemTokens: 8_000, toolsTokens: 10_000, messageTokens: 20_000),
            ),
            usage: TokenUsage(
                uncachedInputTokens: 9_000,
                outputTokens: 3_000,
                cacheReadTokens: 6_000,
                cacheWriteTokens: 1_000,
                billedInputTokens: 16_000,
            ),
            offline: true,
        )
        let warned = infoSnapshot(
            sessionId: "sess-92",
            title: "上下文告警",
            model: "Claude Opus 4.5",
            status: .completed,
            context: ContextPressure(
                window: nil,
                pressureTokens: nil,
                projectedTokens: nil,
                percent: 92,
                breakdown: nil,
            ),
            usage: TokenUsage(
                uncachedInputTokens: 4_000,
                outputTokens: 800,
                cacheReadTokens: 0,
                cacheWriteTokens: 100,
                billedInputTokens: 4_100,
            ),
            offline: false,
        )

        let files = filesSnapshot()
        let scenes: [(String, AnyView, CGSize, UIUserInterfaceStyle)] = [
            (
                "01-session-info-dark.png",
                AnyView(InfoAuditPage(
                    snapshot: busy,
                    hostName: "Studio Mac",
                    engine: .claude,
                    provenance: nil,
                    cwd: "/Users/mizar/Projects/DSH-Mizar",
                    dark: true,
                )),
                CGSize(width: 390, height: 1080),
                .dark,
            ),
            (
                "02-session-info-light.png",
                AnyView(InfoAuditPage(
                    snapshot: calm,
                    hostName: "Mac Studio",
                    engine: .codex,
                    provenance: remote,
                    cwd: "/Users/mizar/Projects/caller",
                    dark: false,
                )),
                CGSize(width: 390, height: 1080),
                .light,
            ),
            (
                "03-session-files-all-dark.png",
                AnyView(FilesAuditPage(snapshot: files, filter: .all, dark: true)),
                CGSize(width: 390, height: 980),
                .dark,
            ),
            (
                "04-session-files-all-light.png",
                AnyView(FilesAuditPage(snapshot: files, filter: .all, dark: false)),
                CGSize(width: 390, height: 980),
                .light,
            ),
            (
                "05-session-files-history-dark.png",
                AnyView(FilesAuditPage(snapshot: files, filter: .history, dark: true)),
                CGSize(width: 390, height: 980),
                .dark,
            ),
            (
                "06-session-info-92pct-dark.png",
                AnyView(InfoAuditPage(
                    snapshot: warned,
                    hostName: "Studio Mac",
                    engine: .claude,
                    provenance: nil,
                    cwd: "/Users/mizar/Projects/DSH-Mizar",
                    dark: true,
                )),
                CGSize(width: 390, height: 1080),
                .dark,
            ),
        ]

        for (fileName, view, size, style) in scenes {
            try await render(fileName, view, size: size, style: style, to: output)
        }
    }

    // MARK: - Helpers

    private func literalSidePlaneKeys(in relativePath: String) throws -> [String] {
        let source = try AppSourceContract.text(at: relativePath)
        let pattern = #"String\(localized:\s*"((?:[^"\\]|\\.)*)"\s*,\s*table:\s*SidePlaneTable\.name\)"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(source.startIndex..., in: source)
        return regex.matches(in: source, range: range).compactMap { match in
            guard let keyRange = Range(match.range(at: 1), in: source) else { return nil }
            let key = String(source[keyRange])
            return key.contains("\\") ? nil : key
        }
    }

    private func infoSnapshot(
        sessionId: String,
        title: String,
        model: String,
        status: SessionInfoStatus,
        context: ContextPressure,
        usage: TokenUsage,
        offline: Bool,
    ) -> SessionInfoSnapshot {
        SessionInfoSnapshot(
            identity: SessionInfoIdentity(hostId: "host-studio", sessionId: sessionId),
            workspace: "DSH-Mizar",
            sessionTitle: title,
            model: model,
            status: status,
            context: context,
            tokenUsage: usage,
            offline: offline,
        )
    }

    private func filesSnapshot() -> SessionFilesSnapshot {
        let delivered = SessionOutputFile(
            id: "docs/report.md",
            path: "docs/report.md",
            previewPath: "docs/report.md",
            fileName: "report.md",
            directory: "docs",
            kind: .markdown,
            delivered: DeliveredFile(path: "docs/report.md", detail: "根因报告"),
            isModified: true,
            isCreated: false,
            addedLines: 12,
            deletedLines: 3,
            latestTurn: 4,
        )
        let modified = SessionOutputFile(
            id: "Sources/App.swift",
            path: "Sources/App.swift",
            previewPath: "Sources/App.swift",
            fileName: "App.swift",
            directory: "Sources",
            kind: .source,
            delivered: nil,
            isModified: true,
            isCreated: false,
            addedLines: 40,
            deletedLines: 2,
            latestTurn: 6,
        )
        let names = [
            "docs/report.md",
            "Sources/App.swift",
            "docs/plan.md",
            "Notes.pdf",
            "shot.png",
            "schema.json",
            "README.md",
        ]
        let historyAges: [TimeInterval] = [90, 420, 1_800, 5_400, 14_400, 86_400, 172_800]
        let history = names.enumerated().map { index, path in
            SessionPreviewRecord(
                item: PreviewHistoryItem(
                    target: PreviewTarget(
                        sessionId: "sess-files",
                        hostId: "host-studio",
                        file: DeliveredFile(path: path),
                    ),
                    viewedAt: Date().addingTimeInterval(-historyAges[index]),
                ),
                isCachedOffline: true,
            )
        }
        return SessionFilesSnapshot(outputs: [delivered, modified], previewHistory: history)
    }

    @MainActor
    private func render(
        _ fileName: String,
        _ view: some View,
        size: CGSize,
        style: UIUserInterfaceStyle,
        to output: URL,
    ) async throws {
        let content = view
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.dynamicTypeSize, .large)
            .environment(\.displayScale, 3)
            .transaction { transaction in
                transaction.disablesAnimations = true
                transaction.animation = nil
            }
        let controller = UIHostingController(rootView: content)
        controller.overrideUserInterfaceStyle = style
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .systemGroupedBackground
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.backgroundColor = .systemGroupedBackground
        window.rootViewController = controller
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(160))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        window.isHidden = true
        window.rootViewController = nil
        let data = try #require(image.pngData())
        try data.write(to: output.appendingPathComponent(fileName), options: .atomic)
    }
}

private struct InfoAuditPage: View {
    let snapshot: SessionInfoSnapshot
    var hostName: String?
    var engine: AgentEngine
    var provenance: DelegationProvenance?
    var cwd: String?
    var dark: Bool

    var body: some View {
        SessionInfoContentView(
            snapshot: snapshot,
            hostName: hostName,
            engine: engine,
            provenance: provenance,
            cwd: cwd,
            topChromeInset: SessionSidePlane.FloatingTab.pageChromeTop,
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemGroupedBackground))
        .preferredColorScheme(dark ? .dark : .light)
    }
}

private struct FilesAuditPage: View {
    @State private var filter: SessionFilesFilter
    let snapshot: SessionFilesSnapshot
    var dark: Bool

    init(snapshot: SessionFilesSnapshot, filter: SessionFilesFilter, dark: Bool) {
        self.snapshot = snapshot
        self.dark = dark
        _filter = State(initialValue: filter)
    }

    var body: some View {
        SessionFilesContentView(
            snapshot: snapshot,
            filter: $filter,
            previewUnlocked: true,
            onOpenFile: { _ in },
            onOpenHistory: { _ in },
            onDeleteHistoryItem: { _ in },
            onClearHistory: {},
            topChromeInset: 16,
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemGroupedBackground))
        .preferredColorScheme(dark ? .dark : .light)
    }
}
