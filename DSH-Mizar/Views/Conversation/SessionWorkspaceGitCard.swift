//
//  SessionWorkspaceGitCard.swift
//  DSH-Mizar
//
//  Stage 1 of Git Detail & Native Unified Diff: the Liquid Glass card that
//  lives inside the top status dock's R=28 surface, and the sheet that shows
//  one file's unified patch in native SwiftUI.
//
//  The card draws no background of its own: the dock already supplies the
//  glass. Inner rows use `quaternarySystemFill` with concentric radii, and
//  the sheet uses system backgrounds so light and dark mode both read cleanly.
//

import SwiftUI
import MizarKit

// MARK: - Unified diff parser

/// Turns a unified `git diff` patch into renderable rows with line numbers.
enum UnifiedDiffParser {
    struct UnifiedDiffLine: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case fileHeader
            case hunkHeader
            case context
            case addition
            case deletion
            case meta
        }

        let id: Int
        let kind: Kind
        let text: String
        let oldLine: Int?
        let newLine: Int?
    }

    /// Parse a patch into display rows.
    ///
    /// Noisy git headers (`diff --git`, `index`, `---`, `+++`, mode lines) are
    /// dropped because the sheet already shows the path and status. Hunk
    /// headers keep their function context, and line numbers are tracked from
    /// each `@@ -a,b +c,d @@` range (including single-line hunks without a
    /// comma).
    static func parse(_ patch: String) -> [UnifiedDiffLine] {
        var result: [UnifiedDiffLine] = []
        var oldLine = 0
        var newLine = 0
        var inHunk = false
        var nextID = 0

        func append(
            _ kind: UnifiedDiffLine.Kind,
            _ text: String,
            old: Int?,
            new: Int?,
        ) {
            result.append(
                UnifiedDiffLine(
                    id: nextID,
                    kind: kind,
                    text: text,
                    oldLine: old,
                    newLine: new,
                ),
            )
            nextID += 1
        }

        for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.isEmpty { continue }

            if line.hasPrefix("@@") {
                if let range = parseHunkRange(line) {
                    oldLine = range.oldStart
                    newLine = range.newStart
                    inHunk = true
                    append(.hunkHeader, line.trimmingCharacters(in: .whitespaces), old: nil, new: nil)
                }
                continue
            }

            if line.hasPrefix("\\") {
                append(.meta, line.trimmingCharacters(in: .whitespaces), old: nil, new: nil)
                continue
            }

            if isNoisyGitHeader(line) {
                continue
            }

            if line.hasPrefix("Binary files ") || line.hasPrefix("Only in ") {
                append(.fileHeader, line, old: nil, new: nil)
                continue
            }

            guard inHunk else { continue }

            if line.hasPrefix("+") {
                append(.addition, String(line.dropFirst()), old: nil, new: newLine)
                newLine += 1
            } else if line.hasPrefix("-") {
                append(.deletion, String(line.dropFirst()), old: oldLine, new: nil)
                oldLine += 1
            } else if line.hasPrefix(" ") {
                append(.context, String(line.dropFirst()), old: oldLine, new: newLine)
                oldLine += 1
                newLine += 1
            } else {
                // Malformed or unexpected hunk body: keep it quiet rather than
                // dropping content the operator may need to read.
                append(.meta, line, old: nil, new: nil)
            }
        }
        return result
    }

    /// Split a repository path into its file name and optional directory.
    ///
    /// `a/b/Foo.swift` becomes `("Foo.swift", "a/b")`; `README.md` becomes
    /// `("README.md", nil)`.
    static func splitPath(_ path: String) -> (fileName: String, directory: String?) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.lastIndex(of: "/") else {
            return (trimmed, nil)
        }
        let file = String(trimmed[trimmed.index(after: slash)...])
        var directory = String(trimmed[..<slash])
        while directory.hasSuffix("/") { directory.removeLast() }
        return (
            file.isEmpty ? trimmed : file,
            directory.isEmpty ? nil : directory
        )
    }

    private static func isNoisyGitHeader(_ line: String) -> Bool {
        let prefixes = [
            "diff --git ",
            "index ",
            "--- ",
            "+++ ",
            "new file mode ",
            "deleted file mode ",
            "old mode ",
            "new mode ",
            "similarity index ",
            "rename from ",
            "rename to ",
            "copy from ",
            "copy to ",
        ]
        return prefixes.contains { line.hasPrefix($0) }
    }

    private static func parseHunkRange(_ line: String) -> (oldStart: Int, newStart: Int)? {
        guard let start = line.range(of: "@@"), let end = line.range(of: "@@", range: start.upperBound..<line.endIndex)
        else { return nil }
        let inner = line[start.upperBound..<end.lowerBound]
            .trimmingCharacters(in: .whitespaces)
        let tokens = inner.split(separator: " ")
        guard tokens.count >= 2,
              let oldStart = parseRangeStart(tokens[0], prefix: "-"),
              let newStart = parseRangeStart(tokens[1], prefix: "+")
        else { return nil }
        return (oldStart, newStart)
    }

    private static func parseRangeStart(_ token: Substring, prefix: Character) -> Int? {
        guard token.first == prefix else { return nil }
        let body = token.dropFirst()
        let first = body.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first
        guard let first else { return nil }
        return Int(first)
    }
}

