//
//  DesignStyleSwitchTests.swift
//  DSH-MizarTests
//
//  Wave 5: Apple Design and Classic both lay out the five regions on a 320pt
//  phone, at the default size and at the largest accessibility size.
//

import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct DesignStyleSwitchTests {
    private static let width: CGFloat = 320
    private static let proposed = CGSize(width: width, height: 8_000)

    @Test
    func sourceKeepsBothDrawingsAndTheMorphReset() throws {
        try AppSourceContract.expectFragments(
            [
                "HomeYearCard(",
                "HomeRecentCard(",
                "padding(.horizontal, 16)",
                ".scrollIndicators(.hidden)",
                ".scrollBounceBehavior(.basedOnSize)",
            ],
            in: "DSH-Mizar/Views/Shell/HomeView.swift",
            describing: "the Apple Design home dashboard",
        )
        let home = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/HomeView.swift")
        #expect(!home.contains("arrow.uturn.backward"))
        #expect(
            !home.contains("ClassicHomePage(") && !home.contains("designStyle"),
            "Classic still changes the home page",
        )

        let settings = try AppSourceContract.text(at: "DSH-Mizar/Views/Settings/SettingsView.swift")
        try AppSourceContract.expectFragments(
            [
                "appleDirectory",
                ".appleSettingsListStyle(enabled: true)",
            ],
            in: "DSH-Mizar/Views/Settings/SettingsView.swift",
            describing: "the always-Apple Settings directory",
        )
        #expect(
            !settings.contains("classicDirectory"),
            "Classic still changes the Settings directory",
        )

        let account = try AppSourceContract.text(at: "DSH-Mizar/Views/Account/AccountScreen.swift")
        #expect(
            !account.contains("designStyle"),
            "Classic still changes the Account screen",
        )

        try AppSourceContract.expectFragments(
            [
                "composerStyleOverride",
                "ClassicSidebarView()",
                "morph.collapseAll()",
                "SidebarMorphStore()",
                "SidebarOverlaysHost(",
            ],
            in: "DSH-Mizar/Views/Shell/Sidebar.swift",
            describing: "the sidebar style switch",
        )
        let sidebar = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/Sidebar.swift")
        #expect(sidebar.contains("designStyle == .classic"))
        #expect(!sidebar.contains("NewSessionView()"))
        #expect(!sidebar.contains("BalanceView()"))
        #expect(!sidebar.contains("ConnectionPanel()"))

        try AppSourceContract.expectFragments(
            [
                "desktopcomputer",
                ".font(.caption)",
                ".font(.headline)",
                "Theme.Radius.lg",
                "Last year",
                "arrow.uturn.backward",
                ".accessibilityIdentifier(\"home.readings\")",
                ".accessibilityIdentifier(\"home.heatmap\")",
                ".accessibilityIdentifier(\"home.lastSession\")",
            ],
            in: "DSH-Mizar/Views/Shell/ClassicHomeView.swift",
            describing: "the classic home page",
        )
        try AppSourceContract.expectFragments(
            [
                "GlassCircleLabel(size: 38)",
                ".frame(height: 42)",
                ".frame(height: 48)",
                "Theme.Radius.md",
                ".frame(height: 28)",
                "String(localized: \"Online\")",
                "String(localized: \"Offline\")",
                ".frame(height: 54)",
                "Text(\"¥\")",
                "ringInset: 3.5",
                "cardRadius: CGFloat = 22",
                "ClassicBalanceCard()",
                "ClassicConnectionPanel()",
                "ClassicNewSessionSheet()",
                "ClassicNewWorkspaceSheet()",
                "ClassicSyncProgressSheet()",
                "AgentMark(engine:",
            ],
            in: "DSH-Mizar/Views/Shell/ClassicSidebarChrome.swift",
            describing: "the classic sidebar",
        )
        try AppSourceContract.expectFragments(
            [
                "systemName: \"xmark\"",
                ".accessibilityIdentifier(\"balance.done\")",
                "balance.explanation",
                ".fill.quaternary",
                "Keeping current",
                "workspace.new.path",
                "Anywhere else",
                ".accessibilityIdentifier(\"sync.done\")",
            ],
            in: "DSH-Mizar/Views/Shell/ClassicSidebarCards.swift",
            describing: "the classic popovers",
        )
    }

    @Test(arguments: [ComposerStyle.appleDesign, .classic], [DynamicTypeSize.large, .accessibility5])
    func fiveRegionsFitANarrowPhone(_ style: ComposerStyle, _ size: DynamicTypeSize) {
        let previous = UserDefaults.standard.string(forKey: ComposerStyle.storageKey)
        UserDefaults.standard.set(style.rawValue, forKey: ComposerStyle.storageKey)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: ComposerStyle.storageKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ComposerStyle.storageKey)
            }
        }

        let model = AppModel(conversations: InMemoryConversationCache())
        expectFinite(
            "sidebar",
            SidebarView()
                .environment(model)
                .environment(ShellState())
                .environment(\.composerStyleOverride, style),
            size: size,
        )
        expectFinite(
            "home",
            HomeView()
                .environment(model)
                .environment(\.composerStyleOverride, style),
            size: size,
        )
        expectFinite(
            "settings",
            NavigationStack {
                SettingsView()
                    .environment(model)
                    .environment(\.composerStyleOverride, style)
            },
            size: size,
        )
        expectFinite(
            "composer",
            ComposerFitProbe(style: style),
            size: size,
        )
        expectFinite(
            "conversation",
            ConversationFitProbe(style: style)
                .environment(model)
                .environment(\.composerStyleOverride, style),
            size: size,
        )
    }

    private func expectFinite(_ name: String, _ view: some View, size: DynamicTypeSize) {
        let controller = UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
        controller.safeAreaRegions = []
        let fitting = controller.sizeThatFits(in: Self.proposed)
        #expect(fitting.width.isFinite && fitting.height.isFinite, "\(name) \(size) \(fitting)")
        #expect(fitting.width > 0 && fitting.width <= Self.width + 1, "\(name) width \(fitting.width)")
        #expect(fitting.height > 0 && fitting.height <= Self.proposed.height + 1, "\(name) height \(fitting.height)")
    }
}

