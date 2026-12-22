//
//  SessionTopStatusDock.swift
//  DSH-Mizar
//
//  Apple Design Stage 2: the centered Liquid Glass status dock above a
//  conversation. Five circular orbs -- pending requests, goal, plan,
//  working-tree changes and, when this session was delegated, the remote
//  sub-agent -- grow symmetrically into peek capsules and then into
//  R=28 cards, one at a time. A transient notice pill sits directly below the
//  orb row so notices never steal room from the composer.
//

import SwiftUI
import MizarKit

// MARK: - State machine

/// One of the status facts the top dock can carry.
enum SessionTopOrbKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case interactions
    case goal
    case plan
    case git
    /// Native or remote subagents. Stays after the last one finishes.
    case subagents
    /// Background tasks. Stays after the last one finishes.
    case backgroundTasks
    /// Present only while the open session carries delegation provenance.
    case remoteDelegation

    var id: String { rawValue }
    var glassID: String { "session.top.orb.\(rawValue)" }
}

/// Which orbs and Classic cards exist. A finished census stays: running
/// counts affect the colour, not whether the orb is there.
enum SessionTopDockVisibility {
    static func kinds(
        interactionsCount: Int,
        hasGoal: Bool,
        hasPlan: Bool,
        hasGit: Bool,
        subagentsCount: Int,
        backgroundTasksCount: Int,
        hasRemote: Bool,
    ) -> [SessionTopOrbKind] {
        var kinds: [SessionTopOrbKind] = []
        if interactionsCount > 0 { kinds.append(.interactions) }
        if hasGoal { kinds.append(.goal) }
        if hasPlan { kinds.append(.plan) }
        if hasGit { kinds.append(.git) }
        if subagentsCount > 0 { kinds.append(.subagents) }
        if backgroundTasksCount > 0 { kinds.append(.backgroundTasks) }
        if hasRemote { kinds.append(.remoteDelegation) }
        return kinds
    }

    static func classicCards(
        hasGoal: Bool,
        hasPlan: Bool,
        subagentsCount: Int,
        backgroundTasksCount: Int,
        hasRemote: Bool,
    ) -> [SessionTopCard] {
        var cards: [SessionTopCard] = []
        if hasGoal { cards.append(.goal) }
        if hasPlan { cards.append(.plan) }
        if subagentsCount > 0 { cards.append(.subagents) }
        if backgroundTasksCount > 0 { cards.append(.backgroundTasks) }
        if hasRemote { cards.append(.remoteDelegation) }
        return cards
    }

    static func subagentsPeek(running: Int, total: Int) -> String {
        if running > 0 {
            return String(format: String(localized: "Subagents · %lld running"), running)
        }
        return String(format: String(localized: "Subagents · %lld done"), total)
    }

    static func backgroundTasksPeek(running: Int, total: Int) -> String {
        if running > 0 {
            return String(format: String(localized: "Tasks · %lld running"), running)
        }
        return String(format: String(localized: "Tasks · %lld done"), total)
    }
}

/// The dock is either collapsed to orbs, peeking one fact as a capsule, or
/// expanded into one fact's card.
enum SessionTopDockPresentation: Equatable, Sendable {
    case collapsed
    case peek(SessionTopOrbKind)
    case expanded(SessionTopOrbKind)

    var activeKind: SessionTopOrbKind? {
        switch self {
        case .collapsed: nil
        case .peek(let kind), .expanded(let kind): kind
        }
    }

    var isExpanded: Bool {
        if case .expanded = self { return true }
        return false
    }

    var isPeek: Bool {
        if case .peek = self { return true }
        return false
    }
}

/// Pure transitions for the top dock. Kept free of SwiftUI so the three-state
/// accordion can be tested without hosting a view.
enum SessionTopDockReducer {
    /// Tap on an orb or on its peek capsule.
    ///
    /// - Returns: the next presentation and whether the keyboard should be
    ///   dismissed (only for tapping a tucked `.interactions` pill while the
    ///   composer holds the keyboard).
    static func tapOrb(
        _ kind: SessionTopOrbKind,
        current: SessionTopDockPresentation,
        composerFocused: Bool,
    ) -> (next: SessionTopDockPresentation, dismissKeyboard: Bool) {
        switch current {
        case .collapsed:
            return (.peek(kind), false)
        case .peek(let open):
            guard open == kind else {
                // Mutually exclusive: the old peek closes as the new one opens.
                return (.peek(kind), false)
            }
            if kind == .interactions, composerFocused {
                return (.expanded(.interactions), true)
            }
            return (.expanded(kind), false)
        case .expanded(let open):
            return open == kind ? (.collapsed, false) : (.peek(kind), false)
        }
    }

    static func dismiss(current: SessionTopDockPresentation) -> SessionTopDockPresentation {
        .collapsed
    }

    /// A new interaction arrived. With the composer at rest the request card
    /// opens at once; while the operator is typing it waits in the tucked pill.
    static func onInteractionsArrived(
        current: SessionTopDockPresentation,
        composerFocused: Bool,
    ) -> SessionTopDockPresentation {
        composerFocused ? .peek(.interactions) : .expanded(.interactions)
    }

    /// Tapping the composer tucks an open approval card into its pill so the
    /// field has the room. Every other transition is left alone.
    static func onComposerFocusChanged(
        focused: Bool,
        current: SessionTopDockPresentation,
        hasInteractions: Bool,
    ) -> SessionTopDockPresentation {
        if focused, hasInteractions, current == .expanded(.interactions) {
            return .peek(.interactions)
        }
        return current
    }

    /// Drop an open state whose orb no longer exists.
    static func reconcile(
        current: SessionTopDockPresentation,
        visibleKinds: [SessionTopOrbKind],
    ) -> SessionTopDockPresentation {
        guard let active = current.activeKind else { return current }
        return visibleKinds.contains(active) ? current : .collapsed
    }

