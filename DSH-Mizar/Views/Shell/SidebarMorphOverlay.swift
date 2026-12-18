//
//  SidebarMorphOverlay.swift
//  DSH-Mizar
//
//  Unified persistent Liquid Glass morph overlay for the sidebar's controls:
//  refresh, the pinned new-session button, connection status, DSH balance, and settings.
//
//  Each control owns its own `GlassEffectContainer(spacing: 0)` and `@Namespace`
//  so neighbouring controls never melt together and each morph runs at 120Hz
//  without re-evaluating `SidebarView.body`.
//

import MizarKit
import SwiftUI
import UIKit

/// Every sidebar control that morphs into a floating Liquid Glass card.
enum SidebarMorphKind: String, Hashable, CaseIterable {
    case syncProgress
    case refreshUnreachable
    case newSession
    case connection
    case balance
    case settingsMenu

    enum VerticalAnchor: Equatable {
        case top
        case bottom
    }

    enum HorizontalAnchor: Equatable {
        case leading
        case center
        case trailing
    }

    var glassID: String {
        switch self {
        case .syncProgress, .refreshUnreachable:
            "sidebar.morph.refresh"
        default:
            "sidebar.morph.\(rawValue)"
        }
    }

    /// Every sidebar morph grows out of a control that stays on screen, so the
    /// glass can start on the same frame the finger landed on.
    var isPinned: Bool { true }

    var verticalAnchor: VerticalAnchor {
        switch self {
        case .syncProgress, .refreshUnreachable, .newSession:
            .top
        case .connection, .balance, .settingsMenu:
            .bottom
        }
    }

    var horizontalAnchor: HorizontalAnchor {
        switch self {
        case .connection:
            .leading
        case .balance:
            .center
        case .syncProgress, .refreshUnreachable, .newSession, .settingsMenu:
            .trailing
        }
    }

    /// Every expanded card shares one continuous corner.
    var cardRadius: CGFloat { 28 }

    var preferredWidth: CGFloat {
        switch self {
        case .refreshUnreachable:
            260
        case .settingsMenu:
            256
        default:
            PopoverSize.compact.width
        }
    }

    /// Minimum comfortable height for keyboard-bearing cards so they shift
    /// upward instead of being squeezed behind the software keyboard.
    var comfortHeight: CGFloat? {
        switch self {
        case .newSession:
            320
        default:
            nil
        }
    }

    /// Scrollable or input-bearing cards must not dismiss on an accidental drag
    /// inside the card itself.
    var dismissesOnCardDrag: Bool {
        switch self {
        case .refreshUnreachable, .settingsMenu:
            true
        default:
            false
        }
    }

    var resignsKeyboardOnDismiss: Bool {
        self == .newSession
    }
}

/// Pure geometric placement for a sidebar morph card inside its container.
struct SidebarMorphPlacement: Equatable {
    let cardWidth: CGFloat
    let cardLeading: CGFloat
    let cardVerticalInset: CGFloat
    let anchorVerticalInset: CGFloat
    let maxCardHeight: CGFloat

    static func compute(
        kind: SidebarMorphKind,
        anchorLocal: CGRect,
        containerSize: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        horizontalMargin: CGFloat = 16,
    ) -> SidebarMorphPlacement {
        let maxAvailableWidth = max(200, containerSize.width - horizontalMargin * 2)
        let cardWidth = min(kind.preferredWidth, maxAvailableWidth)

        let rawLeading: CGFloat = switch kind.horizontalAnchor {
        case .leading:
            anchorLocal.minX
        case .center:
            anchorLocal.midX - cardWidth / 2
        case .trailing:
            anchorLocal.maxX - cardWidth
        }

        let maxLeading = max(horizontalMargin, containerSize.width - horizontalMargin - cardWidth)
        let cardLeading = min(max(horizontalMargin, rawLeading), maxLeading)

        let topLimit = safeTop + 8
        let bottomLimit = safeBottom + 8

        switch kind.verticalAnchor {
        case .top:
            let anchorVerticalInset = anchorLocal.minY
            let baseTop = max(topLimit, anchorLocal.minY)
            let cardVerticalInset: CGFloat
            if let comfort = kind.comfortHeight {
                let availableFromBase = containerSize.height - baseTop - bottomLimit
                if availableFromBase < comfort {
                    cardVerticalInset = max(topLimit, containerSize.height - bottomLimit - comfort)
                } else {
                    cardVerticalInset = baseTop
                }
            } else {
                cardVerticalInset = baseTop
            }
            let maxCardHeight = max(140, containerSize.height - cardVerticalInset - bottomLimit)
            return SidebarMorphPlacement(
                cardWidth: cardWidth,
                cardLeading: cardLeading,
                cardVerticalInset: cardVerticalInset,
                anchorVerticalInset: anchorVerticalInset,
                maxCardHeight: maxCardHeight,
            )

        case .bottom:
            let anchorVerticalInset = containerSize.height - anchorLocal.maxY
            let cardVerticalInset = max(bottomLimit, anchorVerticalInset)
            let maxCardHeight = max(140, containerSize.height - topLimit - cardVerticalInset)
            return SidebarMorphPlacement(
                cardWidth: cardWidth,
                cardLeading: cardLeading,
                cardVerticalInset: cardVerticalInset,
                anchorVerticalInset: anchorVerticalInset,
                maxCardHeight: maxCardHeight,
            )
        }
    }
}

