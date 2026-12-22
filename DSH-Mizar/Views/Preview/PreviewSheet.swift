//
//  PreviewSheet.swift
//  DSH-Mizar
//
//  The preview sheet: one file, opened by a tap, drawn in the system's bottom
//  sheet above the conversation.
//
//  It is deliberately *not* a drawer page any more. A delivered file is a thing
//  the operator asked to look at, so it arrives over the screen and leaves when
//  it is closed -- rather than occupying a third of the drawer next to the turns
//  and the subagents, where a document had to fit in a 300-point column.
//
//  The chrome is the app's own, and only the app's own: a circular share button
//  on the left, the file's original name in the middle, and on the right a
//  circular close button — or, for source, only the code options menu. QuickLook
//  draws its own system bar inside a Word document; that is the system's chrome
//  and the requirement is that there is no *second app* toolbar, which there is
//  not.
//

import MizarKit
import SwiftUI

/// The preview sheet's content, presented by ``MizarShell`` from the scene.
struct PreviewSheet: View {
    /// The file this sheet was opened for. Used for the close path, and to make
    /// sure a late export belongs to this request.
    let request: PreviewRequest

    @Environment(PreviewCenter.self) private var preview
    @Environment(AppModel.self) private var model
    /// The account screen, offered by the locked state to a free account.
    @State private var showingPaywall = false
    /// What the share button anchors to on iPad.
    @State private var shareAnchor: UIView?
    /// Whether a share copy is being prepared.
    @State private var exporting = false
    /// Why a share could not be prepared, when it could not. Drawn as a floating
    /// capsule rather than a bar, so it never interrupts the soft top edge.
    @State private var shareNote: String?
    /// The source file's language and length, reported by ``SourcePreview``.
    @State private var sourceMetadata: SourcePreviewMetadata?
    /// Whether source lines wrap. Same switch as conversation code blocks.
    @State private var sourceWrapLines = UserDefaults.standard.bool(forKey: MizarSettings.wrapCodeBlocksKey)
    /// Incremented to present the system find bar over the source view.
    @State private var sourceFindToken = 0
    /// The "Copied" capsule. Clears itself after a moment.
    @State private var sourceCopied = false
    /// The uncommitted git row for this file, when the workspace has one.
    @State private var matchedGitEntry: WorkspaceGitFileEntry?
    @State private var showingGitDiff = false
    @State private var gitDiff: WorkspaceGitFileDiff?
    @State private var gitDiffLoading = false
    @State private var gitDiffError: String?
    /// Set by a visual audit so the Diff button can be drawn without a host.
    var auditGitEntry: WorkspaceGitFileEntry?

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.paneBackground)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { previewToolbar }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
        }
        .background(Theme.paneBackground)
        .overlay(alignment: .top) {
            if let shareNote {
                Text(shareNote)
                    .font(.caption)
                    .foregroundStyle(Theme.waiting)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidCapsule(interactive: false)
                    .padding(.top, 8)
                    .padding(.horizontal, 20)
                    .accessibilityIdentifier("preview.share.error")
            }
        }
        .overlay(alignment: .bottom) {
            if sourceCopied {
                Text(String(localized: "Code copied", table: SidePlaneTable.name))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .liquidCapsule(interactive: false)
                    .padding(.bottom, 28)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.snappy(duration: 0.25), value: sourceCopied)
        .mizarFeedback(.success, trigger: sourceCopied) { _, isCopied in isCopied }
        .task(id: sourceCopied) {
            guard sourceCopied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            sourceCopied = false
        }
        .task(id: request.id) {
            matchedGitEntry = nil
            showingGitDiff = false
            gitDiff = nil
            gitDiffError = nil
            gitDiffLoading = false
            if let auditGitEntry {
                matchedGitEntry = auditGitEntry
                return
            }
            guard model.workspaceGitDetailUnlocked, model.isConnected, !request.sessionId.isEmpty else { return }
            let read = await model.workspaceGitDetail(for: request.sessionId)
            guard !Task.isCancelled else { return }
            guard case .detail(let detail?) = read else { return }
            let root = model.sessions.first { $0.sessionId == request.sessionId }?.cwd
            matchedGitEntry = SessionFilesAggregator.matchGitPath(
                request.target.path,
                in: detail.entries,
                workspaceRoot: root,
            )
        }
        .sheet(isPresented: $showingGitDiff) {
            if let entry = matchedGitEntry {
                WorkspaceGitDiffSheet(
                    entry: entry,
                    diff: gitDiff,
                    loading: gitDiffLoading,
                    errorMessage: gitDiffError,
                    onReload: { loadGitDiff(entry) },
                    onCopyPath: { UIPasteboard.general.string = entry.path },
                    onDismiss: { showingGitDiff = false },
                )
            }
        }
        .onChange(of: preview.state) { _, _ in
            if preview.current?.kind != .source {
                sourceMetadata = nil
                sourceWrapLines = UserDefaults.standard.bool(forKey: MizarSettings.wrapCodeBlocksKey)
                sourceFindToken = 0
            }
        }
        // No identifier on this container: SwiftUI propagates a container's
        // accessibility identifier to every element below it, which would replace
        // the share/close buttons' and the viewers' own identifiers with one
        // name for the whole sheet.
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var previewToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            shareButton
        }
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel(Text(title))
                    .accessibilityIdentifier("preview.title")
                if let meta = sourceMetadata, preview.current?.kind == .source {
                    sourceSubtitle(meta)
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if matchedGitEntry != nil {
                Button {
                    guard let entry = matchedGitEntry else { return }
                    showingGitDiff = true
                    loadGitDiff(entry)
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .accessibilityLabel(Text(String(localized: "View Diff", table: SidePlaneTable.name)))
                .accessibilityIdentifier("preview.diff")
            }
            if preview.current?.kind == .source {
                codeMenu
                    .disabled(sourceMetadata == nil)
            } else {
                closeButton
            }
        }
    }

    private func loadGitDiff(_ entry: WorkspaceGitFileEntry) {
        gitDiffLoading = true
        gitDiffError = nil
        let sessionId = request.sessionId
        let path = entry.path
        Task { @MainActor in
            let answer = await model.workspaceGitDiff(for: sessionId, path: path)
            guard matchedGitEntry?.path == path else { return }
            gitDiffLoading = false
            switch answer {
            case .diff(let diff):
                gitDiff = diff
                gitDiffError = nil
            case .locked:
                gitDiff = nil
                gitDiffError = nil
            case .unsupported:
                gitDiff = nil
                gitDiffError = String(localized: "The computer does not support this yet.")
            case .failed:
                gitDiff = nil
                gitDiffError = String(localized: "Could not load workspace changes")
            }
        }
    }

    /// Language and length. The caption identifier stays on the bottom pill
    /// when that pill is showing, so VoiceOver does not hear it twice.
    @ViewBuilder
    private func sourceSubtitle(_ meta: SourcePreviewMetadata) -> some View {
        let label = Text(verbatim: "\(meta.language.displayName) · \(lineCountText(meta.lineCount))")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        if meta.truncated || meta.encoding != .utf8 {
            label
        } else {
            label.accessibilityIdentifier("preview.source.caption")
        }
    }

    private func lineCountText(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 line", table: SidePlaneTable.name)
            : String(format: String(localized: "%lld lines", table: SidePlaneTable.name), Int64(count))
    }

    private var codeMenu: some View {
        Menu {
            Button {
                sourceFindToken += 1
            } label: {
                Label(String(localized: "Find in file", table: SidePlaneTable.name), systemImage: "magnifyingglass")
            }
            Button {
                guard let text = sourceMetadata?.rawText else { return }
                UIPasteboard.general.string = text
                sourceCopied = true
            } label: {
                Label(String(localized: "Copy code", table: SidePlaneTable.name), systemImage: "doc.on.doc")
            }
            Button {
                sourceWrapLines.toggle()
            } label: {
                // Two literals: `String(localized:)` only accepts a localization
                // value, and a runtime ternary collapses to `String`.
                if sourceWrapLines {
                    Label(String(localized: "Don't wrap lines", table: SidePlaneTable.name), systemImage: "text.alignleft")
                } else {
                    Label(String(localized: "Wrap lines", table: SidePlaneTable.name), systemImage: "arrow.turn.down.left")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Text(String(localized: "Code options", table: SidePlaneTable.name)))
        .accessibilityIdentifier("preview.code.menu")
    }

    /// The file's original name, falling back to the cache's own when the
    /// request did not carry one.
    private var title: String {
        if let name = preview.current?.name, !name.isEmpty { return name }
        return String(localized: "Preview", table: SidePlaneTable.name)
    }

    private var canShare: Bool {
        guard model.previewUnlocked else { return false }
        if case .ready = preview.state { return true }
        return false
    }

    private var shareButton: some View {
        Button {
            share()
        } label: {
            Image(systemName: "square.and.arrow.up")
        }
        .disabled(!canShare || exporting)
        .accessibilityLabel(Text(String(localized: "Share file", table: SidePlaneTable.name)))
        .accessibilityIdentifier("preview.share")
        // The unit that pins the popover on iPad. Zero-sized on purpose: the
        // button's own frame is the anchor.
        .background {
            ShareAnchorView { shareAnchor = $0 }
                .frame(width: 0, height: 0)
        }
    }

    private var closeButton: some View {
        Button {
            preview.dismiss(requestId: request.id)
        } label: {
            Image(systemName: "xmark")
        }
        .accessibilityLabel(Text(String(localized: "Close preview", table: SidePlaneTable.name)))
        .accessibilityIdentifier("preview.close")
    }

    // MARK: - Body

    @ViewBuilder
    private var content: some View {
        // The policy is drawn rather than hidden behind a dead tap: whatever
        // route the phone is on, the sheet itself says why the preview is not
        // running and what changes it. Same instinct as the composer's locked
        // attachments -- a refusal that only no-ops is a bug report.
        if !model.previewUnlocked {
            locked
        } else {
            switch preview.state {
            case .empty:
                message(
                    symbol: "eye",
                    title: String(localized: "No preview yet", table: SidePlaneTable.name),
                    detail: String(localized: "Nothing should be here. Close and open a file.", table: SidePlaneTable.name),
                    identifier: "preview.empty",
                )

            case .loading(let progress):
                loading(progress)

            case .ready(let url, let unconfirmed):
                viewer(url: url)
                    .overlay(alignment: .bottom) {
                        // Only when the copy is old: a preview read from the computer
                        // just now has nothing to explain.
                        if unconfirmed {
                            Text(String(localized: "Saved copy — shown without asking the computer", table: SidePlaneTable.name))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .liquidCapsule(interactive: false)
                                .padding(.bottom, 10)
                                .accessibilityIdentifier("preview.cachedNote")
                        }
                    }

            case .unsupported:
                message(
                    symbol: "doc.questionmark",
                    title: preview.current?.name ?? String(localized: "This file", table: SidePlaneTable.name),
                    detail: String(localized: "This kind of file cannot be previewed yet. It can still be opened on the computer.", table: SidePlaneTable.name),
                    identifier: "preview.unsupported",
                )

            case .failed(let reason):
                failure(reason)
            }
        }
    }

    @ViewBuilder
    private func viewer(url: URL) -> some View {
        switch preview.current?.kind ?? .other {
        case .markdown:
            MarkdownPreview(url: url)
        case .pdf:
            PDFPreview(url: url)
        case .word:
            DocumentPreview(url: url)
        case .source:
            SourcePreview(
                url: url,
                fileName: preview.current?.name,
                wrapLines: sourceWrapLines,
                findRequestToken: sourceFindToken,
                onMetadata: { sourceMetadata = $0 },
            )
        case .image:
            ImagePreview(url: url)
        case .other:
            // Unreachable: a file with no viewer never reaches `ready`. Kept
            // exhaustive so a new kind is a compile error here rather than a
            // blank sheet.
            message(
                symbol: "doc",
                title: preview.current?.name ?? "",
                detail: String(localized: "This kind of file cannot be previewed yet.", table: SidePlaneTable.name),
                identifier: "preview.unsupported",
            )
        }
    }

    // MARK: - States

    private func loading(_ progress: Double?) -> some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text(String(localized: "Reading from the computer…", table: SidePlaneTable.name))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 180)
                Text(progress, format: .percent.precision(.fractionLength(0)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier("preview.loading")
    }

    private func failure(_ reason: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title3)
                .foregroundStyle(Theme.waiting)
            Text(PublicErrorPresenter.message(
                from: reason,
                fallback: String(localized: "The preview could not be loaded. Try again."),
                context: .preview,
            ))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
            Button(String(localized: "Try again", table: SidePlaneTable.name)) {
                preview.retry()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(Theme.accentText)
            .accessibilityIdentifier("preview.retry")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier("preview.failed")
    }

    /// The locked-out state: which door is closed, and how to open it.
    ///
    /// Two different closures for two different reasons. A plan is a purchase,
    /// so that one offers the account screen the composer's locked attachments
    /// offer. The punched path is not a purchase at all -- the operator already
    /// chose it in Settings -- so its sentence names the switch that changes it
    /// instead of a shop that cannot.
    @ViewBuilder
    private var locked: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock")
                .font(.title3)
                .foregroundStyle(.tertiary)
            if !model.advancedFeaturesUnlocked {
                Text(String(localized: "This preview needs a paid account", table: SidePlaneTable.name))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(String(
                    localized: "Files are read off the computer and through the relay, which is part of the paid plan. On a local network link, preview is free for every account.",
                    table: SidePlaneTable.name,
                ))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                Button {
                    showingPaywall = true
                } label: {
                    Text(String(localized: "See the account", table: SidePlaneTable.name))
                        .foregroundStyle(Theme.onAccent)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Text(String(localized: "Preview is not available over P2P direct", table: SidePlaneTable.name))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(String(
                    localized: "P2P direct connections do not carry file previews yet. Turn P2P direct off in Settings → Transfer, or connect over the local network or the relay.",
                    table: SidePlaneTable.name,
                ))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier("preview.locked")
        .sheet(isPresented: $showingPaywall) {
            NavigationStack {
                AccountScreen()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(String(localized: "Done", table: SidePlaneTable.name)) { showingPaywall = false }
                        }
                    }
            }
        }
    }

    private func message(
        symbol: String,
        title: String,
        detail: String,
        identifier: String,
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Sharing

    /// Prepare a copy of the *cached* file under its own name and hand it to the
    /// system's share sheet.
    ///
    /// The copy happens off the main thread; the state changes come back to it.
    /// Before the sheet is presented the request is checked again -- a close or
    /// a host switch in between means there is nothing to share from, and a
    /// share sheet over a closed preview is the wrong window.
    private func share() {
        guard case .ready(let url, _) = preview.state else { return }
        shareNote = nil
        exporting = true
        let name = preview.current?.name ?? url.lastPathComponent
        Task {
            let prepared = await Task.detached(priority: .userInitiated) {
                try? PreviewShareExports.make(from: url, preferredName: name)
            }.value
            exporting = false
            guard let export = prepared else {
                shareNote = String(localized: "The share file could not be prepared.", table: SidePlaneTable.name)
                return
            }
            guard preview.presented?.id == request.id, let anchor = shareAnchor else {
                // Nothing on screen asked for this any more. The copy is
                // removed; the cache is untouched.
                PreviewShareExports.discard(export)
                return
            }
            SharePresenter.present(items: [export.fileURL], anchoredTo: anchor) {
                // Whatever the destination did, this share's directory goes.
                // The filename it was given was the original one, never the
                // cache's hashed name.
                Task.detached(priority: .utility) {
                    PreviewShareExports.discard(export)
                }
            }
        }
    }
}

// MARK: - The icon

/// The file's badge: a document with its kind on it.
///
/// The same shape the composer's attachment chip uses, so a file looks like a
/// file wherever it appears in the app.
struct DeliveredFileIcon: View {
    let kind: PreviewKind
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Color.accentColor.opacity(0.14))
            Image(systemName: symbol)
                .font(.system(size: size * 0.52, weight: .regular))
                .foregroundStyle(Theme.accentText)
            Text(kind.badge)
                .font(.system(size: size * 0.24, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.onAccent)
                .padding(.horizontal, size * 0.1)
                .padding(.vertical, size * 0.03)
                .background(Color.accentColor, in: Capsule())
                .offset(y: size * 0.26)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// An image gets the photo glyph; everything else keeps the page.
    private var symbol: String {
        switch kind {
        case .image: "photo.fill"
        default: "doc.fill"
        }
    }
}