    /// The one automatic peek when a delegated session is entered, or when its
    /// provenance arrives. An expanded approval card wins. A consumed arrival
    /// stays consumed, so dismissing the capsule does not open it again.
    static func defaultRemotePresentation(
        current: SessionTopDockPresentation,
        hasProvenance: Bool,
        alreadyConsumed: Bool,
        interactionsExpanded: Bool,
    ) -> (next: SessionTopDockPresentation, consumed: Bool) {
        guard hasProvenance, !alreadyConsumed else {
            return (current, alreadyConsumed)
        }
        if interactionsExpanded {
            return (current, false)
        }
        return (.peek(.remoteDelegation), true)
    }
}

/// The spring each top dock transition uses. Shared by the dock's fallback
/// `.animation` and by `SessionDetailView`'s explicit `withMizarAnimation`, so
/// both paths answer with the exact same motion.
enum SessionTopDockAnimation {
    static func pick(
        from: SessionTopDockPresentation,
        to: SessionTopDockPresentation,
    ) -> Animation {
        guard from != to else { return .mizarDockExpand }
        switch to {
        case .collapsed:
            return .mizarDockCollapse
        case .expanded:
            return .mizarDockCardExpand
        case .peek:
            if case .expanded = from {
                return .mizarDockCollapse
            }
            return .mizarDockExpand
        }
    }
}

// MARK: - Dock geometry

/// The measured rectangles of the interactive dock content.
///
/// A plain reference box rather than `@State`: a layout pass writing a new
/// frame into it must never invalidate the dock's body in the middle of a
/// 120Hz spring.
///
/// Peek and expanded frames are stored apart. The orb row stays mounted for
/// its removal transition while a card opens, and that outgoing 36pt row used
/// to overwrite the single shared rect. Touches below it then looked outside
/// the card and collapsed it on touch-down.
@MainActor
final class TopDockRectBox {
    private(set) var peekRect: CGRect = .zero
    private(set) var expandedKind: SessionTopOrbKind?
    private(set) var expandedRect: CGRect = .zero

    /// Ignore writes while a card is expanded. The outgoing orb row still
    /// reports geometry during its removal spring, and that frame must not
    /// replace the card.
    func updatePeekRect(_ rect: CGRect, presentation: SessionTopDockPresentation) {
        guard !presentation.isExpanded else { return }
        peekRect = rect
    }

    func updateExpandedRect(_ rect: CGRect, kind: SessionTopOrbKind) {
        expandedKind = kind
        expandedRect = rect
    }

    /// Drop a card frame that no longer matches the presentation. A cleared
    /// rect is `.zero`, which the outside-touch observer skips, so the first
    /// frames of a transition do not dismiss on a stale shape.
    func clearExpandedIfNeeded(for presentation: SessionTopDockPresentation) {
        if case .expanded(let kind) = presentation, expandedKind == kind {
            return
        }
        expandedKind = nil
        expandedRect = .zero
    }

    func excludedRect(for presentation: SessionTopDockPresentation) -> CGRect {
        switch presentation {
        case .collapsed:
            .zero
        case .peek:
            peekRect
        case .expanded(let kind):
            expandedKind == kind ? expandedRect : .zero
        }
    }
}

/// A clear view that owns touches landing on the expanded card's empty glass.
///
/// The card sits in an overlay above the conversation scroll view. Liquid
/// glass and the card's transparent padding are not UIKit hit targets, so a
/// drag that starts on a gap, the header, or a short non-scrolling stack
/// falls through to that scroll view and collapses the dock. This shield is
/// a sibling of the conversation scroll view: it swallows those hits, and
/// the card's buttons and inner scroll views stay in front of it.
struct TopDockCardHitShield: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = true
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// One pill that morphs between a 36pt circular orb and its peek capsule
/// without swapping view identity.
///
/// Subview 0 is the icon (kept at `iconWidth`), subview 1 is the single-line
/// detail. The detail is always measured against the final available width,
/// never the shrinking animated bounds, so its text never wraps or truncates
/// mid-flight; the capsule's clip reveals it as the width opens.
struct TopDockMorphPillLayout: Layout {
    var progress: CGFloat
    var maxExpandedWidth: CGFloat = .infinity
    var collapsedSize: CGFloat = 36
    var iconWidth: CGFloat = 18
    var leadingInset: CGFloat = 10
    var gap: CGFloat = 5
    var trailingInset: CGFloat = 11

    private func detailMetrics(
        maxWidth: CGFloat,
        subviews: Subviews,
    ) -> (maxDetailWidth: CGFloat, detailWidth: CGFloat) {
        let maxDetailWidth = max(0, maxWidth - leadingInset - iconWidth - gap - trailingInset)
        guard subviews.count > 1 else { return (maxDetailWidth, 0) }
        let measured = subviews[1].sizeThatFits(
            ProposedViewSize(width: maxDetailWidth, height: collapsedSize),
        )
        return (maxDetailWidth, min(measured.width, maxDetailWidth))
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout (),
    ) -> CGSize {
        let maxWidth = min(proposal.width ?? .infinity, maxExpandedWidth)
        let metrics = detailMetrics(maxWidth: maxWidth, subviews: subviews)
        let expandedWidth = min(
            maxWidth,
            max(collapsedSize, leadingInset + iconWidth + gap + metrics.detailWidth + trailingInset),
        )
        let p = max(0, progress)
        let width = min(
            maxWidth,
            max(collapsedSize, collapsedSize + (expandedWidth - collapsedSize) * p),
        )
        return CGSize(width: width, height: collapsedSize)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout (),
    ) {
        // Never cap the detail against the shrunken animated bounds: the
        // capsule's clip reveals it, so its text stays at its final single-line
        // width on every frame of the spring.
        let detailLayoutMaxWidth: CGFloat = maxExpandedWidth.isFinite ? maxExpandedWidth : .infinity
        let metrics = detailMetrics(maxWidth: detailLayoutMaxWidth, subviews: subviews)
        let visual = min(max(progress, 0), 1)

        let collapsedIconX = (collapsedSize - iconWidth) / 2
        let iconX = collapsedIconX + (leadingInset - collapsedIconX) * visual
        let collapsedDetailX = leadingInset + iconWidth * 0.45
        let expandedDetailX = leadingInset + iconWidth + gap
        let detailX = collapsedDetailX + (expandedDetailX - collapsedDetailX) * visual

        if subviews.count > 0 {
            subviews[0].place(
                at: CGPoint(x: bounds.minX + iconX, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: iconWidth, height: collapsedSize),
            )
        }
        if subviews.count > 1 {
            subviews[1].place(
                at: CGPoint(x: bounds.minX + detailX, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(
                    width: metrics.detailWidth,
                    height: collapsedSize,
                ),
            )
        }
    }
}

/// Lays the orb pills left to right in their tight cluster, letting one wide
/// peek capsule push its siblings symmetrically on every animation frame.
struct TopDockOrbRowLayout: Layout {
    var spacing: CGFloat = 8
    var orbSize: CGFloat = 36

