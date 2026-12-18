//
//  SidebarMorphLayoutTests.swift
//  DSH-MizarTests
//
//  Placement math, source contracts, and layout sanity for the sidebar's
//  Liquid Glass morph overlay, glass avatar ring, and settings menu card.
//

import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
struct SidebarMorphLayoutTests {
    @Test(arguments: [CGFloat(320), CGFloat(330)])
    func placementStaysWithinSidebarBoundsForAllKinds(_ width: CGFloat) {
        let container = CGSize(width: width, height: 844)
        let anchors: [SidebarMorphKind: CGRect] = [
            .syncProgress: CGRect(x: width - 56, y: 66, width: 40, height: 40),
            .refreshUnreachable: CGRect(x: width - 56, y: 66, width: 40, height: 40),
            .newSession: CGRect(x: width - 56, y: 150, width: 40, height: 40),
            .connection: CGRect(x: 16, y: 756, width: width - 136, height: 44),
            .balance: CGRect(x: width - 112, y: 756, width: 44, height: 44),
            .settingsMenu: CGRect(x: width - 60, y: 756, width: 44, height: 44),
        ]

        for kind in SidebarMorphKind.allCases {
            let anchor = anchors[kind]!
            let placement = SidebarMorphPlacement.compute(
                kind: kind,
                anchorLocal: anchor,
                containerSize: container,
                safeTop: 59,
                safeBottom: 34,
            )

            #expect(kind.cardRadius == 28)
            #expect(placement.cardWidth <= width - 32)
            #expect(placement.cardLeading >= 16)
            #expect(placement.cardLeading + placement.cardWidth <= width - 16 + 0.01)
            #expect(placement.maxCardHeight >= 140)
            #expect(placement.cardVerticalInset >= 0)
        }
    }

    @Test
    func placementAlignsTrailingCenterAndLeadingAnchors() {
        let width: CGFloat = 330
        let container = CGSize(width: width, height: 844)

        let refresh = SidebarMorphPlacement.compute(
            kind: .syncProgress,
            anchorLocal: CGRect(x: 274, y: 66, width: 40, height: 40),
            containerSize: container,
            safeTop: 59,
            safeBottom: 34,
        )
        // Clamped to the 16pt margin: the 320pt card is wider than the 40pt anchor.
        #expect(abs(refresh.cardLeading - 16) < 0.5)
        #expect(abs((refresh.cardLeading + refresh.cardWidth) - 314) < 0.5)

        let create = SidebarMorphPlacement.compute(
            kind: .newSession,
            anchorLocal: CGRect(x: 274, y: 150, width: 40, height: 40),
            containerSize: container,
            safeTop: 59,
            safeBottom: 34,
        )
        // The + circle and the refresh circle share one trailing edge.
        #expect(abs((create.cardLeading + create.cardWidth) - 314) < 0.5)

        let connection = SidebarMorphPlacement.compute(
            kind: .connection,
            anchorLocal: CGRect(x: 16, y: 756, width: 194, height: 44),
            containerSize: container,
            safeTop: 59,
            safeBottom: 34,
        )
        #expect(abs(connection.cardLeading - 16) < 0.5)

        let balance = SidebarMorphPlacement.compute(
            kind: .balance,
            anchorLocal: CGRect(x: 218, y: 756, width: 44, height: 44),
            containerSize: container,
            safeTop: 59,
            safeBottom: 34,
        )
        #expect(abs(balance.cardLeading - (width - 16 - balance.cardWidth)) < 0.5)

        let settings = SidebarMorphPlacement.compute(
            kind: .settingsMenu,
            anchorLocal: CGRect(x: 270, y: 756, width: 44, height: 44),
            containerSize: container,
            safeTop: 59,
            safeBottom: 34,
        )
        #expect(abs((settings.cardLeading + settings.cardWidth) - 314) < 0.5)
    }

    @Test
    func keyboardShrinkageShiftsInputCardsUpward() {
        let full = SidebarMorphPlacement.compute(
            kind: .newSession,
            anchorLocal: CGRect(x: 169, y: 180, width: 149, height: 48),
            containerSize: CGSize(width: 330, height: 844),
            safeTop: 59,
            safeBottom: 34,
        )
        let withKeyboard = SidebarMorphPlacement.compute(
            kind: .newSession,
            anchorLocal: CGRect(x: 169, y: 180, width: 149, height: 48),
            containerSize: CGSize(width: 330, height: 490),
            safeTop: 59,
            safeBottom: 8,
        )

        #expect(withKeyboard.cardVerticalInset < full.cardVerticalInset)
        #expect(withKeyboard.maxCardHeight < full.maxCardHeight)
        #expect(withKeyboard.cardVerticalInset >= 59 + 8)
    }