// MARK: - Shared status badge

private func gitStatusLetter(_ status: WorkspaceGitFileStatus) -> String {
    switch status {
    case .modified: "M"
    case .added: "A"
    case .deleted: "D"
    case .renamed: "R"
    case .copied: "C"
    case .untracked: "?"
    }
}

private func gitStatusColor(_ status: WorkspaceGitFileStatus) -> Color {
    switch status {
    case .modified: Theme.waiting
    case .added: Theme.running
    case .deleted: Theme.failed
    case .renamed, .copied: Theme.question
    case .untracked: .secondary
    }
}

private struct GitStatusBadge: View {
    let status: WorkspaceGitFileStatus
    var size: CGFloat = 22

    var body: some View {
        let color = gitStatusColor(status)
        Text(verbatim: gitStatusLetter(status))
            .font(.system(size: size * 0.48, weight: .bold, design: .rounded))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(color.opacity(0.16)),
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Detail card

struct SessionWorkspaceGitCard: View {
    let summary: WorkspaceGitStatus
    let detail: WorkspaceGitDetail?
    let loading: Bool
    let errorMessage: String?
    let unlocked: Bool
    var maxCardHeight: CGFloat = 620
    let onRefresh: () -> Void
    let onSelectFile: (WorkspaceGitFileEntry) -> Void
    let onCopyPath: (String) -> Void
    let onAskAboutFile: ((String) -> Void)?
    let onOpenPaywall: () -> Void
    var onCollapse: (() -> Void)? = nil

    init(
        summary: WorkspaceGitStatus,
        detail: WorkspaceGitDetail?,
        loading: Bool,
        errorMessage: String?,
        unlocked: Bool,
        maxCardHeight: CGFloat = 620,
        onRefresh: @escaping () -> Void,
        onSelectFile: @escaping (WorkspaceGitFileEntry) -> Void,
        onCopyPath: @escaping (String) -> Void,
        onAskAboutFile: ((String) -> Void)? = nil,
        onOpenPaywall: @escaping () -> Void,
        onCollapse: (() -> Void)? = nil,
    ) {
        self.summary = summary
        self.detail = detail
        self.loading = loading
        self.errorMessage = errorMessage
        self.unlocked = unlocked
        self.maxCardHeight = maxCardHeight
        self.onRefresh = onRefresh
        self.onSelectFile = onSelectFile
        self.onCopyPath = onCopyPath
        self.onAskAboutFile = onAskAboutFile
        self.onOpenPaywall = onOpenPaywall
        self.onCollapse = onCollapse
    }

    private var effectiveSummary: WorkspaceGitStatus {
        detail?.summary ?? summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if effectiveSummary.files > 0 || detail != nil {
                summaryRow
            }
            content
                .transition(.opacity)
        }
        .padding(16)
        .contentShape(.rect)
        .animation(Motion.pick(.mizarSmooth), value: detail?.entries.count)
        .accessibilityIdentifier("git.card")
    }

    // MARK: Header

    private var branchLabel: String {
        if let branch = detail?.branch?.trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty {
            return branch
        }
        if detail?.detached == true { return String(localized: "HEAD detached") }
        return String(localized: "Workspace changes")
    }

    private var headerLeft: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accentText)
            Text(verbatim: branchLabel)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color(.tertiarySystemFill), in: Capsule())
            if let head = detail?.head, !head.isEmpty {
                Text(verbatim: String(head.prefix(7)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let onCollapse {
                Button(action: onCollapse) {
                    HStack(spacing: 8) {
                        headerLeft
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Collapse Git details"))
            } else {
                headerLeft
                Spacer(minLength: 0)
            }
            Button(action: onRefresh) {
                Group {
                    if loading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 32, height: 32)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityLabel(Text("Refresh workspace changes"))
            .accessibilityIdentifier("git.refresh")
            if let onCollapse {
                Button(action: onCollapse) {
                    Image(systemName: "chevron.up")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Collapse Git details"))
                .accessibilityIdentifier("git.collapse")
            }
        }
    }

    // MARK: Summary & diffstat

    private var summaryRow: some View {
        let numbers = effectiveSummary
        let total = numbers.additions + numbers.deletions
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: numbers.files == 1 ? String(localized: "1 file") : String(format: String(localized: "%lld files"), numbers.files))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(verbatim: "+\(numbers.additions)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.running)
                Text(verbatim: "−\(numbers.deletions)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.failed)
                Spacer(minLength: 0)
            }
            if total > 0 {
                GeometryReader { geometry in
                    let width = max(0, geometry.size.width)
                    let denominator = CGFloat(max(total, 1))
                    let addWidth = width * CGFloat(max(numbers.additions, 0)) / denominator
                    HStack(spacing: 0) {
                        if numbers.additions > 0 {
                            Rectangle()
                                .fill(Theme.running)
                                .frame(width: addWidth)
                        }
                        if numbers.deletions > 0 {
                            Rectangle()
                                .fill(Theme.failed)
                                .frame(width: max(0, width - (numbers.additions > 0 ? addWidth : 0)))
                        }
                    }
                }
                .frame(height: 5)
                .clipShape(Capsule())
                .background(Capsule().fill(Color(.quaternarySystemFill)))
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        if !unlocked {
            lockedState
        } else if loading && detail == nil {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading workspace changes…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 84)
        } else if let errorMessage, detail == nil {
            VStack(spacing: 8) {
                Text(verbatim: errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again", action: onRefresh)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accentText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        } else if let detail {
            if detail.entries.isEmpty {
                cleanRow
            } else {
                fileList(detail)
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("No workspace changes")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
        }
    }

    private var lockedState: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Git details & diff preview")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            Text("Available with a paid relay plan, LAN connection, or self-hosted server.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onOpenPaywall) {
                Text("View plans")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("git.plans")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.quaternarySystemFill)),
        )
        .accessibilityIdentifier("git.card.locked")
    }

    private var cleanRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Theme.running)
            Text("Working tree is clean")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.quaternarySystemFill)),
        )
        .accessibilityIdentifier("git.card.clean")
    }

    private func fileList(_ detail: WorkspaceGitDetail) -> some View {
        let listCap = maxListHeight(truncated: detail.truncated)
        return VStack(alignment: .leading, spacing: 6) {
            if detail.entries.count <= 24 {
                AppleCardHeightCap(maxHeight: listCap) {
                    ViewThatFits(in: .vertical) {
                        VStack(spacing: 4) {
                            ForEach(detail.entries) { entry in
                                fileRow(entry)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .fixedSize(horizontal: false, vertical: true)
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 4) {
                                ForEach(detail.entries) { entry in
                                    fileRow(entry)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .scrollIndicators(.automatic)
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 4) {
                        ForEach(detail.entries) { entry in
                            fileRow(entry)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: listCap)
            }

            if detail.truncated {
                Text(verbatim: String(format: String(localized: "Showing top %lld changed files"), detail.entries.count))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityIdentifier("git.truncated")
            }
        }
    }

    private func maxListHeight(truncated: Bool) -> CGFloat {
        let overhead: CGFloat = truncated ? 156 : 134
        return max(200, maxCardHeight - overhead)
    }

    private func fileRow(_ entry: WorkspaceGitFileEntry) -> some View {
        let parts = UnifiedDiffParser.splitPath(entry.path)
        return Button {
            onSelectFile(entry)
        } label: {
            HStack(spacing: 9) {
                GitStatusBadge(status: entry.status)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: parts.fileName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let oldPath = entry.oldPath, !oldPath.isEmpty {
                        Text(verbatim: "\(oldPath) → \(parts.directory ?? parts.fileName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    } else if let directory = parts.directory {
                        Text(verbatim: directory)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                Spacer(minLength: 4)

                if entry.isBinary {
                    Text(verbatim: "BIN")
                        .font(.caption2.weight(.semibold).monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                } else {
                    HStack(spacing: 4) {
                        if entry.additions > 0 {
                            Text(verbatim: "+\(entry.additions)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Theme.running)
                        }
                        if entry.deletions > 0 {
                            Text(verbatim: "−\(entry.deletions)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Theme.failed)
                        }
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.quaternarySystemFill)),
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onCopyPath(entry.path)
            } label: {
                Label("Copy path", systemImage: "doc.on.doc")
            }
            if let onAskAboutFile {
                Button {
                    onAskAboutFile(entry.path)
                } label: {
                    Label("Ask agent about this file", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
        }
        .accessibilityIdentifier("git.entry.\(entry.path)")
    }
}

// MARK: - Native unified diff sheet

struct WorkspaceGitDiffSheet: View {
    let entry: WorkspaceGitFileEntry
    let diff: WorkspaceGitFileDiff?
    let loading: Bool
    let errorMessage: String?
    let onReload: () -> Void
    let onCopyPath: () -> Void
    let onDismiss: () -> Void

    @State private var wrapLines: Bool

    init(
        entry: WorkspaceGitFileEntry,
        diff: WorkspaceGitFileDiff?,
        loading: Bool,
        errorMessage: String?,
        onReload: @escaping () -> Void,
        onCopyPath: @escaping () -> Void,
        onDismiss: @escaping () -> Void,
    ) {
        self.entry = entry
        self.diff = diff
        self.loading = loading
        self.errorMessage = errorMessage
        self.onReload = onReload
        self.onCopyPath = onCopyPath
        self.onDismiss = onDismiss
        _wrapLines = State(
            initialValue: UserDefaults.standard.bool(forKey: MizarSettings.wrapCodeBlocksKey),
        )
    }

    private var pathParts: (fileName: String, directory: String?) {
        UnifiedDiffParser.splitPath(entry.path)
    }

    private var parsedLines: [UnifiedDiffParser.UnifiedDiffLine] {
        guard let diff, !diff.isBinary, !diff.patch.isEmpty else { return [] }
        return UnifiedDiffParser.parse(diff.patch)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                metadataBar
                Divider()
                    .opacity(0.5)
                content
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text(verbatim: pathParts.fileName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let directory = pathParts.directory {
                            Text(verbatim: directory)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: onDismiss)
                        .accessibilityIdentifier("git.diff.done")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        wrapLines.toggle()
                    } label: {
                        Image(systemName: wrapLines ? "arrow.turn.down.left" : "text.alignleft")
                    }
                    .accessibilityLabel(Text(wrapLines ? "Disable line wrapping" : "Wrap lines"))
                    .accessibilityIdentifier("git.diff.wrap")

                    Button(action: onCopyPath) {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel(Text("Copy path"))
                    .accessibilityIdentifier("git.diff.copy")
                }
            }
        }
        .accessibilityIdentifier("git.diff.sheet")
    }

    private var metadataBar: some View {
        HStack(spacing: 8) {
            GitStatusBadge(status: entry.status, size: 20)
            Text(verbatim: entry.path)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            if let diff {
                if !diff.isBinary {
                    Text(verbatim: "+\(diff.additions)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.running)
                    Text(verbatim: "−\(diff.deletions)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.failed)
                }
                if diff.truncated {
                    Text("Diff truncated")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.waiting)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.waiting.opacity(0.14), in: Capsule())
                        .accessibilityIdentifier("git.diff.truncated")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if loading && diff == nil {
            VStack(spacing: 10) {
                ProgressView()
                Text("Loading diff…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, diff == nil {
            ContentUnavailableView {
                Label("Diff unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("Try again", action: onReload)
            }
        } else if diff?.isBinary == true {
            ContentUnavailableView(
                "Binary file",
                systemImage: "doc.zipper",
                description: Text("Diff preview is not available for binary files."),
            )
        } else if diff == nil || parsedLines.isEmpty {
            ContentUnavailableView(
                "No textual diff",
                systemImage: "doc.text",
                description: Text("No line changes to display for this file."),
            )
        } else {
            diffScrollView
        }
    }

    private var diffScrollView: some View {
        GeometryReader { geometry in
            let viewportWidth = max(0, geometry.size.width)
            ScrollView(.vertical) {
                if wrapLines {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        rows(minWidth: viewportWidth, wrapped: true)
                    }
                } else {
                    ScrollView(.horizontal) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            rows(minWidth: viewportWidth, wrapped: false)
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
    }

    @ViewBuilder
    private func rows(minWidth: CGFloat, wrapped: Bool) -> some View {
        ForEach(parsedLines) { line in
            diffRow(line, minWidth: minWidth, wrapped: wrapped)
        }
    }

    @ViewBuilder
    private func diffRow(
        _ line: UnifiedDiffParser.UnifiedDiffLine,
        minWidth: CGFloat,
        wrapped: Bool,
    ) -> some View {
        switch line.kind {
        case .hunkHeader:
            Text(verbatim: line.text)
                .font(.caption.monospaced())
                .foregroundStyle(Theme.accentText)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(minWidth: minWidth, maxWidth: wrapped ? .infinity : nil, alignment: .leading)
                .background(Theme.question.opacity(0.1))
        case .fileHeader:
            Text(verbatim: line.text)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(minWidth: minWidth, maxWidth: wrapped ? .infinity : nil, alignment: .leading)
        case .meta:
            Text(verbatim: line.text)
                .italic()
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .frame(minWidth: minWidth, maxWidth: wrapped ? .infinity : nil, alignment: .leading)
        case .context, .addition, .deletion:
            codeRow(line, minWidth: minWidth, wrapped: wrapped)
        }
    }

    private func codeRow(
        _ line: UnifiedDiffParser.UnifiedDiffLine,
        minWidth: CGFloat,
        wrapped: Bool,
    ) -> some View {
        let rowBackground: Color = switch line.kind {
        case .addition: Theme.running.opacity(0.14)
        case .deletion: Theme.failed.opacity(0.14)
        default: .clear
        }
        let sign: String = switch line.kind {
        case .addition: "+"
        case .deletion: "−"
        default: " "
        }
        let signColor: Color = switch line.kind {
        case .addition: Theme.running
        case .deletion: Theme.failed
        default: .clear
        }
        return HStack(alignment: .top, spacing: 0) {
            Text(verbatim: line.oldLine.map(String.init) ?? "")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Text(verbatim: line.newLine.map(String.init) ?? "")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Text(verbatim: sign)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(signColor)
                .frame(width: 16, alignment: .center)
            Text(verbatim: line.text)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: !wrapped, vertical: true)
                .frame(maxWidth: wrapped ? .infinity : nil, alignment: .leading)
                .padding(.trailing, 10)
        }
        .padding(.vertical, 2)
        .frame(minWidth: minWidth, maxWidth: wrapped ? .infinity : nil, alignment: .leading)
        .background(rowBackground)
    }
}