    private func measuredWidths(
        proposal: ProposedViewSize,
        subviews: Subviews,
    ) -> [CGFloat] {
        let count = subviews.count
        let maxPillWidth: CGFloat = if let width = proposal.width, width.isFinite {
            max(
                orbSize,
                width - CGFloat(max(0, count - 1)) * (orbSize + spacing),
            )
        } else {
            .infinity
        }
        return subviews.map { subview in
            subview.sizeThatFits(
                ProposedViewSize(width: maxPillWidth, height: orbSize),
            ).width
        }
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout (),
    ) -> CGSize {
        let widths = measuredWidths(proposal: proposal, subviews: subviews)
        let totalWidth = widths.reduce(0, +)
            + CGFloat(max(0, subviews.count - 1)) * spacing
        return CGSize(width: totalWidth, height: orbSize)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout (),
    ) {
        let widths = measuredWidths(proposal: proposal, subviews: subviews)
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = max(widths[index], 0)
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: orbSize),
            )
            x += width + spacing
        }
    }
}

/// The persistent single-identity orb / peek capsule.
///
/// `progress` is unclamped so the spring can overshoot gently; the visual
/// reveal clamps to 0...1. Icon and detail are placed by
/// ``TopDockMorphPillLayout`` while the detail fades, scales and unblurs as
/// the capsule opens — and reverses cleanly before the text meets the edge.
struct TopDockMorphPill<Icon: View, Detail: View>: View, Animatable {
    var progress: CGFloat
    let isPeeking: Bool
    let reduceMotion: Bool
    let maxExpandedWidth: CGFloat
    let glassID: String?
    let glassNamespace: Namespace.ID?
    let icon: (CGFloat) -> Icon
    let detail: () -> Detail
    let badge: ((CGFloat) -> AnyView)?

    init(
        progress: CGFloat,
        isPeeking: Bool,
        reduceMotion: Bool,
        maxExpandedWidth: CGFloat = .infinity,
        glassID: String? = nil,
        glassNamespace: Namespace.ID? = nil,
        badge: ((CGFloat) -> AnyView)? = nil,
        @ViewBuilder icon: @escaping (CGFloat) -> Icon,
        @ViewBuilder detail: @escaping () -> Detail,
    ) {
        self.progress = progress
        self.isPeeking = isPeeking
        self.reduceMotion = reduceMotion
        self.maxExpandedWidth = maxExpandedWidth
        self.glassID = glassID
        self.glassNamespace = glassNamespace
        self.icon = icon
        self.detail = detail
        self.badge = badge
    }

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let visual = min(max(progress, 0), 1)
        let detailOpacity = min(max((visual - 0.10) / 0.55, 0), 1)
        let detailScale = reduceMotion ? 1.0 : (0.92 + 0.08 * visual)
        let detailBlur = reduceMotion ? 0 : (1 - visual) * 1.8
        glassPill(
            visual: visual,
            detailOpacity: detailOpacity,
            detailScale: detailScale,
            detailBlur: detailBlur,
        )
    }

    @ViewBuilder
    private func glassPill(
        visual: CGFloat,
        detailOpacity: Double,
        detailScale: CGFloat,
        detailBlur: CGFloat,
    ) -> some View {
        let pill = TopDockMorphPillLayout(
            progress: progress,
            maxExpandedWidth: maxExpandedWidth,
        ) {
            icon(visual)
            detail()
                .opacity(detailOpacity)
                .scaleEffect(detailScale, anchor: .leading)
                .blur(radius: detailBlur)
                .allowsHitTesting(isPeeking)
                .accessibilityHidden(!isPeeking)
        }
        .frame(height: 36)
        .clipShape(Capsule())
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        if let badge {
            if let glassID, let glassNamespace {
                pill
                    .glassEffectID(glassID, in: glassNamespace)
                    .glassEffectTransition(.matchedGeometry)
                    .overlay(alignment: .topTrailing) { badge(visual) }
            } else {
                pill.overlay(alignment: .topTrailing) { badge(visual) }
            }
        } else {
            if let glassID, let glassNamespace {
                pill
                    .glassEffectID(glassID, in: glassNamespace)
                    .glassEffectTransition(.matchedGeometry)
            } else {
                pill
            }
        }
    }
}

// MARK: - Transient notice

/// A momentary line directly under the orb row: a receipt, an on-device note or
/// an attachment refusal. It lives in the dock rather than above the composer so
/// it never changes the bottom stack's height.
enum SessionTopTransientNotice: Identifiable {
    case receipt(ComposerReceipt)
    case enhancingSlow(onCancel: () -> Void)
    case onDeviceNotice(String)
    case attachmentError(String)
    /// A delegation hop that stayed here, or opened a cached copy.
    case hostOffline(String)

    var id: String {
        switch self {
        case .receipt(let receipt): "receipt-\(receipt.id.uuidString)"
        case .enhancingSlow: "enhancingSlow"
        case .onDeviceNotice(let text): "notice-\(text)"
        case .attachmentError(let message): "error-\(message)"
        case .hostOffline(let message): "offline-\(message)"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .receipt: "composer.receipt"
        case .enhancingSlow, .onDeviceNotice: "composer.onDevice.note"
        case .attachmentError: "composer.attachment.error"
        case .hostOffline: "session.remote.offline"
        }
    }
}