/// The resting composer, held the way the session holds it.
private struct ComposerFitProbe: View {
    var style: ComposerStyle
    @State private var text = ""
    @State private var focus = false
    @State private var expand = false
    @State private var model = AppModel()
    @State private var onDevice = ComposerOnDeviceInput()

    var body: some View {
        ComposerView(
            sessionId: "design-style-fit",
            stats: nil,
            text: $text,
            focused: $focus,
            expanded: $expand,
            showingModel: .constant(false),
            showingContext: .constant(false),
            showingCommands: .constant(false),
            showingEnhance: .constant(false),
            showingPermission: .constant(false),
            onDevice: onDevice,
            onSent: { _ in },
        )
        .environment(model)
        .environment(\.composerStyleOverride, style)
    }
}

/// A narrow slice of the transcript: a user row, a folded turn, a failure, and
/// the goal and plan cards. The session page is these pieces stacked.
private struct ConversationFitProbe: View {
    var style: ComposerStyle

    var body: some View {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let turn = ConversationTurn(
            turn: 1,
            prompts: [],
            steps: [],
            startedAt: start,
            endedAt: start.addingTimeInterval(76),
            endedReason: "completed",
            endSeq: 40,
        )
        let goal = SessionGoal(
            id: "fixture-goal",
            revision: 1,
            objective: "Bind the window to the host session.",
            phase: .paused,
            createdAt: start.addingTimeInterval(-2200),
            updatedAt: start,
        )
        let plan = SessionPlan(steps: [
            SessionPlanStep(id: 0, content: "Read the protocol", status: .completed),
            SessionPlanStep(id: 1, content: "Ship the card", status: .pending),
        ])
        let collapse: (() -> Void)? = style == .appleDesign ? {} : nil
        VStack(alignment: .leading, spacing: 12) {
            ConversationRow(item: ConversationItem.message(
                id: "user-1",
                role: .user,
                text: "Ship the parser and keep a long prompt readable at night.",
                at: start,
            ))
            TurnSummary(turn: turn)
            FailureCard(message: "Refactor the parser and run the tests.", at: start)
            SessionGoalCard(
                goal: goal,
                now: start,
                notice: nil,
                onEdit: {},
                onPause: {},
                onResume: {},
                onDelete: {},
                onCollapse: collapse,
            )
            SessionPlanCard(plan: plan, onCollapse: collapse)
        }
        .environment(\.composerStyleOverride, style)
    }
}