// MARK: - Morph Store

/// Isolated observable store driving both `SidebarMorphOverlay` and
/// `AgentSwitcherOverlay` without triggering re-renders on `SidebarView.body`.
@MainActor
@Observable
final class SidebarMorphStore {
    var expandedKind: SidebarMorphKind? {
        didSet {
            let previousRefresh: SidebarMorphKind? =
                (oldValue == .syncProgress || oldValue == .refreshUnreachable) ? oldValue : nil
            let currentRefresh: SidebarMorphKind? =
                (expandedKind == .syncProgress || expandedKind == .refreshUnreachable) ? expandedKind : nil
            if previousRefresh != currentRefresh {
                refreshExpandedKind = currentRefresh
            }
            let create = expandedKind == .newSession
            if createExpanded != create {
                createExpanded = create
            }
        }
    }
    /// Narrowed mirrors so opening a bottom card does not invalidate the top slots.
    private(set) var refreshExpandedKind: SidebarMorphKind?
    private(set) var createExpanded = false
    var pinnedFrames: [SidebarMorphKind: CGRect] = [:]
    var agentExpanded: Bool = false
    var agentCapsuleFrame: CGRect = .zero

    @ObservationIgnored var expandedCardLocalRect: CGRect = .zero

    var isActive: Bool {
        expandedKind != nil
    }

    func updatePinnedFrame(_ kind: SidebarMorphKind, _ frame: CGRect) {
        guard kind.isPinned, frame != .zero else { return }
        if let existing = pinnedFrames[kind], !Self.differs(existing, frame) {
            return
        }
        pinnedFrames[kind] = frame
    }

    func updateAgentCapsuleFrame(_ frame: CGRect) {
        guard frame != .zero else { return }
        if agentCapsuleFrame != .zero, !Self.differs(agentCapsuleFrame, frame) {
            return
        }
        agentCapsuleFrame = frame
    }

    func openAgentPicker() {
        collapse()
        guard !agentExpanded else { return }
        withMizarAnimation(.mizarMorphIn) {
            agentExpanded = true
        }
    }

    func collapseAgentPicker() {
        guard agentExpanded else { return }
        withMizarAnimation(.mizarMorphOut) {
            agentExpanded = false
        }
    }

    func open(_ kind: SidebarMorphKind) {
        collapseAgentPicker()
        withMizarAnimation(.mizarMorphIn) {
            expandedKind = kind
        }
    }

    func collapse(after: (() -> Void)? = nil) {
        if expandedKind?.resignsKeyboardOnDismiss == true {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }

        guard expandedKind != nil else {
            after?()
            return
        }

        withAnimation(Motion.pick(.mizarMorphOut), completionCriteria: .removed) {
            expandedKind = nil
        } completion: { }
        after?()
    }

    /// Dismisses any open sidebar card without running a competing morph-out
    /// animation, then invokes `action` on a fresh frame.
    ///
    /// Presenting a UIKit `.sheet` on the same frame as a Liquid Glass
    /// `.matchedGeometry` collapse makes sheet construction fight the spring
    /// animation and freezes a half-shrunk card behind the rising sheet.
    func collapseForPresentation(then action: @escaping () -> Void) {
        if expandedKind?.resignsKeyboardOnDismiss == true {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }

        guard expandedKind != nil || agentExpanded else {
            action()
            return
        }

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            expandedKind = nil
            agentExpanded = false
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) {
            action()
        }
    }

    func collapseAll() {
        collapseAgentPicker()
        collapse()
    }

    private static func differs(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) > 0.5
            || abs(a.minY - b.minY) > 0.5
            || abs(a.width - b.width) > 0.5
            || abs(a.height - b.height) > 0.5
    }
}