extension SessionTopTransientNotice: Equatable {
    static func == (lhs: SessionTopTransientNotice, rhs: SessionTopTransientNotice) -> Bool {
        switch (lhs, rhs) {
        case (.receipt(let a), .receipt(let b)): a == b
        case (.enhancingSlow, .enhancingSlow): true
        case (.onDeviceNotice(let a), .onDeviceNotice(let b)): a == b
        case (.attachmentError(let a), .attachmentError(let b)): a == b
        case (.hostOffline(let a), .hostOffline(let b)): a == b
        default: false
        }
    }
}

/// The sleek capsule that carries a transient notice under the orb row.
struct SessionTopTransientPill: View {
    let notice: SessionTopTransientNotice
    let onDismiss: () -> Void

    var body: some View {
        content
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(notice.accessibilityIdentifier)
    }

    @ViewBuilder
    private var content: some View {
        switch notice {
        case .receipt(let receipt):
            HStack(spacing: 8) {
                Image(systemName: receipt.allowed ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(receipt.allowed ? Theme.running : Theme.failed)
                    .symbolEffect(.bounce, value: receipt.id)
                Text(receipt.text)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(receipt.text))
        case .enhancingSlow(let onCancel):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text("Rewriting the prompt…")
                    .font(.subheadline)
                    .lineLimit(1)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Cancel"))
                .accessibilityIdentifier("session.transient.cancel")
            }
        case .onDeviceNotice(let text):
            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.subheadline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                dismissButton
            }
        case .attachmentError(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.failed)
                Text(verbatim: message)
                    .font(.subheadline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                dismissButton
            }
        case .hostOffline(let message):
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(verbatim: message)
                    .font(.subheadline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Dismiss"))
        .accessibilityIdentifier("session.transient.dismiss")
    }
}

// MARK: - Dock

/// The centered circular Liquid Glass status dock.
struct SessionTopStatusDock<GoalCard: View, PlanCard: View>: View {
    var goal: SessionGoal? = nil
    var plan: SessionPlan? = nil
    var isEditingGoal: Bool = false
    var interactionsCount: Int = 0
    var interactionsSymbol: String = "hand.raised.fill"
    var subagentsCount: Int = 0
    var subagentsRunningCount: Int = 0
    var backgroundTasksCount: Int = 0
    var backgroundTasksRunningCount: Int = 0
    var backgroundTasksHasFailure: Bool = false
    var workspaceGit: WorkspaceGitStatus? = nil
    var workspaceGitDetail: WorkspaceGitDetail? = nil
    var workspaceGitDetailLoading: Bool = false
    var workspaceGitDetailError: String? = nil
    var workspaceGitUnlocked: Bool = true
    var transientNotice: SessionTopTransientNotice? = nil
    let presentation: SessionTopDockPresentation
    var maxCardHeight: CGFloat = 420
    var maxGitCardHeight: CGFloat = 620
    var onTapOrb: (SessionTopOrbKind) -> Void = { _ in }
    var onDismiss: () -> Void = {}
    var onCancelGoalEdit: () -> Void = {}
    var onDismissTransient: () -> Void = {}
    var onRefreshGit: () -> Void = {}
    var onSelectGitFile: (WorkspaceGitFileEntry) -> Void = { _ in }
    var onCopyGitPath: (String) -> Void = { _ in }
    var onAskAboutGitFile: ((String) -> Void)? = nil
    var onOpenGitPaywall: () -> Void = {}
    var onInteractionsExpand: () -> Void = {}
    var onQuestionAnswered: (String) -> Void = { _ in }
    var onApprovalReceipt: ((ComposerReceipt) -> Void)? = nil
    var remoteProvenance: DelegationProvenance? = nil
    var onReturnToCaller: () -> Void = {}
    let goalCard: () -> GoalCard
    let planCard: () -> PlanCard
    var subagentsCard: () -> AnyView = { AnyView(EmptyView()) }
    var backgroundTasksCard: () -> AnyView = { AnyView(EmptyView()) }

    @Namespace private var dockGlass
    @DrawersStill private var drawersStill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var interactiveRectBox = TopDockRectBox()
    @State private var dockContainerWidth: CGFloat = 0

    init(
        goal: SessionGoal? = nil,
        plan: SessionPlan? = nil,
        isEditingGoal: Bool = false,
        interactionsCount: Int = 0,
        interactionsSymbol: String = "hand.raised.fill",
        subagentsCount: Int = 0,
        subagentsRunningCount: Int = 0,
        backgroundTasksCount: Int = 0,
        backgroundTasksRunningCount: Int = 0,
        backgroundTasksHasFailure: Bool = false,
        workspaceGit: WorkspaceGitStatus? = nil,
        workspaceGitDetail: WorkspaceGitDetail? = nil,
        workspaceGitDetailLoading: Bool = false,
        workspaceGitDetailError: String? = nil,
        workspaceGitUnlocked: Bool = true,
        transientNotice: SessionTopTransientNotice? = nil,
        presentation: SessionTopDockPresentation = .collapsed,
        maxCardHeight: CGFloat = 420,
        maxGitCardHeight: CGFloat = 620,
        onTapOrb: @escaping (SessionTopOrbKind) -> Void = { _ in },
        onDismiss: @escaping () -> Void = {},
        onCancelGoalEdit: @escaping () -> Void = {},
        onDismissTransient: @escaping () -> Void = {},
        onRefreshGit: @escaping () -> Void = {},
        onSelectGitFile: @escaping (WorkspaceGitFileEntry) -> Void = { _ in },
        onCopyGitPath: @escaping (String) -> Void = { _ in },
        onAskAboutGitFile: ((String) -> Void)? = nil,
        onOpenGitPaywall: @escaping () -> Void = {},
        onInteractionsExpand: @escaping () -> Void = {},
        onQuestionAnswered: @escaping (String) -> Void = { _ in },
        onApprovalReceipt: ((ComposerReceipt) -> Void)? = nil,
        remoteProvenance: DelegationProvenance? = nil,
        onReturnToCaller: @escaping () -> Void = {},
        @ViewBuilder goalCard: @escaping () -> GoalCard,
        @ViewBuilder planCard: @escaping () -> PlanCard,
        subagentsCard: @escaping () -> AnyView = { AnyView(EmptyView()) },
        backgroundTasksCard: @escaping () -> AnyView = { AnyView(EmptyView()) },
    ) {
        self.goal = goal
        self.plan = plan
        self.isEditingGoal = isEditingGoal
        self.interactionsCount = interactionsCount
        self.interactionsSymbol = interactionsSymbol
        self.subagentsCount = subagentsCount
        self.subagentsRunningCount = subagentsRunningCount
        self.backgroundTasksCount = backgroundTasksCount
        self.backgroundTasksRunningCount = backgroundTasksRunningCount
        self.backgroundTasksHasFailure = backgroundTasksHasFailure
        self.workspaceGit = workspaceGit
        self.workspaceGitDetail = workspaceGitDetail
        self.workspaceGitDetailLoading = workspaceGitDetailLoading
        self.workspaceGitDetailError = workspaceGitDetailError
        self.workspaceGitUnlocked = workspaceGitUnlocked
        self.transientNotice = transientNotice
        self.presentation = presentation
        self.maxCardHeight = maxCardHeight
        self.maxGitCardHeight = maxGitCardHeight
        self.onTapOrb = onTapOrb
        self.onDismiss = onDismiss
        self.onCancelGoalEdit = onCancelGoalEdit
        self.onDismissTransient = onDismissTransient
        self.onRefreshGit = onRefreshGit
        self.onSelectGitFile = onSelectGitFile
        self.onCopyGitPath = onCopyGitPath
        self.onAskAboutGitFile = onAskAboutGitFile
        self.onOpenGitPaywall = onOpenGitPaywall
        self.onInteractionsExpand = onInteractionsExpand
        self.onQuestionAnswered = onQuestionAnswered
        self.onApprovalReceipt = onApprovalReceipt
        self.remoteProvenance = remoteProvenance
        self.onReturnToCaller = onReturnToCaller
        self.goalCard = goalCard
        self.planCard = planCard
        self.subagentsCard = subagentsCard
        self.backgroundTasksCard = backgroundTasksCard
    }