    @Test
    func sidebarUsesPersistentMorphOverlayAndTouchPassthroughContract() throws {
        try AppSourceContract.expectFragments(
            [
                "SidebarMorphStore()",
                "SidebarOverlaysHost(",
                "SidebarMorphLifecycleBridge(",
                "GlassAvatarLabel(",
                "SidebarNewSessionButtonChrome",
                "morph.open(.newSession)",
                "morph.open(.connection)",
                "morph.open(.balance)",
                "morph.open(.settingsMenu)",
            ],
            in: "DSH-Mizar/Views/Shell/Sidebar.swift",
            describing: "persistent isolated sidebar morph wiring",
        )

        let sidebar = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/Sidebar.swift")
        #expect(!sidebar.contains("morph.open(.newWorkspace)"))
        #expect(!sidebar.contains("SyncProgressSheet()"))
        #expect(!sidebar.contains("RefreshUnreachableNote()"))
        #expect(!sidebar.contains("NewWorkspaceView()"))
        #expect(!sidebar.contains("NewSessionView()"))
        #expect(!sidebar.contains("SidebarCreateCard("))
        #expect(!sidebar.contains("ConnectionPanel()"))
        #expect(!sidebar.contains("BalanceView()"))

        try AppSourceContract.expectIdentifiers(
            ["sessions.newWorkspace"],
            in: "DSH-Mizar/Views/NewSessionView.swift",
        )
        try AppSourceContract.expectIdentifiers(
            ["workspace.new.path", "workspace.new.create"],
            in: "DSH-Mizar/Views/NewWorkspaceView.swift",
        )
        try AppSourceContract.expectIdentifiers(
            [
                "sessions.new",
                "sessions.refresh",
                "sidebar.connection",
                "sidebar.balance",
                "sidebar.settings",
            ],
            in: "DSH-Mizar/Views/Shell/SidebarMorphOverlay.swift",
        )
        try AppSourceContract.expectFragments(
            [
                "GlassEffectContainer(spacing: 0)",
                ".glassEffectTransition(.matchedGeometry)",
                "OutsideWindowTouchObserver(",
            ],
            in: "DSH-Mizar/Views/Shell/SidebarMorphOverlay.swift",
            describing: "per-control morph container and passthrough dismiss",
        )
        let overlay = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/SidebarMorphOverlay.swift")
        #expect(!overlay.contains("DragGesture(minimumDistance: 0)"))
        #expect(!overlay.contains("GlassEffectContainer(spacing: 32)"))

        let agentSwitcher = try AppSourceContract.text(at: "DSH-Mizar/Views/AgentSwitcher.swift")
        #expect(agentSwitcher.contains("GlassEffectContainer(spacing: 0)"))
        #expect(agentSwitcher.contains(".glassEffectTransition(.matchedGeometry)"))
        #expect(!agentSwitcher.contains("DragGesture(minimumDistance: 0)"))

        try AppSourceContract.expectIdentifiers(
            [
                "sidebar.settings.menu",
                "sidebar.settings.account",
                "sidebar.settings.open",
            ],
            in: "DSH-Mizar/Views/Shell/SidebarSettingsMenu.swift",
        )
    }

    @Test
    func createCardAndNewWorkspaceFormHugContent() {
        let model = AppModel()
        let workspaceHost = UIHostingController(
            rootView: NewWorkspaceView(onBack: {}, onCreated: {})
                .environment(model)
                .environment(\.dynamicTypeSize, .large)
                .frame(width: 288)
                .frame(maxHeight: 600)
                .fixedSize(horizontal: false, vertical: true),
        )
        let workspaceSize = workspaceHost.sizeThatFits(in: CGSize(width: 288, height: 600))
        #expect(workspaceSize.height.isFinite)
        #expect(workspaceSize.width <= 289)
        #expect(workspaceSize.height > 140 && workspaceSize.height < 280)

        let sessionHost = UIHostingController(
            rootView: SidebarCreateCard(maxCardHeight: 600, onDismiss: {})
                .environment(model)
                .environment(\.dynamicTypeSize, .large)
                .frame(width: 288)
                .frame(maxHeight: 600)
                .fixedSize(horizontal: false, vertical: true),
        )
        let sessionSize = sessionHost.sizeThatFits(in: CGSize(width: 288, height: 600))
        #expect(sessionSize.height.isFinite)
        #expect(sessionSize.width <= 289)
        #expect(sessionSize.height > 44 && sessionSize.height < 200)
    }