// MARK: - Shared Collapsed Button Labels

/// The pinned + : identifier, tour anchor, and the long-press workspace menu.
struct SidebarNewSessionButtonChrome<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(.plain)
            .sidebarNewSessionMenu()
            .accessibilityLabel(Text("New session"))
            .accessibilityIdentifier("sessions.new")
            .interfaceTourAnchor(.newControls)
    }
}

private struct SidebarNewSessionMenu: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.contextMenu {
            ForEach(model.workspaceChoices) { workspace in
                Button {
                    Task { await model.createSession(cwd: workspace.path) }
                } label: {
                    Label(workspace.title, systemImage: "folder")
                }
            }
        }
    }
}

extension View {
    fileprivate func sidebarNewSessionMenu() -> some View {
        modifier(SidebarNewSessionMenu())
    }
}

struct SidebarConnectionLabel: View {
    let isConnected: Bool
    let headline: String
    let runningPollIsActive: Bool
    let isExpanded: Bool

    var body: some View {
        HStack(spacing: 8) {
            ConnectionDot(live: isConnected, size: 8)
            Text(headline)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .contentTransition(.opacity)
            Spacer(minLength: 4)
            if runningPollIsActive {
                MizarRing(ink: 13, motion: .running)
                    .transition(.opacity)
            }
            Image(systemName: "chevron.up")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .animation(Motion.pick(.mizarSnappy), value: isExpanded)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 44)
        .contentShape(.capsule)
    }
}

struct SidebarBalanceLabel: View {
    var body: some View {
        Image(systemName: "yensign")
            .font(.system(size: 17, weight: .medium))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
    }
}

// MARK: - Persistent Overlay

/// Draws each sidebar control and its expanded Liquid Glass card inside its own
/// dedicated `GlassEffectContainer(spacing: 0)` so buttons never bleed together.
struct SidebarMorphOverlay: View {
    let store: SidebarMorphStore
    let refreshing: Bool
    let connectionStatus: String
    let connectionRoute: String
    let onTapRefresh: () -> Void
    let onOpenAccount: () -> Void
    let onOpenSettings: () -> Void

    nonisolated private static let spaceName = "sidebar.morph.space"
    @State private var safeTop: CGFloat = 0
    @State private var safeBottom: CGFloat = 0