    private var visibleKinds: [SessionTopOrbKind] {
        SessionTopDockVisibility.kinds(
            interactionsCount: interactionsCount,
            hasGoal: goal != nil || isEditingGoal,
            hasPlan: plan != nil,
            hasGit: workspaceGit != nil,
            subagentsCount: subagentsCount,
            backgroundTasksCount: backgroundTasksCount,
            hasRemote: remoteProvenance != nil,
        )
    }

    private var effectivePresentation: SessionTopDockPresentation {
        if let active = presentation.activeKind, !visibleKinds.contains(active) {
            return .collapsed
        }
        return presentation
    }

    private var maxExpandedPillWidth: CGFloat {
        dockContainerWidth > 0
            ? max(36, dockContainerWidth - CGFloat(max(0, visibleKinds.count - 1)) * 44)
            : .infinity
    }

    static func animation(
        from: SessionTopDockPresentation,
        to: SessionTopDockPresentation,
    ) -> Animation {
        SessionTopDockAnimation.pick(from: from, to: to)
    }

    private func dockAnimation(for effective: SessionTopDockPresentation) -> Animation {
        switch effective {
        case .collapsed: .mizarDockCollapse
        case .peek: .mizarDockExpand
        case .expanded: .mizarDockCardExpand
        }
    }

    var body: some View {
        let effective = effectivePresentation
        VStack(spacing: 8) {
            if !visibleKinds.isEmpty {
                GlassEffectContainer(spacing: 8) {
                    activeContent(effective)
                }
            }
            if let transientNotice {
                SessionTopTransientPill(notice: transientNotice, onDismiss: onDismissTransient)
                    .transition(
                        AsymmetricTransition(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .scale(0.92).combined(with: .opacity),
                        ),
                    )
            }
        }
        .coordinateSpace(.named("session.topDock"))
        .background {
            OutsideWindowTouchObserver(
                excludedLocalRectProvider: { interactiveRectBox.excludedRect(for: effective) },
                isActive: effective != .collapsed,
                onOutsideTouch: onDismiss,
            )
        }
        .onChange(of: effective) { _, next in
            interactiveRectBox.clearExpandedIfNeeded(for: next)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(newWidth - dockContainerWidth) > 0.5 {
                dockContainerWidth = newWidth
            }
        }
        .transaction(value: effective) { transaction in
            if !transaction.disablesAnimations, transaction.animation == nil {
                transaction.animation = Motion.pick(dockAnimation(for: effective))
            }
        }
        .animation(.spring(duration: 0.32, bounce: 0.08), value: transientNotice)
        .mizarFeedback(.impact(flexibility: .soft), trigger: presentation)
        .accessibilityAction(.escape) { onDismiss() }
        .accessibilityIdentifier("session.topRow")
    }

