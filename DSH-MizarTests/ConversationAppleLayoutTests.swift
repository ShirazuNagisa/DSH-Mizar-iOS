//
//  ConversationAppleLayoutTests.swift
//  DSH-MizarTests
//
//  Wave 4: Apple Design and Classic both fit a 320pt column, at the default
//  size and at the largest accessibility size, and the Liquid Glass morph
//  stays declared where the session chrome draws it.
//

import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
struct ConversationAppleLayoutTests {
    private static let width: CGFloat = 320
    private static let proposed = CGSize(width: width, height: 10_000)

    @Test
    func appleConversationSourceKeepsTheMorphAndTheIdentifiers() throws {
        try AppSourceContract.expectFragments(
            [
                "GlassEffectContainer(spacing: 0)",
                ".glassEffectID(",
                ".glassEffectTransition(.matchedGeometry)",
                ".mizarMorphIn",
                ".mizarMorphOut",
                "flexibility: .soft",
                "session.goalChip",
                "session.planChip",
                "session.topRow",
            ],
            in: "DSH-Mizar/Views/Conversation/SessionTopStatusRow.swift",
            describing: "the goal and plan morph",
        )
        try AppSourceContract.expectFragments(
            [
                "SessionGoalPlanChrome",
                "composerStyle == .appleDesign",
            ],
            in: "DSH-Mizar/Views/Conversation/SessionDetailView.swift",
            describing: "the Apple Design overlay",
        )
        try AppSourceContract.expectFragments(
            ["liquidCard(radius: Theme.Radius.lg)"],
            in: "DSH-Mizar/Views/Conversation/SessionGoalPlanCards.swift",
            describing: "the Classic card material",
        )
        try AppSourceContract.expectFragments(
            [
                "ConversationAppleMetrics.nightBubble",
                ".fill.tertiary",
                "Theme.onAccent",
            ],
            in: "DSH-Mizar/Views/Conversation/ConversationRow.swift",
            describing: "the user bubble and its attachment mark",
        )
        try AppSourceContract.expectFragments(
            [
                "ConversationAppleMetrics.bodyLineSpacing",
                "ConversationAppleMetrics.codeRadius",
                ".contentTransition(.symbolEffect(.replace))",
            ],
            in: "DSH-Mizar/Views/Conversation/MarkdownMessage.swift",
            describing: "the magazine body and the code block",
        )
        try AppSourceContract.expectFragments(
            [
                "ConversationAppleMetrics.turnGapExtra",
                "ConversationAppleMetrics.processRail",
                "struct ProcessTrack",
            ],
            in: "DSH-Mizar/Views/Conversation/TurnSection.swift",
            describing: "the turn rhythm and the process rail",
        )
        let summary = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/TurnSummary.swift",
        )
        #expect(!summary.contains(".shimmering("))
        #expect(!summary.contains("contentTransition(.numericText"))
        try AppSourceContract.expectFragments(
            [
                #"Label("The turn ended without a response", systemImage: "exclamationmark.triangle.fill")"#,
                "ConversationAppleMetrics.failureRadius",
                "lineWidth: design.isApple ? 0.5 : 1",
            ],
            in: "DSH-Mizar/Views/Conversation/FailureCard.swift",
            describing: "the failure card",
        )
        try AppSourceContract.expectFragments(
            [
                #""\(prefix).copy""#,
                #""\(prefix).branch""#,
                #""\(prefix).usage""#,
                #""\(prefix).time""#,
                #""\(prefix).toolbar""#,
                "ConversationAppleMetrics.toolbarHeight",
                ".contentTransition(.symbolEffect(.replace))",
            ],
            in: "DSH-Mizar/Views/Conversation/TurnResponseToolbar.swift",
            describing: "the turn footer",
        )
        try AppSourceContract.expectFragments(
            [
                #""turn.\(turn.id).deliverables""#,
                #""turn.\(turn.id).deliverable.\(index)""#,
                "ConversationAppleMetrics.fileRadius",
                "ConversationAppleMetrics.fileGroupRadius",
            ],
            in: "DSH-Mizar/Views/Conversation/DeliveredFilesRow.swift",
            describing: "the deliverable cards",
        )
    }

    @Test(arguments: [ComposerStyle.classic, .appleDesign], [DynamicTypeSize.large, .accessibility5])
    func userBubbleFitsANarrowColumn(_ style: ComposerStyle, _ size: DynamicTypeSize) {
        let item = ConversationItem.message(
            id: "user-1",
            role: .user,
            text: "Ship the parser and keep a long prompt readable at night.",
            at: Date(timeIntervalSince1970: 1_700_000_000),
        )
        for scheme in [ColorScheme.light, .dark] {
            let fitting = extent(
                of: ConversationRow(item: item)
                    .environment(\.composerStyleOverride, style)
                    .environment(\.colorScheme, scheme),
                size: size,
            )
            expectColumn(fitting)
        }
    }

    @Test(arguments: [ComposerStyle.classic, .appleDesign], [DynamicTypeSize.large, .accessibility5])
    func processFoldFitsANarrowColumn(_ style: ComposerStyle, _ size: DynamicTypeSize) {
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
        let folded = extent(
            of: TurnSummary(turn: turn).environment(\.composerStyleOverride, style),
            size: size,
        )
        let unfolded = extent(
            of: ProcessTrack {
                Text("Looked through the parser, then rewrote the two call sites.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .environment(\.composerStyleOverride, style),
            size: size,
        )
        expectColumn(folded)
        expectColumn(unfolded)
    }

    @Test(arguments: [ComposerStyle.classic, .appleDesign], [DynamicTypeSize.large, .accessibility5])
    func failureCardFitsANarrowColumn(_ style: ComposerStyle, _ size: DynamicTypeSize) {
        let fitting = extent(
            of: FailureCard(
                message: "Refactor the parser and run the tests.",
                at: Date(timeIntervalSinceNow: -3600),
            )
            .environment(\.composerStyleOverride, style),
            size: size,
        )
        expectColumn(fitting)
    }

    @Test(arguments: [ComposerStyle.classic, .appleDesign], [DynamicTypeSize.large, .accessibility5])
    func deliveredFilesFitANarrowColumn(_ style: ComposerStyle, _ size: DynamicTypeSize) {
        for count in [1, 2] {
            let fitting = extent(of: files(count: count, style: style), size: size)
            expectColumn(fitting)
        }
    }

    @Test(arguments: [ComposerStyle.classic, .appleDesign], [DynamicTypeSize.large, .accessibility5])
    func magazineBodyFitsANarrowColumn(_ style: ComposerStyle, _ size: DynamicTypeSize) {
        let source = """
        ## Heading

        A paragraph under the heading, long enough to wrap inside a narrow column.

        ```swift
        let answer = 1
        ```
        """
        let fitting = extent(
            of: MarkdownBlocksView(blocks: MarkdownBlocks.parse(source))
                .environment(\.composerStyleOverride, style),
            size: size,
        )
        expectColumn(fitting)
        #expect(fitting.height > 40)
    }

    @Test
    func finishedAnswerUsesNativeSelectableText() throws {
        let answer = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/StreamingAnswerView.swift",
        )
        #expect(answer.contains(".textSelection(.enabled)"))
        #expect(answer.contains("MarkdownMessage("))
        #expect(!answer.contains("Typewriter"))
        #expect(!answer.contains("TypewriterMessage"))

        let selectable = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SelectableTextView.swift",
        )
        #expect(selectable.contains("isSelectable = true"))
        #expect(selectable.contains("isEditable = false"))
        #expect(selectable.contains("isScrollEnabled = false"))
        #expect(selectable.contains("func sizeThatFits"))

        let baseFont = UIFont.preferredFont(forTextStyle: .body)
        let rich = SelectableTextView.buildAttributedString(
            text: "Plain **bold** *italic* `code`",
            markdown: true,
            font: baseFont,
            lineSpacing: ConversationAppleMetrics.bodyLineSpacing,
            secondary: false,
            underlinePreviewLinks: false,
        )
        let ns = rich.string as NSString
        let boldRange = ns.range(of: "bold")
        let italicRange = ns.range(of: "italic")
        let codeRange = ns.range(of: "code")
        #expect(boldRange.location != NSNotFound)
        #expect(italicRange.location != NSNotFound)
        #expect(codeRange.location != NSNotFound)
        let boldFont = rich.attribute(.font, at: boldRange.location, effectiveRange: nil) as? UIFont
        let italicFont = rich.attribute(.font, at: italicRange.location, effectiveRange: nil) as? UIFont
        let codeFont = rich.attribute(.font, at: codeRange.location, effectiveRange: nil) as? UIFont
        #expect(boldFont?.fontDescriptor.symbolicTraits.contains(.traitBold) == true)
        #expect(italicFont?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
        #expect(codeFont?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
    }

    @Test(arguments: [ComposerStyle.classic, .appleDesign], [DynamicTypeSize.large, .accessibility5])
    func goalAndPlanCardsFitANarrowColumn(_ style: ComposerStyle, _ size: DynamicTypeSize) {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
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
        let goalCard = extent(
            of: SessionGoalCard(
                goal: goal,
                now: start,
                notice: nil,
                onEdit: {},
                onPause: {},
                onResume: {},
                onDelete: {},
                onCollapse: collapse,
            )
            .environment(\.composerStyleOverride, style),
            size: size,
        )
        let planCard = extent(
            of: SessionPlanCard(plan: plan, onCollapse: collapse)
                .environment(\.composerStyleOverride, style),
            size: size,
        )
        expectColumn(goalCard)
        expectColumn(planCard)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func goalPlanChromeFitsANarrowColumn(_ size: DynamicTypeSize) {
        let collapsed = extent(of: chrome(open: nil), size: size)
        let expanded = extent(of: chrome(open: .goal), size: size)
        expectColumn(collapsed)
        expectColumn(expanded)
        #expect(expanded.height > collapsed.height)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func processRailFitsANarrowColumn(_ size: DynamicTypeSize) {
        let fitting = extent(
            of: ProcessTrack {
                Text("Looked through the parser, then rewrote the two call sites.")
                    .font(.body)
            }
            .environment(\.composerStyleOverride, .appleDesign),
            size: size,
        )
        expectColumn(fitting)
    }

    @Test
    func turnRailStaysOnTheTrailingEdgeAndScrollViewFillsTheWidth() throws {
        let session = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift")
        #expect(session.contains(".frame(maxWidth: .infinity, maxHeight: .infinity)"))
        let turnIndex = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/TurnIndex.swift")
        #expect(!turnIndex.contains(".frame(width: 280)"))
        #expect(turnIndex.contains("static let railWidth: CGFloat = 44"))
        #expect(turnIndex.contains(".frame(width: Self.railWidth, alignment: .trailing)"))

        let index = TurnIndex()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        index.publish(
            sessionId: "rail-layout",
            title: "Rail",
            turns: (1...4).map { number in
                ConversationTurn(
                    turn: number,
                    prompts: [],
                    steps: [],
                    startedAt: start,
                    endedAt: start.addingTimeInterval(Double(number)),
                    endedReason: "completed",
                    endSeq: number * 10,
                )
            },
        )
        let controller = UIHostingController(
            rootView: TurnRail()
                .environment(index)
                .frame(height: 300),
        )
        controller.safeAreaRegions = []
        let fitting = controller.sizeThatFits(in: CGSize(width: 320, height: 300))
        #expect(fitting.width <= TurnRail.railWidth + 0.5, "rail width \(fitting.width)")
        #expect(fitting.width > 0)
    }

    // MARK: - Fixtures

    private func files(count: Int, style: ComposerStyle) -> some View {
        let deliverables = (0..<count).map { index in
            DeliveredFile(path: "docs/report-\(index).md", detail: "Notes")
        }
        let turn = ConversationTurn(
            turn: 1,
            prompts: [],
            steps: [],
            startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            endedAt: Date(timeIntervalSince1970: 1_700_000_060),
            endedReason: "completed",
            endSeq: 100,
            deliverables: deliverables,
        )
        return DeliveredFilesRow(turn: turn, sessionId: "layout")
            .environment(AppModel(conversations: InMemoryConversationCache()))
            .environment(PreviewCenter())
            .environment(\.composerStyleOverride, style)
    }

    private func chrome(open: SessionTopCard?) -> some View {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let goal = SessionGoal(
            id: "fixture-goal",
            revision: 1,
            objective: "Bind the window to the host session.",
            phase: .paused,
            blockedReason: nil,
            createdAt: start.addingTimeInterval(-2200),
            updatedAt: start,
        )
        let plan = SessionPlan(steps: [
            SessionPlanStep(id: 0, content: "Read the protocol", status: .completed),
            SessionPlanStep(id: 1, content: "Ship the card", status: .inProgress),
        ])
        return SessionGoalPlanChrome(
            goal: goal,
            plan: plan,
            openCard: open,
            onToggle: { _ in },
            onDismiss: {},
        ) {
            Text(goal.objective)
                .padding(16)
        } planCard: {
            Text("Plan")
                .padding(16)
        }
        .environment(\.composerStyleOverride, .appleDesign)
    }

    private func extent(of view: some View, size: DynamicTypeSize) -> CGSize {
        let controller = UIHostingController(rootView:
            view.environment(\.dynamicTypeSize, size)
        )
        controller.traitOverrides.preferredContentSizeCategory = size == .accessibility5
            ? .accessibilityExtraExtraExtraLarge
            : .large
        return controller.sizeThatFits(in: Self.proposed)
    }

    private func expectColumn(_ fitting: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(fitting.width.isFinite && fitting.height.isFinite, sourceLocation: sourceLocation)
        #expect(fitting.width > 0 && fitting.width <= Self.width, sourceLocation: sourceLocation)
        #expect(fitting.height > 0 && fitting.height < Self.proposed.height, sourceLocation: sourceLocation)
    }
}