    var body: some View {
        ZStack {
            GeometryReader { fullProxy in
                let origin = fullProxy.frame(in: .global).origin
                let size = fullProxy.size

                ZStack(alignment: .topLeading) {
                    if let refreshGlobal = store.pinnedFrames[.syncProgress] {
                        RefreshMorphSlot(
                            store: store,
                            anchorLocal: localRect(refreshGlobal, origin: origin),
                            containerSize: size,
                            safeTop: safeTop,
                            safeBottom: safeBottom,
                            refreshing: refreshing,
                            spaceName: Self.spaceName,
                            onTapRefresh: onTapRefresh,
                        )
                    }

                    if let connectionGlobal = store.pinnedFrames[.connection] {
                        ConnectionMorphSlot(
                            store: store,
                            anchorLocal: localRect(connectionGlobal, origin: origin),
                            containerSize: size,
                            safeTop: safeTop,
                            safeBottom: safeBottom,
                            status: connectionStatus,
                            route: connectionRoute,
                            spaceName: Self.spaceName,
                        )
                    }

                    if let balanceGlobal = store.pinnedFrames[.balance] {
                        BalanceMorphSlot(
                            store: store,
                            anchorLocal: localRect(balanceGlobal, origin: origin),
                            containerSize: size,
                            safeTop: safeTop,
                            safeBottom: safeBottom,
                            spaceName: Self.spaceName,
                        )
                    }

                    if let settingsGlobal = store.pinnedFrames[.settingsMenu] {
                        SettingsMorphSlot(
                            store: store,
                            anchorLocal: localRect(settingsGlobal, origin: origin),
                            containerSize: size,
                            safeTop: safeTop,
                            safeBottom: safeBottom,
                            spaceName: Self.spaceName,
                            onOpenAccount: onOpenAccount,
                            onOpenSettings: onOpenSettings,
                        )
                    }

                    if let createGlobal = store.pinnedFrames[.newSession] {
                        CreateMorphSlot(
                            store: store,
                            anchorLocal: localRect(createGlobal, origin: origin),
                            containerSize: size,
                            safeTop: safeTop,
                            safeBottom: safeBottom,
                            spaceName: Self.spaceName,
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .coordinateSpace(name: Self.spaceName)
                .background {
                    SidebarOverlayTouchAndFeedback(store: store)
                }
            }
            // Ignore container safe areas so global frames map directly into local
            // coordinates, while keeping keyboard safe area active so input cards
            // shift above the keyboard automatically.
            .ignoresSafeArea(.container, edges: .all)
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
            if abs(insets.top - safeTop) > 0.5 { safeTop = insets.top }
            if abs(insets.bottom - safeBottom) > 0.5 { safeBottom = insets.bottom }
        }
    }

    private func localRect(_ global: CGRect, origin: CGPoint) -> CGRect {
        CGRect(
            x: global.minX - origin.x,
            y: global.minY - origin.y,
            width: global.width,
            height: global.height,
        )
    }
}

private struct SidebarOverlayTouchAndFeedback: View {
    let store: SidebarMorphStore

    var body: some View {
        Color.clear
            .mizarFeedback(.impact(flexibility: .soft), trigger: store.expandedKind)
            .background {
                OutsideWindowTouchObserver(
                    excludedLocalRectProvider: { store.expandedCardLocalRect },
                    isActive: store.expandedKind != nil,
                ) {
                    store.collapse()
                }
            }
    }
}

// MARK: - Per-Control Slots

private struct RefreshMorphSlot: View {
    @Environment(AppModel.self) private var model
    let store: SidebarMorphStore
    let anchorLocal: CGRect
    let containerSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let refreshing: Bool
    let spaceName: String
    let onTapRefresh: () -> Void

    @Namespace private var glass

    var body: some View {
        let activeKind: SidebarMorphKind =
            store.refreshExpandedKind == .refreshUnreachable ? .refreshUnreachable : .syncProgress
        let isExpanded = store.refreshExpandedKind != nil
        let placement = SidebarMorphPlacement.compute(
            kind: activeKind,
            anchorLocal: anchorLocal,
            containerSize: containerSize,
            safeTop: safeTop,
            safeBottom: safeBottom,
        )

        ZStack(alignment: .topLeading) {
            GlassEffectContainer(spacing: 0) {
                if isExpanded {
                    Group {
                        if activeKind == .refreshUnreachable {
                            RefreshUnreachableNote()
                        } else {
                            SyncProgressSheet()
                        }
                    }
                    .frame(width: placement.cardWidth)
                    .frame(maxHeight: placement.maxCardHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .glassEffect(.regular, in: .rect(cornerRadius: activeKind.cardRadius, style: .continuous))
                    .glassEffectID(activeKind.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .modifier(ExpandedCardBehaviors(
                        store: store,
                        dismissesOnCardDrag: activeKind.dismissesOnCardDrag,
                        spaceName: spaceName,
                    ))
                } else {
                    Button(action: onTapRefresh) {
                        RefreshGlyph.live(
                            running: refreshing,
                            fraction: model.isSyncing ? model.syncFraction : nil,
                        )
                        .frame(width: 40, height: 40)
                        .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.autoRefreshing && !model.isSyncing)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID(SidebarMorphKind.syncProgress.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(Text("Refresh"))
                    .accessibilityIdentifier("sessions.refresh")
                }
            }
            .padding(.leading, isExpanded ? placement.cardLeading : anchorLocal.minX)
            .padding(.top, isExpanded ? placement.cardVerticalInset : placement.anchorVerticalInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zIndex(isExpanded ? 20 : 0)
    }
}

private struct ConnectionMorphSlot: View {
    @Environment(AppModel.self) private var model
    let store: SidebarMorphStore
    let anchorLocal: CGRect
    let containerSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let status: String
    let route: String
    let spaceName: String

    @Namespace private var glass

    var body: some View {
        let isExpanded = store.expandedKind == .connection
        let bottomCardExpanded = store.expandedKind?.verticalAnchor == .bottom
        let isOccluded = !isExpanded && bottomCardExpanded
        let placement = SidebarMorphPlacement.compute(
            kind: .connection,
            anchorLocal: anchorLocal,
            containerSize: containerSize,
            safeTop: safeTop,
            safeBottom: safeBottom,
        )

        ZStack(alignment: .bottomLeading) {
            GlassEffectContainer(spacing: 0) {
                if isExpanded {
                    ConnectionPanel(width: nil)
                        .frame(width: placement.cardWidth)
                        .frame(maxHeight: placement.maxCardHeight)
                        .fixedSize(horizontal: false, vertical: true)
                        .glassEffect(.regular, in: .rect(cornerRadius: SidebarMorphKind.connection.cardRadius, style: .continuous))
                        .glassEffectID(SidebarMorphKind.connection.glassID, in: glass)
                        .glassEffectTransition(.matchedGeometry)
                        .modifier(ExpandedCardBehaviors(
                            store: store,
                            dismissesOnCardDrag: SidebarMorphKind.connection.dismissesOnCardDrag,
                            spaceName: spaceName,
                        ))
                } else {
                    Button {
                        store.open(.connection)
                    } label: {
                        SidebarConnectionLabel(
                            isConnected: model.isConnected,
                            headline: SidebarConnectionCopy.headline(for: model),
                            runningPollIsActive: model.runningPollIsActive,
                            isExpanded: isExpanded,
                        )
                        .frame(width: anchorLocal.width, height: anchorLocal.height)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID(SidebarMorphKind.connection.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(Text(String(
                        format: String(localized: "Connection, %@"),
                        "\(status), \(route)",
                    )))
                    .accessibilityIdentifier("sidebar.connection")
                }
            }
            .padding(.leading, isExpanded ? placement.cardLeading : anchorLocal.minX)
            .padding(.bottom, isExpanded ? placement.cardVerticalInset : placement.anchorVerticalInset)
            .opacity(isOccluded ? 0 : 1)
            .allowsHitTesting(!isOccluded)
            .accessibilityHidden(isOccluded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .zIndex(isExpanded ? 20 : 0)
    }
}

private struct BalanceMorphSlot: View {
    @Environment(AppModel.self) private var model
    let store: SidebarMorphStore
    let anchorLocal: CGRect
    let containerSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let spaceName: String

    @Namespace private var glass

    var body: some View {
        if model.agentTarget?.engine == .dsh {
            card
        }
    }

    @ViewBuilder
    private var card: some View {
        let isExpanded = store.expandedKind == .balance
        let bottomCardExpanded = store.expandedKind?.verticalAnchor == .bottom
        let isOccluded = !isExpanded && bottomCardExpanded
        let placement = SidebarMorphPlacement.compute(
            kind: .balance,
            anchorLocal: anchorLocal,
            containerSize: containerSize,
            safeTop: safeTop,
            safeBottom: safeBottom,
        )

        ZStack(alignment: .bottomLeading) {
            GlassEffectContainer(spacing: 0) {
                if isExpanded {
                    BalanceView(width: nil)
                        .frame(width: placement.cardWidth)
                        .frame(maxHeight: placement.maxCardHeight)
                        .fixedSize(horizontal: false, vertical: true)
                        .glassEffect(.regular, in: .rect(cornerRadius: SidebarMorphKind.balance.cardRadius, style: .continuous))
                        .glassEffectID(SidebarMorphKind.balance.glassID, in: glass)
                        .glassEffectTransition(.matchedGeometry)
                        .modifier(ExpandedCardBehaviors(
                            store: store,
                            dismissesOnCardDrag: SidebarMorphKind.balance.dismissesOnCardDrag,
                            spaceName: spaceName,
                        ))
                } else {
                    Button {
                        store.open(.balance)
                    } label: {
                        SidebarBalanceLabel()
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID(SidebarMorphKind.balance.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(Text("balance.title"))
                    .accessibilityIdentifier("sidebar.balance")
                }
            }
            .padding(.leading, isExpanded ? placement.cardLeading : anchorLocal.minX)
            .padding(.bottom, isExpanded ? placement.cardVerticalInset : placement.anchorVerticalInset)
            .opacity(isOccluded ? 0 : 1)
            .allowsHitTesting(!isOccluded)
            .accessibilityHidden(isOccluded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .zIndex(isExpanded ? 20 : 0)
    }
}

private struct SettingsMorphSlot: View {
    @Environment(AppModel.self) private var model
    let store: SidebarMorphStore
    let anchorLocal: CGRect
    let containerSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let spaceName: String
    let onOpenAccount: () -> Void
    let onOpenSettings: () -> Void

    @Namespace private var glass

    var body: some View {
        let isExpanded = store.expandedKind == .settingsMenu
        let bottomCardExpanded = store.expandedKind?.verticalAnchor == .bottom
        let isOccluded = !isExpanded && bottomCardExpanded
        let placement = SidebarMorphPlacement.compute(
            kind: .settingsMenu,
            anchorLocal: anchorLocal,
            containerSize: containerSize,
            safeTop: safeTop,
            safeBottom: safeBottom,
        )

        ZStack(alignment: .bottomLeading) {
            GlassEffectContainer(spacing: 0) {
                if isExpanded {
                    SidebarSettingsMenu(
                        onOpenAccount: onOpenAccount,
                        onOpenSettings: onOpenSettings,
                    )
                    .frame(width: placement.cardWidth)
                    .frame(maxHeight: placement.maxCardHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .glassEffect(.regular, in: .rect(cornerRadius: SidebarMorphKind.settingsMenu.cardRadius, style: .continuous))
                    .glassEffectID(SidebarMorphKind.settingsMenu.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .modifier(ExpandedCardBehaviors(
                        store: store,
                        dismissesOnCardDrag: SidebarMorphKind.settingsMenu.dismissesOnCardDrag,
                        spaceName: spaceName,
                    ))
                } else {
                    Button {
                        store.open(.settingsMenu)
                    } label: {
                        SidebarSettingsLabelContent(
                            isLoggedIn: model.account.isLoggedIn,
                            user: model.account.user,
                            image: model.account.customAvatar,
                            isExpanded: false,
                            size: 44,
                            ringInset: 3,
                        )
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID(SidebarMorphKind.settingsMenu.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .accessibilityLabel(Text("Settings"))
                    .accessibilityIdentifier("sidebar.settings")
                }
            }
            .padding(.leading, isExpanded ? placement.cardLeading : anchorLocal.minX)
            .padding(.bottom, isExpanded ? placement.cardVerticalInset : placement.anchorVerticalInset)
            .opacity(isOccluded ? 0 : 1)
            .allowsHitTesting(!isOccluded)
            .accessibilityHidden(isOccluded)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .zIndex(isExpanded ? 20 : 0)
    }
}

/// The pinned + button and the one card it grows into. Measured on the same
/// frame the finger lands on, so the morph does not wait for a scroll layout pass.
private struct CreateMorphSlot: View {
    let store: SidebarMorphStore
    let anchorLocal: CGRect
    let containerSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let spaceName: String

    @Namespace private var glass

    var body: some View {
        let isExpanded = store.createExpanded
        let placement = SidebarMorphPlacement.compute(
            kind: .newSession,
            anchorLocal: anchorLocal,
            containerSize: containerSize,
            safeTop: safeTop,
            safeBottom: safeBottom,
        )

        ZStack(alignment: .topLeading) {
            GlassEffectContainer(spacing: 0) {
                if isExpanded {
                    SidebarCreateCard(maxCardHeight: placement.maxCardHeight) {
                        store.collapse()
                    }
                    .frame(width: placement.cardWidth)
                    .frame(maxHeight: placement.maxCardHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .glassEffect(.regular, in: .rect(cornerRadius: SidebarMorphKind.newSession.cardRadius, style: .continuous))
                    .glassEffectID(SidebarMorphKind.newSession.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                    .modifier(ExpandedCardBehaviors(
                        store: store,
                        dismissesOnCardDrag: SidebarMorphKind.newSession.dismissesOnCardDrag,
                        spaceName: spaceName,
                    ))
                } else {
                    SidebarNewSessionButtonChrome {
                        store.open(.newSession)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(.circle)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID(SidebarMorphKind.newSession.glassID, in: glass)
                    .glassEffectTransition(.matchedGeometry)
                }
            }
            .padding(.leading, isExpanded ? placement.cardLeading : anchorLocal.minX)
            .padding(.top, isExpanded ? placement.cardVerticalInset : placement.anchorVerticalInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zIndex(isExpanded ? 20 : 1)
    }
}

// MARK: - Helpers

private struct ExpandedCardBehaviors: ViewModifier {
    let store: SidebarMorphStore
    let dismissesOnCardDrag: Bool
    let spaceName: String

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(spaceName))
            } action: { frame in
                store.expandedCardLocalRect = frame
            }
            .modifier(OptionalCardDragDismiss(enabled: dismissesOnCardDrag) {
                store.collapse()
            })
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { store.collapse() }
    }
}

private struct OptionalCardDragDismiss: ViewModifier {
    let enabled: Bool
    let onDismiss: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { _ in onDismiss() },
            )
        } else {
            content
        }
    }
}