    @Test(arguments: [DynamicTypeSize.large, DynamicTypeSize.accessibility5])
    func createCardAndConnectionPanelFitNarrowSidebar(_ size: DynamicTypeSize) {
        let model = AppModel()
        let width: CGFloat = 288
        let createHost = UIHostingController(
            rootView: SidebarCreateCard(maxCardHeight: 520, onDismiss: {})
                .environment(model)
                .environment(\.dynamicTypeSize, size)
                .frame(width: width)
                .frame(maxHeight: 800)
                .fixedSize(horizontal: false, vertical: true),
        )
        let createSize = createHost.sizeThatFits(in: CGSize(width: width, height: 4000))
        #expect(createSize.width.isFinite && createSize.height.isFinite)
        #expect(createSize.width > 0 && createSize.width <= width + 1)
        #expect(createSize.height > 0 && createSize.height < 4000)

        let panelHost = UIHostingController(
            rootView: ConnectionPanel(width: width)
                .environment(model)
                .environment(\.dynamicTypeSize, size)
                .frame(width: width)
                .frame(maxHeight: 4000)
                .fixedSize(horizontal: false, vertical: true),
        )
        let panelSize = panelHost.sizeThatFits(in: CGSize(width: width, height: 4000))
        #expect(panelSize.width.isFinite && panelSize.height.isFinite)
        #expect(panelSize.width > 0 && panelSize.width <= width + 1)
        #expect(panelSize.height > 0 && panelSize.height < 4000)
    }

    @Test(arguments: [DynamicTypeSize.large, DynamicTypeSize.accessibility5])
    func glassAvatarAndSettingsMenuFitCleanly(_ size: DynamicTypeSize) {
        let model = AppModel()
        let avatarHost = UIHostingController(
            rootView: GlassAvatarLabel(user: SnapshotFixtures.paidAppleLinkedUser, size: 44, ringInset: 3)
                .environment(\.dynamicTypeSize, size),
        )
        let avatarSize = avatarHost.sizeThatFits(in: CGSize(width: 200, height: 200))
        #expect(avatarSize.width.isFinite && avatarSize.height.isFinite)
        #expect(avatarSize.width >= 44 && avatarSize.height >= 44)

        let menuHost = UIHostingController(
            rootView: SidebarSettingsMenu(onOpenAccount: {}, onOpenSettings: {})
                .environment(model)
                .environment(\.dynamicTypeSize, size)
                .frame(width: 256),
        )
        let menuSize = menuHost.sizeThatFits(in: CGSize(width: 256, height: 400))
        #expect(menuSize.width.isFinite && menuSize.height.isFinite)
        #expect(menuSize.width <= 256 + 1)
        #expect(menuSize.height > 80)
    }

    @Test
    func collapseForPresentationClearsMorphImmediatelyAndDefersSheetWhenOpen() async throws {
        let store = SidebarMorphStore()
        var immediateRuns = 0
        store.collapseForPresentation { immediateRuns += 1 }
        #expect(immediateRuns == 1)

        store.expandedKind = .settingsMenu
        store.agentExpanded = true
        var presented = false
        store.collapseForPresentation { presented = true }

        // Collapsed synchronously without running a competing morph-out animation;
        // sheet presentation waits one frame so CoreAnimation commits the resting avatar first.
        #expect(store.expandedKind == nil)
        #expect(!store.agentExpanded)
        #expect(!presented)

        try await Task.sleep(for: .milliseconds(40))
        #expect(presented)

        try AppSourceContract.expectFragments(
            [
                "onOpenAccount: { morph.collapseForPresentation { openAccountSheet() } }",
                "onOpenSettings: { morph.collapseForPresentation { openSettingsSheet(topic: nil) } }",
            ],
            in: "DSH-Mizar/Views/Shell/Sidebar.swift",
            describing: "settings menu sheet presentation avoids competing morph-out",
        )
    }
}