    @ViewBuilder
    private func activeContent(_ effective: SessionTopDockPresentation) -> some View {
        ZStack(alignment: .top) {
            if !effective.isExpanded {
                orbRow(effective)
                    .transition(.scale(scale: 0.85, anchor: .top).combined(with: .opacity))
            }
            if case .expanded(let kind) = effective {
                expandedSlot(kind)
                    .zIndex(2)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named("session.topDock"))
                    } action: { interactiveRectBox.updateExpandedRect($0, kind: kind) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    // MARK: Orbs and peek capsules

    private func orbRow(_ effective: SessionTopDockPresentation) -> some View {
        TopDockOrbRowLayout(spacing: 8) {
            ForEach(visibleKinds) { kind in
                orbPill(kind, isPeeking: effective == .peek(kind))
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("session.topDock"))
        } action: { interactiveRectBox.updatePeekRect($0, presentation: effective) }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func orbPill(_ kind: SessionTopOrbKind, isPeeking: Bool) -> some View {
        if kind == .remoteDelegation {
            remoteDelegationPill(isPeeking: isPeeking)
        } else if kind == .goal && isEditingGoal {
            editingGoalPill(isPeeking: isPeeking)
        } else {
            Button {
                onTapOrb(kind)
            } label: {
                pillContent(kind, isPeeking: isPeeking)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(pillAccessibilityLabel(kind)))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(pillIdentifier(kind, isPeeking: isPeeking))
        }
    }

    private func pillContent(
        _ kind: SessionTopOrbKind,
        isPeeking: Bool,
    ) -> some View {
        return TopDockMorphPill(
            progress: isPeeking ? 1 : 0,
            isPeeking: isPeeking,
            reduceMotion: reduceMotion,
            maxExpandedWidth: maxExpandedPillWidth,
            glassID: kind.glassID,
            glassNamespace: dockGlass,
            badge: pillBadge(kind),
        ) { visual in
            orbIcon(kind, isPeeking: isPeeking, visual: visual)
        } detail: {
            orbDetail(kind, isPeeking: isPeeking)
        }
    }

    @ViewBuilder
    private func editingGoalPill(isPeeking: Bool) -> some View {
        let pill = TopDockMorphPill(
            progress: isPeeking ? 1 : 0,
            isPeeking: isPeeking,
            reduceMotion: reduceMotion,
            maxExpandedWidth: maxExpandedPillWidth,
            glassID: SessionTopOrbKind.goal.glassID,
            glassNamespace: dockGlass,
        ) { visual in
            orbIcon(.goal, isPeeking: isPeeking, visual: visual)
        } detail: {
            orbDetail(.goal, isPeeking: isPeeking)
        }
        .accessibilityIdentifier("session.goalChip")

        if isPeeking {
            pill
                .overlay {
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(.clear)
                            .contentShape(.rect)
                            .onTapGesture { onTapOrb(.goal) }
                            .accessibilityHidden(true)
                        Rectangle()
                            .fill(.clear)
                            .frame(width: 46)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityAddTraits(.isButton)
        } else {
            pill
                .contentShape(.capsule)
                .onTapGesture { onTapOrb(.goal) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Editing goal"))
                .accessibilityAddTraits(.isButton)
        }
    }

    /// Peek: the words open the card, the trailing arrow returns to the caller.
    /// Collapsed: the whole orb opens the peek. Same split as an editing goal.
    @ViewBuilder
    private func remoteDelegationPill(isPeeking: Bool) -> some View {
        let pill = TopDockMorphPill(
            progress: isPeeking ? 1 : 0,
            isPeeking: isPeeking,
            reduceMotion: reduceMotion,
            maxExpandedWidth: maxExpandedPillWidth,
            glassID: SessionTopOrbKind.remoteDelegation.glassID,
            glassNamespace: dockGlass,
        ) { visual in
            orbIcon(.remoteDelegation, isPeeking: isPeeking, visual: visual)
        } detail: {
            orbDetail(.remoteDelegation, isPeeking: isPeeking)
        }
        .accessibilityIdentifier(pillIdentifier(.remoteDelegation, isPeeking: isPeeking))

        if isPeeking {
            pill
                .overlay {
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(.clear)
                            .contentShape(.rect)
                            .onTapGesture { onTapOrb(.remoteDelegation) }
                            .accessibilityHidden(true)
                        Rectangle()
                            .fill(.clear)
                            .frame(width: 46)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(pillAccessibilityLabel(.remoteDelegation)))
        } else {
            pill
                .contentShape(.capsule)
                .onTapGesture { onTapOrb(.remoteDelegation) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(pillAccessibilityLabel(.remoteDelegation)))
                .accessibilityAddTraits(.isButton)
        }
    }

    @ViewBuilder
    private func orbIcon(
        _ kind: SessionTopOrbKind,
        isPeeking: Bool,
        visual: CGFloat,
    ) -> some View {
        switch kind {
        case .interactions:
            Image(systemName: interactionsSymbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.waiting)
                .symbolEffect(
                    .pulse,
                    options: .repeat(.continuous),
                    isActive: isPeeking && drawersStill,
                )
                .frame(width: 18, height: 36)
        case .goal:
            Image(systemName: goalOrbSymbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(goalOrbColor)
                .frame(width: 18, height: 36)
        case .plan:
            planOrbIcon(visual: visual)
        case .git:
            gitOrbIcon(visual: visual)
        case .subagents:
            Image(systemName: "person.2")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(subagentsRunningCount > 0 ? Theme.accentText : Color.secondary)
                .frame(width: 18, height: 36)
        case .backgroundTasks:
            Image(systemName: "terminal")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(backgroundTasksOrbColor)
                .frame(width: 18, height: 36)
        case .remoteDelegation:
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.accentText)
                .frame(width: 18, height: 36)
        }
    }

    private var goalOrbSymbol: String {
        if isEditingGoal { return "pencil" }
        guard let goal else { return "target" }
        switch goal.phase {
        case .active: return "target"
        case .paused: return "pause.circle"
        case .blocked: return "exclamationmark.triangle"
        case .complete: return "checkmark.circle"
        }
    }

    private var goalOrbColor: Color {
        if isEditingGoal { return Theme.accentText }
        guard let goal else { return .secondary }
        return goalPhaseColor(goal)
    }

    private func planOrbIcon(visual: CGFloat) -> some View {
        let progress: CGFloat = {
            guard let plan, !plan.steps.isEmpty else { return 0 }
            return CGFloat(plan.completedCount) / CGFloat(plan.steps.count)
        }()
        let ornamentOpacity = max(0, 1 - visual * 2.5)
        let ornamentScale = 1 - 0.35 * min(1, visual * 1.8)
        return Image(systemName: "list.bullet.rectangle")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(plan?.hasStepInProgress == true ? Theme.accentText : .secondary)
            .frame(width: 18, height: 36)
            .overlay {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(
                            Theme.accentText,
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round),
                        )
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 30, height: 30)
                .scaleEffect(ornamentScale)
                .opacity(ornamentOpacity)
            }
    }

    private func gitOrbIcon(visual: CGFloat) -> some View {
        let dirty = (workspaceGit?.files ?? 0) > 0
        let ornamentOpacity = max(0, 1 - visual * 2.5)
        let ornamentScale = 1 - 0.35 * min(1, visual * 1.8)
        return Image(systemName: "arrow.triangle.branch")
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(dirty ? Color.primary : Color.secondary)
            .frame(width: 18, height: 36)
            .overlay {
                if let git = workspaceGit, git.files > 0 {
                    gitIndicator(git)
                        .offset(x: 7, y: -7)
                        .scaleEffect(ornamentScale)
                        .opacity(ornamentOpacity)
                }
            }
    }

    private func interactionsBadge(visual: CGFloat) -> some View {
        let ornamentOpacity = max(0, 1 - visual * 2.5)
        let ornamentScale = 1 - 0.35 * min(1, visual * 1.8)
        return Text(verbatim: "\(min(interactionsCount, 99))")
            .font(.caption2.bold().monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 3)
            .frame(minWidth: 15, minHeight: 15)
            .background(
                interactionsCount > 1 ? Theme.failed : Theme.waiting,
                in: Capsule(),
            )
            .offset(x: 2, y: -3)
            .scaleEffect(ornamentScale)
            .opacity(ornamentOpacity)
            .accessibilityHidden(true)
    }

    /// A running count on a tucked orb. It fades as the peek capsule opens,
    /// the same way the request badge does, in the accent rather than a warning.
    private func runningCountBadge(_ count: Int, visual: CGFloat) -> some View {
        let ornamentOpacity = max(0, 1 - visual * 2.5)
        let ornamentScale = 1 - 0.35 * min(1, visual * 1.8)
        return Text(verbatim: "\(min(count, 99))")
            .font(.caption2.bold().monospacedDigit())
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 3)
            .frame(minWidth: 15, minHeight: 15)
            .background(Color.accentColor, in: Capsule())
            .offset(x: 2, y: -3)
            .scaleEffect(ornamentScale)
            .opacity(ornamentOpacity)
            .accessibilityHidden(true)
    }

    private func pillBadge(_ kind: SessionTopOrbKind) -> ((CGFloat) -> AnyView)? {
        switch kind {
        case .interactions:
            return { visual in AnyView(self.interactionsBadge(visual: visual)) }
        case .subagents where subagentsRunningCount > 0:
            return { visual in AnyView(self.runningCountBadge(self.subagentsRunningCount, visual: visual)) }
        case .backgroundTasks where backgroundTasksRunningCount > 0:
            return { visual in AnyView(self.runningCountBadge(self.backgroundTasksRunningCount, visual: visual)) }
        default:
            return nil
        }
    }

    private var backgroundTasksOrbColor: Color {
        if backgroundTasksRunningCount > 0 { return Theme.accentText }
        if backgroundTasksHasFailure { return Theme.waiting }
        return .secondary
    }

    @ViewBuilder
    private func orbDetail(
        _ kind: SessionTopOrbKind,
        isPeeking: Bool,
    ) -> some View {
        switch kind {
        case .interactions:
            HStack(spacing: 8) {
                Text(interactionsCount == 1
                    ? String(localized: "1 request waiting")
                    : String(format: String(localized: "%lld requests waiting"), interactionsCount))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        case .goal:
            goalOrbDetail(isPeeking: isPeeking)
        case .plan:
            HStack(spacing: 8) {
                Text(formatPlan(plan))
                    .monospacedDigit()
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        case .git:
            gitOrbDetail
        case .subagents:
            censusPeek(
                full: SessionTopDockVisibility.subagentsPeek(
                    running: subagentsRunningCount,
                    total: subagentsCount,
                ),
                compact: censusCountLine(running: subagentsRunningCount, total: subagentsCount),
            )
        case .backgroundTasks:
            censusPeek(
                full: SessionTopDockVisibility.backgroundTasksPeek(
                    running: backgroundTasksRunningCount,
                    total: backgroundTasksCount,
                ),
                compact: censusCountLine(
                    running: backgroundTasksRunningCount,
                    total: backgroundTasksCount,
                ),
            )
        case .remoteDelegation:
            remoteOrbDetail
        }
    }

    /// Full census line when the capsule has room, the count alone when six
    /// orbs leave only a short run of text. The icon already names the kind.
    private func censusPeek(full: String, compact: String) -> some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                Text(full).fixedSize()
                Text(compact).fixedSize()
            }
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
    }

    /// The count without the kind name. The orb icon already says which census.
    private func censusCountLine(running: Int, total: Int) -> String {
        if running > 0 {
            return String(format: String(localized: "%lld running"), running)
        }
        return String(format: String(localized: "%lld done"), total)
    }

    @ViewBuilder
    private func goalOrbDetail(isPeeking: Bool) -> some View {
        if isEditingGoal {
            HStack(spacing: 8) {
                Text("Editing goal")
                Button(action: onCancelGoalEdit) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.pressable(scale: 0.88))
                .accessibilityLabel(Text("Cancel editing"))
                .accessibilityIdentifier("composer.goalEditing.cancel")
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        } else if let goal {
            HStack(spacing: 8) {
                Text(goalPhaseLabel(goal))
                goalElapsedView(goal, isPeeking: isPeeking)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func goalElapsedView(_ goal: SessionGoal, isPeeking: Bool) -> some View {
        if isPeeking && goal.phase == .active {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(SessionGoalDuration.text(from: goal.createdAt, to: context.date))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(SessionGoalDuration.text(
                from: goal.createdAt,
                to: goal.phase == .active ? .now : goal.updatedAt,
            ))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    private var gitOrbDetail: some View {
        HStack(spacing: 5) {
            if let git = workspaceGit, git.files > 0 {
                Text(git.files == 1
                    ? String(localized: "1 file")
                    : String(format: String(localized: "%lld files"), git.files))
                    .foregroundStyle(.primary)
                Text(verbatim: "+\(git.additions)")
                    .foregroundStyle(Theme.running)
                Text(verbatim: "−\(git.deletions)")
                    .foregroundStyle(Theme.failed)
            } else {
                Text("Clean")
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1)
    }

    /// The peek line, and the return arrow that sits in the trailing hit zone.
    private var remoteOrbDetail: some View {
        HStack(spacing: 8) {
            Text(
                remoteProvenance.map { RemoteDelegationPortal.peekLine(provenance: $0) }
                    ?? String(localized: "Remote subagent"),
            )
            .lineLimit(1)
            Button(action: onReturnToCaller) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.pressable(scale: 0.88))
            .accessibilityLabel(Text("Return to Caller Session"))
            .accessibilityIdentifier("session.remote.return")
        }
        .font(.subheadline.weight(.semibold))
    }

    private func pillIdentifier(
        _ kind: SessionTopOrbKind,
        isPeeking: Bool,
    ) -> String {
        switch kind {
        case .interactions: isPeeking ? "interactions.tucked" : "session.interactionsChip"
        case .goal: "session.goalChip"
        case .plan: "session.planChip"
        case .git: "session.gitChip"
        case .subagents: "session.subagentsChip"
        case .backgroundTasks: "session.backgroundTasksChip"
        case .remoteDelegation: isPeeking ? "session.remoteChip.peek" : "session.remoteChip"
        }
    }

    private func pillAccessibilityLabel(_ kind: SessionTopOrbKind) -> String {
        switch kind {
        case .interactions:
            interactionsCount == 1
                ? String(localized: "1 request waiting")
                : String(format: String(localized: "%lld requests waiting"), interactionsCount)
        case .goal:
            if let goal {
                "\(goalPhaseLabel(goal)), \(SessionGoalDuration.text(from: goal.createdAt, to: goal.phase == .active ? .now : goal.updatedAt))"
            } else {
                String(localized: "Editing goal")
            }
        case .plan:
            formatPlan(plan)
        case .git:
            if let git = workspaceGit, git.files > 0 {
                git.files == 1
                    ? String(localized: "1 file")
                    : String(format: String(localized: "%lld files"), git.files)
            } else {
                String(localized: "Clean")
            }
        case .subagents:
            SessionTopDockVisibility.subagentsPeek(running: subagentsRunningCount, total: subagentsCount)
        case .backgroundTasks:
            SessionTopDockVisibility.backgroundTasksPeek(
                running: backgroundTasksRunningCount,
                total: backgroundTasksCount,
            )
        case .remoteDelegation:
            if let remoteProvenance {
                RemoteDelegationPortal.peekLine(provenance: remoteProvenance)
            } else {
                String(localized: "Remote subagent")
            }
        }
    }

    @ViewBuilder
    private func gitIndicator(_ git: WorkspaceGitStatus) -> some View {
        if git.deletions == 0 {
            Circle()
                .fill(Theme.running)
                .frame(width: 5.5, height: 5.5)
        } else if git.additions > 0 {
            HStack(spacing: 1) {
                Circle().fill(Theme.running).frame(width: 4, height: 4)
                Circle().fill(Theme.failed).frame(width: 4, height: 4)
            }
        } else {
            Circle()
                .fill(Theme.waiting)
                .frame(width: 5.5, height: 5.5)
        }
    }

    // MARK: Expanded cards

    private func expandedSlot(_ kind: SessionTopOrbKind) -> some View {
        let cornerRadius = ConversationAppleMetrics.goalCardRadius
        return Group {
            if kind == .git {
                AppleCardHeightCap(maxHeight: maxGitCardHeight) {
                    expandedContent(kind)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                AppleCardHeightCap(maxHeight: maxCardHeight) {
                    ViewThatFits(in: .vertical) {
                        expandedContent(kind)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView(.vertical) {
                            expandedContent(kind)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { TopDockCardHitShield() }
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .glassEffect(
            .regular.tint(kind == .interactions ? Theme.waiting.opacity(0.08) : nil),
            in: .rect(cornerRadius: cornerRadius, style: .continuous),
        )
        .glassEffectID(kind.glassID, in: dockGlass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityIdentifier(expandedIdentifier(kind))
    }

    private func expandedIdentifier(_ kind: SessionTopOrbKind) -> String {
        switch kind {
        case .interactions: "session.interactionsChip"
        case .goal: "session.goalChip"
        case .plan: "session.planChip"
        case .git: "session.gitChip"
        case .subagents: "session.subagentsChip"
        case .backgroundTasks: "session.backgroundTasksChip"
        case .remoteDelegation: "session.remote.card"
        }
    }

    @ViewBuilder
    private func expandedContent(_ kind: SessionTopOrbKind) -> some View {
        switch kind {
        case .goal:
            goalCard()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .plan:
            planCard()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .subagents:
            subagentsCard()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .backgroundTasks:
            backgroundTasksCard()
                .frame(maxWidth: .infinity, alignment: .leading)
        case .git:
            if let workspaceGit {
                SessionWorkspaceGitCard(
                    summary: workspaceGit,
                    detail: workspaceGitDetail,
                    loading: workspaceGitDetailLoading,
                    errorMessage: workspaceGitDetailError,
                    unlocked: workspaceGitUnlocked,
                    maxCardHeight: maxGitCardHeight,
                    onRefresh: onRefreshGit,
                    onSelectFile: onSelectGitFile,
                    onCopyPath: onCopyGitPath,
                    onAskAboutFile: onAskAboutGitFile,
                    onOpenPaywall: onOpenGitPaywall,
                    onCollapse: onDismiss,
                )
            }
        case .remoteDelegation:
            if let remoteProvenance {
                RemoteDelegationCard(
                    provenance: remoteProvenance,
                    onReturn: onReturnToCaller,
                    onCollapse: onDismiss,
                )
            }
        case .interactions:
            InteractionsDock(
                composerFocused: false,
                onExpand: onInteractionsExpand,
                maxHeight: max(120, maxCardHeight - 48),
                onQuestionAnswered: onQuestionAnswered,
                embeddedInTopDock: true,
                onCollapse: onDismiss,
                onApprovalReceipt: onApprovalReceipt,
            )
        }
    }

    // MARK: Formatting

    private func goalPhaseLabel(_ goal: SessionGoal) -> String {
        switch goal.phase {
        case .active: String(localized: "Goal in progress")
        case .paused: String(localized: "Goal paused")
        case .blocked: String(localized: "Goal blocked")
        case .complete: String(localized: "Goal complete")
        }
    }

    private func goalPhaseColor(_ goal: SessionGoal) -> Color {
        switch goal.phase {
        case .active: Theme.accentText
        case .paused: .secondary
        case .blocked: Theme.waiting
        case .complete: Theme.running
        }
    }

    private func formatPlan(_ plan: SessionPlan?) -> String {
        guard let plan else { return String(localized: "Plan") }
        return String(
            format: String(localized: "Plan %lld/%lld"),
            plan.completedCount,
            plan.steps.count,
        )
    }
}
