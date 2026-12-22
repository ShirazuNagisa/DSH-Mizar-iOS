//
//  SessionFilesPanel.swift
//  DSH-Mizar
//
//  The drawer's middle page: files this session delivered or changed, and the
//  files the operator has already opened here. Repository status stays on the
//  Git orb. A row opens the preview sheet; a diff, when there is one, is a
//  button on that sheet.
//

import MizarKit
import SwiftUI

enum SessionFilesFilter: String, CaseIterable, Identifiable {
    case all
    case delivered
    case modified
    case history

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .all: "All"
        case .delivered: "Delivered"
        case .modified: "Modified"
        case .history: "Preview History"
        }
    }
}

struct SessionFilesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(PreviewCenter.self) private var preview
    @Environment(TurnIndex.self) private var index
    @State private var filter: SessionFilesFilter = .all
    @State private var snapshot: SessionFilesSnapshot = .empty

    var body: some View {
        SessionFilesContentView(
            snapshot: snapshot,
            filter: $filter,
            previewUnlocked: model.previewUnlocked,
            onOpenFile: openOutput,
            onOpenHistory: openHistory,
            onDeleteHistoryItem: deleteHistory,
            onClearHistory: clearHistory,
        )
        .task(id: "\(sessionId)-\(preview.historyRevision)-\(turnStamp)") {
            await reload()
        }
        .accessibilityIdentifier("sessionFiles.page")
    }

    private var sessionId: String { model.selectedSessionId ?? "" }

    private var turnStamp: Int {
        guard index.sessionId == sessionId else { return 0 }
        return index.turns.count
    }

    private func reload() async {
        let sessionId = sessionId
        guard !sessionId.isEmpty else {
            snapshot = .empty
            return
        }
        let items = await preview.historyItems(for: sessionId)
        let cached = await preview.cachedItemIds(for: items)
        let turns = index.sessionId == sessionId ? index.turns : []
        let narrative = model.narrativeState(for: sessionId)
        let root = model.sessions.first { $0.sessionId == sessionId }?.cwd
        var gitPaths: [String] = []
        if model.workspaceGitDetailUnlocked, model.isConnected {
            if case .detail(let detail?) = await model.workspaceGitDetail(for: sessionId) {
                gitPaths = detail.entries.map(\.path)
            }
        }
        guard !Task.isCancelled else { return }
        snapshot = SessionFilesAggregator.aggregate(
            turns: turns,
            narrative: narrative,
            previewHistory: items,
            cachedIds: cached,
            workspaceRoot: root,
            gitPaths: gitPaths,
        )
    }

    private func openOutput(_ file: SessionOutputFile) {
        guard let path = file.previewPath, !sessionId.isEmpty else { return }
        preview.present(DeliveredFile(path: path, detail: file.detail), sessionId: sessionId)
    }

    private func openHistory(_ record: SessionPreviewRecord) {
        guard !sessionId.isEmpty else { return }
        preview.present(record.item.target.file, sessionId: sessionId)
    }

    private func deleteHistory(_ record: SessionPreviewRecord) {
        let sessionId = sessionId
        guard !sessionId.isEmpty else { return }
        Task { await preview.removeHistoryItem(id: record.id, sessionId: sessionId) }
    }

    private func clearHistory() {
        let sessionId = sessionId
        guard !sessionId.isEmpty else { return }
        Task { await preview.clearHistory(for: sessionId) }
    }
}

/// The files page without a host, so a visual audit can render every filter.
struct SessionFilesContentView: View {
    let snapshot: SessionFilesSnapshot
    @Binding var filter: SessionFilesFilter
    var previewUnlocked: Bool
    var onOpenFile: (SessionOutputFile) -> Void
    var onOpenHistory: (SessionPreviewRecord) -> Void
    var onDeleteHistoryItem: (SessionPreviewRecord) -> Void
    var onClearHistory: () -> Void
    /// Air the floating segmented control occupies above this page. Tests can
    /// pass a shorter inset; the drawer uses the control's own chrome height.
    var topChromeInset: CGFloat = SessionSidePlane.FloatingTab.pageChromeTop

    @State private var confirmingClear = false
    @Namespace private var pillSpace
    @Environment(\.colorScheme) private var colorScheme

    private static let historyPreviewLimit = 5

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if showsOutputs {
                    outputCard
                }
                if showsHistory {
                    historyCard
                }
                if showsEmpty {
                    emptyState
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollIndicators(.hidden)
        // The scroll view fills the drawer. The filter sits in the top
        // safe-area bar, so the soft edge lives behind that bar and the
        // resting cards start sharp below it. An outer top padding would
        // put the blur on the pills instead.
        .safeAreaBar(edge: .top, spacing: 0) {
            filterBar
                .padding(.horizontal, 16)
                .padding(.top, topChromeInset)
                .padding(.bottom, 8)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            Text(verbatim: " ")
                .font(.system(size: 1))
                .frame(height: 1)
                .blendMode(.destinationOver)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .confirmationDialog(
            String(localized: "Clear preview history?", table: SidePlaneTable.name),
            isPresented: $confirmingClear,
            titleVisibility: .visible,
        ) {
            Button(String(localized: "Clear", table: SidePlaneTable.name), role: .destructive) {
                onClearHistory()
            }
            Button(String(localized: "Cancel", table: SidePlaneTable.name), role: .cancel) {}
        } message: {
            Text(String(localized: "Clearing preview history keeps saved copies on this phone.", table: SidePlaneTable.name))
        }
    }

    private var showsOutputs: Bool {
        switch filter {
        case .all: return !snapshot.outputs.isEmpty
        case .delivered: return !snapshot.deliveredOutputs.isEmpty
        case .modified: return !snapshot.modifiedOutputs.isEmpty
        case .history: return false
        }
    }

    private var showsHistory: Bool {
        switch filter {
        case .all, .history: return !snapshot.previewHistory.isEmpty
        case .delivered, .modified: return false
        }
    }

    private var showsEmpty: Bool {
        switch filter {
        case .all: return snapshot.outputs.isEmpty && snapshot.previewHistory.isEmpty
        case .delivered: return snapshot.deliveredOutputs.isEmpty
        case .modified: return snapshot.modifiedOutputs.isEmpty
        case .history: return snapshot.previewHistory.isEmpty
        }
    }

    private var visibleOutputs: [SessionOutputFile] {
        switch filter {
        case .all: return snapshot.outputs
        case .delivered: return snapshot.deliveredOutputs
        case .modified: return snapshot.modifiedOutputs
        case .history: return []
        }
    }

    private var visibleHistory: [SessionPreviewRecord] {
        if filter == .history { return snapshot.previewHistory }
        return Array(snapshot.previewHistory.prefix(Self.historyPreviewLimit))
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SessionFilesFilter.allCases) { item in
                    filterPill(item)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }

    private func filterPill(_ item: SessionFilesFilter) -> some View {
        let selected = filter == item
        let count = pillCount(item)
        return Button {
            withAnimation(.mizarBouncy) { filter = item }
        } label: {
            HStack(spacing: 4) {
                Text(String(localized: String.LocalizationValue(item.titleKey), table: SidePlaneTable.name))
                if count > 0 {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                }
            }
            .font(.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(selected ? .primary : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14))
                        .matchedGeometryEffect(id: "files-pill", in: pillSpace)
                } else {
                    Capsule().fill(Color.primary.opacity(0.05))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sessionFiles.filter.\(item.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pillCount(_ item: SessionFilesFilter) -> Int {
        switch item {
        case .all: return snapshot.outputs.count
        case .delivered: return snapshot.deliveredCount
        case .modified: return snapshot.modifiedCount
        case .history: return snapshot.previewCount
        }
    }

    private var outputCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "Session Outputs", table: SidePlaneTable.name))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)
            ForEach(Array(visibleOutputs.enumerated()), id: \.element.id) { index, file in
                outputRow(file)
                if index < visibleOutputs.count - 1 {
                    insetHairline
                }
            }
        }
        .filesCard(colorScheme: colorScheme)
        .accessibilityIdentifier("sessionFiles.outputs")
    }

    private func outputRow(_ file: SessionOutputFile) -> some View {
        let canOpen = file.previewPath != nil
        return Button {
            guard canOpen else { return }
            onOpenFile(file)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                DeliveredFileIcon(kind: file.kind, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(file.fileName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if file.isDelivered, file.isModified || file.isCreated {
                            Text(String(localized: "Already delivered", table: SidePlaneTable.name))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                    if let subtitle = outputSubtitle(file), !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if canOpen {
                    Image(systemName: previewUnlocked ? "chevron.right" : "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .accessibilityIdentifier("sessionFiles.output.\(file.id)")
    }

    private func outputSubtitle(_ file: SessionOutputFile) -> String? {
        var parts: [String] = []
        if file.isDelivered, let detail = file.detail, !detail.isEmpty {
            parts.append(detail)
        }
        if let directory = file.directory, !directory.isEmpty {
            parts.append(directory)
        }
        if file.isModified || file.isCreated {
            if file.addedLines > 0 || file.deletedLines > 0 {
                parts.append("+\(file.addedLines) −\(file.deletedLines)")
            } else if file.isCreated {
                parts.append(String(localized: "Created", table: SidePlaneTable.name))
            } else {
                parts.append(String(localized: "Modified", table: SidePlaneTable.name))
            }
        }
        if let turn = file.latestTurn {
            parts.append(String(format: String(localized: "Turn %lld", table: SidePlaneTable.name), Int64(turn)))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(localized: "Preview History", table: SidePlaneTable.name))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !snapshot.previewHistory.isEmpty {
                    Button(action: requestClear) {
                        Text(String(localized: "Clear", table: SidePlaneTable.name))
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("sessionFiles.clear")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            ForEach(Array(visibleHistory.enumerated()), id: \.element.id) { index, record in
                historyRow(record)
                if index < visibleHistory.count - 1 {
                    insetHairline
                }
            }
            if filter == .all, snapshot.previewHistory.count > Self.historyPreviewLimit {
                insetHairline
                Button {
                    withAnimation(.mizarBouncy) { filter = .history }
                } label: {
                    Text(String(
                        format: String(localized: "View all %lld preview records", table: SidePlaneTable.name),
                        Int64(snapshot.previewHistory.count),
                    ))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sessionFiles.viewAllHistory")
            }
        }
        .filesCard(colorScheme: colorScheme)
        .accessibilityIdentifier("sessionFiles.history")
    }

    private func historyRow(_ record: SessionPreviewRecord) -> some View {
        let file = record.item.target.file
        return HistorySwipeRow(
            onDelete: { onDeleteHistoryItem(record) },
        ) {
            Button {
                onOpenHistory(record)
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    DeliveredFileIcon(kind: file.kind, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 6) {
                            Text(historySubtitle(record))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if record.isCachedOffline {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(String(localized: "Cached", table: SidePlaneTable.name))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: previewUnlocked ? "chevron.right" : "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .contextMenu {
            Button(role: .destructive) {
                onDeleteHistoryItem(record)
            } label: {
                Label(String(localized: "Remove from history", table: SidePlaneTable.name), systemImage: "trash")
            }
        }
        .accessibilityIdentifier("sessionFiles.history.\(record.id)")
    }

    private func historySubtitle(_ record: SessionPreviewRecord) -> String {
        let path = record.item.target.path
        let directory = (path as NSString).deletingLastPathComponent
        let shown = directory.isEmpty || directory == "." ? nil : directory
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        let relative = formatter.localizedString(
            for: record.item.viewedAt,
            relativeTo: .now,
        )
        if let shown { return "\(shown) · \(relative)" }
        return relative
    }

    private func requestClear() {
        if snapshot.previewHistory.count > 1 {
            confirmingClear = true
        } else {
            onClearHistory()
        }
    }

    private var insetHairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 60)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "doc")
                .font(.title3)
                .foregroundStyle(.tertiary)
            Text(emptyTitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("sessionFiles.empty")
    }

    private var emptyTitle: String {
        switch filter {
        case .all:
            String(localized: "No files in this session yet.", table: SidePlaneTable.name)
        case .delivered:
            String(localized: "No delivered files yet.", table: SidePlaneTable.name)
        case .modified:
            String(localized: "No modified files yet.", table: SidePlaneTable.name)
        case .history:
            String(localized: "No preview history yet.", table: SidePlaneTable.name)
        }
    }
}

/// A trailing delete that only follows a leftward drag.
///
/// The open right drawer closes on a left-to-right drag. This row ignores that
/// direction, so the drawer's pan keeps it. A leftward drag reveals delete.
private struct HistorySwipeRow<Content: View>: View {
    let onDelete: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var offset: CGFloat = 0
    private let reveal: CGFloat = 76

    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < -1 {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: reveal)
                        .frame(maxHeight: .infinity)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .background(Color.red)
                .accessibilityLabel(Text(String(localized: "Remove from history", table: SidePlaneTable.name)))
            }

            content()
                .background(Color(.secondarySystemGroupedBackground))
                .overlay {
                    if offset < -1 {
                        Color.clear
                            .contentShape(.rect)
                            .onTapGesture {
                                withAnimation(.mizarSnappy) { offset = 0 }
                            }
                    }
                }
                .offset(x: min(0, offset))
                .simultaneousGesture(drag)
        }
        .clipped()
    }

    /// Leftward only. A rightward move is left at zero so the drawer can close.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .onChanged { value in
                let width = value.translation.width
                let height = value.translation.height
                guard width < 0, abs(width) > abs(height) else { return }
                offset = max(width, -reveal - 12)
            }
            .onEnded { value in
                let width = value.translation.width
                guard width < 0, abs(width) > abs(value.translation.height) else {
                    withAnimation(.mizarSnappy) { offset = 0 }
                    return
                }
                if width < -reveal * 0.55 || value.predictedEndTranslation.width < -reveal * 1.3 {
                    withAnimation(.mizarSnappy) { offset = -reveal }
                } else {
                    withAnimation(.mizarSnappy) { offset = 0 }
                }
            }
    }
}

private struct FilesCardModifier: ViewModifier {
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous),
            )
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        lineWidth: 0.5,
                    )
            }
            .shadow(
                color: colorScheme == .dark ? .clear : Color.black.opacity(0.04),
                radius: 12,
                y: 4,
            )
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

private extension View {
    func filesCard(colorScheme: ColorScheme) -> some View {
        modifier(FilesCardModifier(colorScheme: colorScheme))
    }
}

