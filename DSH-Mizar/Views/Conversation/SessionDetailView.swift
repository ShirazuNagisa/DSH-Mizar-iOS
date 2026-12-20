//
//  SessionDetailView.swift
//  DSH-Mizar
//
//  One session: the conversation, what is waiting on the operator, and
//  somewhere to type.
//

import SwiftUI
import MizarKit

/// A session: what is waiting, what it has cost, and somewhere to type.
///
/// The order is deliberate. Pending requests sit above usage because an agent
/// blocked on a decision is more urgent than a number, and the composer is
/// pinned to the bottom where the keyboard expects it.
/// The turn rows the lazy stack has built, kept off the view's state.
@MainActor
private final class RealizedTurns {
    var ids: Set<String> = []
    var sequences: [String: Int] = [:]
}

/// The page's distance chrome, observed only by the jump button.
@MainActor
@Observable
private final class ScrollChrome {
    var farFromBottom = false
    var unseen = 0
    var distance: CGFloat = 0
}

/// The field's state while it holds a goal's objective: which goal, what was
/// typed before the edit started, and when it started, so the status row can
/// put its cancelling capsule where the moment belongs.
struct GoalEditSession: Equatable {
    let goalId: String
    let backup: String
    let startedAt: Date
}

private struct SessionToolbarTitle: View {
    let sessionId: String
    let title: String
    let turnCount: Int

    @Environment(AppModel.self) private var model

    var body: some View {
        let groups = model.workspaceGroups
        let workspace = groups.first {
            $0.sessions.contains { $0.sessionId == sessionId }
        }?.title

        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .contentTransition(.opacity)
            HStack(spacing: 4) {
                if let workspace {
                    Text(workspace)
                }
                if turnCount > 0 {
                    if workspace != nil { Text(verbatim: "·") }
                    Text("\(turnCount) turns")
                        .contentTransition(.numericText())
                    SessionIndexChevron()
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}

private struct SessionIndexChevron: View {
    @Environment(ShellState.self) private var shell
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isOut: Bool {
        sizeClass == .regular ? shell.indexPinnedVisible : shell.trailingOpen
    }

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 7, weight: .heavy))
            .rotationEffect(.degrees(isOut ? 180 : 0))
            .animation(.mizarBouncy, value: isOut)
    }
}

/// GeometryProxy is not Sendable. The height closure is, and it only reads the proxy.
private struct SessionGeometryProxy: @unchecked Sendable {
    let proxy: GeometryProxy
}

struct SessionDetailView: View {
    let sessionId: String
    /// Internal hosted-test observation seam, nil in production. Delivers the
    /// same state binding the composer's real expand/collapse control changes.
    var onComposerBindingAvailable: ((Binding<Bool>) -> Void)? = nil
    /// Internal read-only hosted-test observation, nil in production; this
    /// callback cannot bypass the placement reveal gate.
    var onPlacementChanged: ((InitialPlacement) -> Void)? = nil
    /// Internal read-only hosted-test geometry, in the conversation coordinate space.
    var onConversationContentBottomChanged: ((CGFloat) -> Void)? = nil
    var onComposerFrameChanged: ((CGRect) -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(TurnIndex.self) private var turnIndex
    @Environment(ShellState.self) private var shell
    @Environment(InterfaceTourCoordinator.self) private var interfaceTour: InterfaceTourCoordinator?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.spreadWindow) private var isSpreadPane
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ComposerStyle.storageKey) private var storedComposerStyle: ComposerStyle = .appleDesign
    @Environment(\.composerStyleOverride) private var composerStyleOverride
    /// Tests inject ``composerStyleOverride``. Production reads the setting.
    private var composerStyle: ComposerStyle { composerStyleOverride ?? storedComposerStyle }
    /// The next reserve write after a live style switch animates. Keystrokes do not.
    @State private var animateComposerReserve = false
    @State private var stats: SessionStatsFrame?
    /// The live stream of the turn this screen is watching.
    ///
    /// One accumulator per screen, not one per row: the blocks outlive a row
    /// scrolling out of the lazy stack, and the same blocks feed the header,
    /// the transcript and the toolbar after the turn settles.
    @State private var stream = TurnStream()
    /// The turn that stream belongs to, once the history has recorded it.
    @State private var streamTurnId: String?
    /// When the turn began on this phone, before the host's `turn/start`.
    @State private var streamStartedAt: Date?
    /// The turn a replay has already been asked for, so a loop that sees the
    /// same running turn every 110 ms does not ask again.
    @State private var replayedTurnId: String?
    /// How many bodies are revealing themselves right now.
    ///
    /// While one is, the page must not chase the bottom: the reveal changes the
    /// content height every frame, and following it is what made a typed answer
    /// breathe up and down.
    @State private var typingBodies = 0
    /// The turn rows the conversation has built. A reference box, not
    /// `@State`, so a realize during a scroll does not invalidate the body.
    @State private var realized = RealizedTurns()
    /// Whether this screen ever saw the stream live.
    ///
    /// A conversation opened after its turn ended can still have the turn's
    /// frames buffered in the connection. Drawing those as a stream would
    /// present old work as if it were happening now; history already has the
    /// answer. Only a stream this screen watched run may take the turn over.
    @State private var streamSawLive = false
    /// Whether bodies may type at all.
    ///
    /// False for anything that came from a replay: that text is history, it has
    /// already been read, and starting a reveal for it on entry is both wrong
    /// and expensive.
    @State private var streamTypingEnabled = false
    /// When the link to the computer was first missed, for the card's grace.
    @State private var disconnectSince: Date?
    /// Whether the cards were already taken down for this outage.
    @State private var endedCardsForDisconnect = false
    /// The session `stats` was read for.
    ///
    /// The shell keys this page per session (`.id(sessionId)`), so the state
    /// belongs to the session it was filled from; this tag is the defence
    /// behind that. The figures are now deliberately never blanked by a read
    /// that fails -- that is what made them vanish on the way into a session --
    /// so without the tag a failed read would leave the *previous* session's
    /// title, model and context on screen instead, which is worse than blank.
    @State private var statsSessionId: String?
    @State private var loading = true
    @State private var showingModelPicker = false
    /// Whether the model drawer is up. Owned here like the other panels: it
    /// covers the whole screen, and the composer it is opened from must not
    /// outlive it.
    @State private var showingModelDrawer = false
    @State private var showingContextDetail = false
    @State private var showingCommands = false
    /// Whether the on-device rewrite's intent window is out. Owned here, like
    /// the other panels: a popover's content is rebuilt while it is up.
    @State private var showingEnhance = false
    /// The rewrite and the microphone, owned by the screen so a task survives
    /// the rebuids a scrolling conversation causes.
    @State private var composerOnDevice = ComposerOnDeviceInput()
    /// The Apple Design composer's morph store. Owned here so the overlay lives
    /// in this session's own view tree and follows the conversation card while
    /// the drawers move.
    @State private var appleBridge = AppleComposerBridge()
    /// The single zoom-transition gallery shared by every picture on this page.
    @State private var mediaGallery = MediaGalleryController()
    @Namespace private var mediaGalleryNamespace
    @State private var showingPermissionPicker = false
    @State private var items: [ConversationItem] = []
    /// The session `items` and `turns` belong to, for the same reason as
    /// ``statsSessionId``: the shell keys this page per session, and the tag
    /// is the defence behind it -- a read that returns nothing must not be
    /// able to throw away what is on screen, and a page from one session must
    /// never be drawn under another's grouping.
    @State private var conversationSessionId: String?
    /// The same conversation grouped into turns, when the host gave turn numbers.
    @State private var turns: [ConversationTurn] = []
    /// The process text relay letters carried for this conversation, by turn.
    ///
    /// Read from the model each time the conversation is loaded, because the
    /// pull that writes it happens at launch for sessions nobody is looking at.
    @State private var stashProcess: [Int: StashedReplay] = [:]

    /// Answers this screen has already started typing (or chosen not to type).
    ///
    /// A lazy row that scrolls out of the stack is destroyed, and the answer it
    /// held would otherwise be a new arrival again when it comes back. One
    /// entry per answer, for the life of the screen.
    @State private var settledAnswerIds: Set<String> = []
    @State private var loadingConversation = true
    /// Whether this appearance has already jumped to the newest message.
    ///
    /// Once per appearance, not once per load: scrolling to the bottom after a
    /// page of *older* messages arrives would undo the scroll that asked for it.
    /// Set by the initial placement (see ``InitialPlacement``) once the first
    /// frame is in position, and read by the composer's corrections as "the
    /// operator has been put at the newest message at least once".
    @State private var didReachBottom = false
    /// What has been typed, held here because the command button writes to it.
    @State private var draft = ""
    /// The write waiting for the typing to pause.
    @State private var draftSaveTask: Task<Void, Never>?
    /// Whether the field has the keyboard. Owned here so a tap on the
    /// conversation can put it away.
    @State private var composerFocused = false
    /// The session whose composer already opened itself, so auto-focus runs
    /// once per session and never steals focus back from the operator.
    @State private var autoFocusedSessionId: String?
    /// Whether the field is sitting on a lone `/`, which offers the palette.
    ///
    /// Reported by the editor rather than derived here: only the field knows
    /// where the caret is, and the hint is about what is being typed, not about
    /// what the draft contains.
    @State private var slashTokenActive = false
    /// A token the palette put down, handed to the field once and cleared.
    @State private var composerInsertion: ComposerInsertion?
    /// Whether the command palette is open.
    @State private var showingSkillPalette = false
    /// The working-tree figures for this session, when the computer has a
    /// repository and the host is new enough to describe it.
    @State private var workspaceGit: WorkspaceGitStatus?
    /// The session and connection ``workspaceGit`` was read for.
    ///
    /// The shell keys the page per session, but the same session id can be
    /// opened on a different computer without the page being rebuilt, so the
    /// connection generation is part of the tag. A reply that no longer matches
    /// is a reply for a page that is not on screen any more.
    @State private var workspaceGitTag: WorkspaceGitTag?
    /// Whether this computer answered `NOT_IMPLEMENTED`; stop asking until the
    /// next connection rather than every fifteen seconds.
    @State private var workspaceGitUnsupported = false
    // MARK: Apple Design top status dock

    @State private var topDockPresentation: SessionTopDockPresentation = .collapsed
    @State private var workspaceGitDetail: WorkspaceGitDetail?
    @State private var workspaceGitDetailLoading = false
    @State private var workspaceGitDetailError: String?
    @State private var selectedGitDiffEntry: WorkspaceGitFileEntry?
    @State private var selectedGitDiff: WorkspaceGitFileDiff?
    @State private var selectedGitDiffLoading = false
    @State private var selectedGitDiffError: String?
    @State private var showingGitPaywall = false
    @State private var appleAttachmentError: String?
    @State private var clearAttachmentErrorTrigger = 0
    @State private var seenInteractionIDs: Set<String> = []
    @State private var topDockDismissTask: Task<Void, Never>?
    /// When the Git capsule first appeared, so the status row can order the
    /// items by the moment they arrived rather than by their kind.
    @State private var gitAppearedAt: Date?
    /// The same, for the palette's door.
    @State private var hintAppearedAt: Date?
    /// The 1.7-second receipt that follows an answered question.
    @State private var answerReceipt: ComposerReceipt?
    /// Whether the palette was opened from a lone `/`, which the pick replaces.
    @State private var paletteReplacesSlash = false
    /// How tall the floating composer is, measured rather than guessed, so the
    /// scroll content reserves exactly the room it covers.
    @State private var composerHeight: CGFloat = 130
    /// The last resting reservation, not the screen-height expanded composer.
    /// Until measured, reuse the existing initial composer height.
    @State private var composerReservedHeight: CGFloat?
    @State private var collapsedComposerHeight: CGFloat?
    /// Dock and stack overhead, measured against the shell in one layout pass.
    @State private var collapsedComposerExtra: CGFloat?
    /// Whether a load of this screen is already running.
    @State private var reloading = false
    /// Whether something asked for a load while one was running.
    @State private var reloadWanted = false
    /// Whether a reload the operator asked for by hand is in flight.
    ///
    /// `reloading` cannot answer this: it is true for the load the screen makes
    /// on appearance too, so a toolbar button driven by it would show a spinner
    /// at the moment the screen opens -- reporting a refresh nobody asked for.
    /// This is the narrower claim: someone tapped the control and it has not
    /// answered yet.
    @State private var refreshing = false
    /// Whether the "cannot reach the desktop" note is out.
    @State private var showingUnreachable = false
    /// Where the conversation is on its way to its first position.
    ///
    /// The page used to reveal the conversation at whatever offset a new
    /// `ScrollView` starts at -- the top -- and move it to the newest message
    /// once the load had finished, which is why a session with a cached
    /// history opened showing its oldest turns and jumped a moment later. The
    /// placement is now a precondition of display: the message area stays
    /// gated until the geometry says the newest turn is in view. See
    /// ``InitialPlacement``.
    @State private var placement: InitialPlacement = .waitingForContent
    /// Which round of placement is running, as part of the placement task's
    /// identity. Bumped when a conversation is committed to a page that has
    /// not been placed yet -- including one whose first read failed, so a
    /// late answer still gets its first frame at the bottom.
    @State private var placementRound = 0
    /// One deferred reveal per placement. The page is already at the bottom as
    /// far as the first geometry tick can tell; the rows that make its real
    /// height have not been built yet. Revealing then is what showed a page
    /// that corrected itself under the operator. The cover stays until a final
    /// aim has run against the settled rows.
    @State private var revealScheduled = false
    @State private var revealRequest = 0
    /// Whether the operator has taken the page since it opened. A fresh page
    /// that lands under a reader must not yank them; a fresh page that lands
    /// during entry (the host replacing the cached copy) must be placed.
    @State private var userHasScrolled = false
    /// A lazy page that reported no visible turn after landing is rebuilt
    /// eagerly for this session; the measure is a hint, the eager rebuild is
    /// the guarantee.
    @State private var forceEager = false
    /// The signed distance from the newest message: positive when it is still
    /// below the viewport, negative when the page sits past the end of the
    /// content. The placement's acceptance test, because a page parked *under*
    /// the content is the one failure a clamped distance reads as "at the
    /// bottom" -- and it is the shape the black conversation used to open in.
    /// The scroll geometry the placement and `seekBottom` consult, kept in a
    /// reference box on purpose: the scroll callback runs several times a
    /// frame, and writing this into `@State` invalidated the whole screen on
    /// every tick. The box is read where the latest value is needed and never
    /// observed by the body.
    @State private var placementGeometry = PlacementGeometryBox()

    private final class PlacementGeometryBox {
        var value: ConversationPlacementGeometry?
    }
    /// Bumped when something was just sent, to move the view to it.
    @State private var newMessageArrived = 0
    /// Messages sent and not yet read back from the host.
    @State private var outgoing: [OutgoingMessage] = []
    /// The text of the last send, on its way from the field to the conversation.
    @State private var flight: Flight?
    /// Apple Design's in-place morph, mutually exclusive with ``flight``.
    @State private var appleFlight: AppleMorphFlight?
    /// Where the optimistic Apple Design turn laid out, read once per flight.
    @State private var appleFlightFrames = AppleMorphFrames()
    /// A failed Apple Design send returning to the capsule.
    @State private var restoredDraftsRequest: RestoredComposerDraft?
    /// Whether the operator has scrolled well away from the newest message.
    @State private var chrome = ScrollChrome()
    /// Messages that arrived below while the operator was reading further up.
    /// How many pieces of this screen are reading the conversation right now.
    ///
    /// The single-flight lock, and it has to be one lock rather than a flag per
    /// caller: `reload()` and the poll after a send are two loops that both want
    /// the same read, and "is it busy" tested by each of them in turn is a
    /// question two of them can answer "no" to before either starts. Whoever
    /// increments first owns the socket; everyone else waits for zero.
    @State private var conversationLoads = 0
    /// The turn the conversation has been reduced to, for the length of a long
    /// jump. See ``jump(to:proxy:)``.
    @State private var stagedTurn: String?
    /// Whether the composer is opened out into its tall, focused-input form.
    /// Owned here because the overlay's layout -- the dock, the jump button,
    /// the room the conversation reserves -- all answer to it.
    @State private var composerExpanded = false
    /// The session's goal and plan. The backend arrives in a later batch; the
    /// cards are built against this store now.
    @State private var goalPlan = SessionGoalPlanStore()
    /// Which top card is open, if any. One at a time, like the composer's
    /// surfaces.
    @State private var openTopCard: SessionTopCard?
    /// What the goal's last action had to say, while the card is open.
    @State private var goalNotice: String?
    /// The field's state while it holds a goal's objective.
    @State private var goalEdit: GoalEditSession?
    /// How far the newest message is below what is on screen, and how tall the
    /// viewport is. Tracked continuously so the way-back button can tell a
    /// nudge from a journey -- a long way back takes the same travelling
    /// transition a long turn jump takes, not an animated scroll across rows
    /// nobody asked to see.
    @State private var scrollViewportHeight: CGFloat = 0
    /// Whether a finger has the conversation, or let go of it and it is still
    /// coasting or bouncing. Every correction below stands down while it does:
    /// an instant scroll in the middle of a bounce is the page jumping out
    /// from under the thumb instead of springing back.
    @State private var userScrolling = false
    /// Which bottom seek is current, so a later one takes over from an
    /// earlier one instead of the two of them aiming in turns.
    @State private var bottomSeek = 0
    /// Whether the composer's expand or collapse animation is still playing.
    /// While it is, the bottom anchor and the composer-height correction are
    /// suspended -- see `defaultScrollAnchor` below.
    @State private var composerAnimating = false
    /// How far the page is faded out while a long jump plays, and how far it has
    /// been shifted on its way there.
    ///
    /// These two *are* the animation of a jump. A jump across forty turns is
    /// thousands of points of travel, and animating that makes the phone build
    /// and throw away every row along the way -- work spent on frames nobody
    /// asked to see. So the scroll itself is instantaneous and invisible, and
    /// what the eye is given instead is the page leaving in the direction of the
    /// turn and arriving from the other side.
    @State private var jumpFade: Double = 1
    @State private var jumpShift: CGFloat = 0
    /// Whether a jump is playing, so the conversation stops taking taps.
    @State private var jumping = false
    /// Which jump is current, so a second one tapped while the first is still
    /// playing takes over instead of the two of them taking turns.
    @State private var jumpGeneration = 0

    /// The figures for the session on screen, or nothing.
    ///
    /// The shell keys this page per session (`.id(sessionId)`), so the state
    /// belongs to the session it was filled from; the tag is the belt to that
    /// braces. A read that returns nothing must not be able to draw another
    /// session's model name, and a session that has not answered yet shows
    /// nothing rather than somebody else's.
    private var shownStats: SessionStatsFrame? {
        statsSessionId == sessionId ? stats : nil
    }

    /// The conversation for the session on screen, or nothing. See ``shownStats``.
    private var shownItems: [ConversationItem] {
        conversationSessionId == sessionId ? items : []
    }

    /// What the page is drawing right now, as one comparable value.
    ///
    /// Frozen before a local correction's cache read and compared after it: a
    /// stream or network answer that landed while the read was in flight makes
    /// this differ, and the local correction is dropped instead of overwriting
    /// the newer view.
    private var conversationSnapshot: ConversationSnapshot {
        ConversationSnapshot(
            sessionId: sessionId,
            conversationSessionId: conversationSessionId,
            items: items,
            turns: turns,
            stats: stats,
            statsSessionId: statsSessionId,
            stream: stream,
            streamTurnId: streamTurnId,
            streamStartedAt: streamStartedAt,
        )
    }

    /// The same, grouped into turns.
    private var shownTurns: [ConversationTurn] {
        conversationSessionId == sessionId ? turns : []
    }

    /// Historical turns keep their rendered history but cannot branch remotely.
    private var displayedTurns: [ConversationTurn] {
        guard isHistoricalSession else { return shownTurns }
        return shownTurns.map(\.readOnlyHistoricalCopy)
    }

    /// Whether this page came from the sidebar's cached, historical section.
    ///
    /// Historical pages are reading surfaces. The model rejects writes for
    /// these rows; this view keeps from asking for live history or usage in the
    /// first place and draws only what its cache already holds.
    private var isHistoricalSession: Bool {
        model.isHistoricalSession(sessionId)
    }

    /// A number that moves whenever the live stream gains text, a block or its
    /// ending. The scroll view watches it the way it watches a new turn.
    private var streamRevision: Int {
        stream.blocks.reduce(stream.finished ? 1 : 0) { $0 + $1.text.count + 1 }
    }

    /// What changes when something arrives at the end of the conversation --
    /// a new turn, or an answer in the last one -- and not when an older page
    /// arrives at the top.
    private var newestContent: NewestContent {
        NewestContent(
            turn: shownTurns.last?.id,
            steps: shownTurns.last?.steps.count ?? 0,
            item: shownItems.last?.id,
        )
    }

    /// How close to the newest message counts as reading it, for keeping the
    /// page there as the content under it changes.
    static let pinnedDistance: CGFloat = 40

    /// The coordinate space the send's flight is measured in.
    static let space = "session.detail"
    /// The very end of the page, below the room left for the composer.
    static let endAnchor = "session.end"

    /// How often the working tree is re-read while the page is up.
    ///
    /// Slow on purpose: this is a line of figures above the field, not a
    /// running clock, and every read is a round trip to a computer that may be
    /// on the other side of a relay.
    static let workspaceGitInterval: Duration = .seconds(15)
    /// How long "Answer sent" stays in the status row.
    static let answerReceiptDuration: Duration = .milliseconds(1700)

    /// Whether the message area may be shown and touched: the initial
    /// placement has settled, or there was nothing to settle.
    ///
    /// The gate is the message area alone -- the title, the composer, the
    /// sidebar and the refresh entry answer as usual while a page is being
    /// placed. Freezing the whole app to hide a first-frame flicker would be
    /// a worse trade than the flicker.
    private var placementRevealed: Bool {
        placement.isRevealed
    }

    /// The goal and plan on screen, if the store has any for this session.
    private var topGoal: SessionGoal? { goalPlan.goal(for: sessionId) }
    private var topPlan: SessionPlan? { goalPlan.plan(for: sessionId) }

    /// Whether the goal and plan row belongs on this page at all.
    private var topRowVisible: Bool {
        if composerStyle == .appleDesign {
            return !isHistoricalSession && !composerExpanded
                && (!topDockVisibleKinds.isEmpty || appleTransientNotice != nil)
        }
        return SessionGoalPlanAvailability.isDesktopAgent(
            sessionId: sessionId,
            isLocalAgent: model.isLocalAgentMode,
            hasDesktop: model.host?.desktop != nil,
            engineScope: model.engineScope,
        ) && !isHistoricalSession && !composerExpanded && (topGoal != nil || topPlan != nil)
    }

    // MARK: - Apple Design top status dock state

    /// The working-tree summary once it has been read for this page.
    private var topDockWorkspaceGit: WorkspaceGitStatus? {
        guard workspaceGitTag?.sessionId == sessionId else { return nil }
        return workspaceGit
    }

    private var sessionPendingApprovals: [PendingApproval] {
        guard let pending = model.pending else { return [] }
        guard let selected = model.selectedSessionId else { return pending.approvals }
        return pending.approvals.filter { $0.sessionId == selected }
    }

    private var sessionPendingQuestions: [PendingQuestion] {
        guard let pending = model.pending else { return [] }
        guard let selected = model.selectedSessionId else { return pending.questions }
        return pending.questions.filter { $0.sessionId == selected }
    }

    private var sessionPendingInteractionIDs: [String] {
        sessionPendingApprovals.map { "a." + $0.id }
            + sessionPendingQuestions.map { "q." + $0.id }
    }

    private var topDockInteractionSymbol: String {
        sessionPendingApprovals.isEmpty ? "questionmark.bubble.fill" : "hand.raised.fill"
    }

    private var topDockVisibleKinds: [SessionTopOrbKind] {
        guard composerStyle == .appleDesign else { return [] }
        var kinds: [SessionTopOrbKind] = []
        if !sessionPendingInteractionIDs.isEmpty { kinds.append(.interactions) }
        if topGoal != nil || goalEdit != nil { kinds.append(.goal) }
        if topPlan != nil { kinds.append(.plan) }
        if topDockWorkspaceGit != nil { kinds.append(.git) }
        return kinds
    }

    private var appleTransientNotice: SessionTopTransientNotice? {
        guard composerStyle == .appleDesign else { return nil }
        if let appleAttachmentError, !appleAttachmentError.isEmpty {
            return .attachmentError(appleAttachmentError)
        }
        if composerOnDevice.isEnhancingSlow {
            return .enhancingSlow(onCancel: { composerOnDevice.cancelEnhancement() })
        }
        if let notice = composerOnDevice.notice {
            return .onDeviceNotice(notice)
        }
        if let answerReceipt {
            return .receipt(answerReceipt)
        }
        return nil
    }

    private var topDockMaxCardHeight: CGFloat {
        max(220, min(460, scrollViewportHeight * 0.55))
    }

    private var topDockMaxGitCardHeight: CGFloat {
        let available = scrollViewportHeight > 0 ? scrollViewportHeight - 18 : 640
        return max(320, available)
    }

    @ViewBuilder
    private var topDockOverlayContent: some View {
        if composerStyle == .appleDesign {
            SessionGoalPlanChrome(
                goal: topGoal,
                plan: topPlan,
                openCard: openTopCard,
                onToggle: { toggleTopCard($0) },
                onDismiss: { dismissTopDock() },
                topDockPresentation: topDockPresentation,
                workspaceGit: topDockWorkspaceGit,
                workspaceGitDetail: workspaceGitDetail,
                workspaceGitDetailLoading: workspaceGitDetailLoading,
                workspaceGitDetailError: workspaceGitDetailError,
                workspaceGitUnlocked: model.workspaceGitDetailUnlocked,
                interactionsCount: sessionPendingInteractionIDs.count,
                interactionsSymbol: topDockInteractionSymbol,
                isEditingGoal: goalEdit != nil,
                transientNotice: appleTransientNotice,
                topDockMaxCardHeight: topDockMaxCardHeight,
                topDockMaxGitCardHeight: topDockMaxGitCardHeight,
                onTapOrb: { kind in tapTopOrb(kind) },
                onCancelGoalEdit: { cancelGoalEdit() },
                onDismissTransient: { dismissTopTransient() },
                onRefreshGit: { loadWorkspaceGitDetail(force: true) },
                onSelectGitFile: { entry in selectGitEntry(entry) },
                onCopyGitPath: { path in copyGitPath(path) },
                onAskAboutGitFile: { path in askAboutGitFile(path) },
                onOpenGitPaywall: { showingGitPaywall = true },
                onInteractionsExpand: { composerFocused = false },
                onQuestionAnswered: { text in showAnswerReceipt(text) },
                onApprovalReceipt: { note in showTopReceipt(note) },
            ) {
                if let goal = topGoal {
                    goalCard(goal)
                }
            } planCard: {
                if let plan = topPlan {
                    SessionPlanCard(plan: plan, onCollapse: { dismissTopDock() })
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 16)
        } else {
            VStack(spacing: 8) {
                SessionTopStatusRow(
                    goal: topGoal,
                    plan: topPlan,
                    openCard: openTopCard,
                    onToggle: { toggleTopCard($0) },
                )
                if let openTopCard {
                    topCard(openTopCard)
                        .padding(.horizontal, 16)
                        .transition(.rise(distance: -8, blur: 6))
                }
            }
            .padding(.top, 6)
            .animation(Motion.pick(.mizarSmooth), value: openTopCard)
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            // The gated scroll view and the furniture are two views on
            // purpose. The gate quiets the message area with
            // `allowsHitTesting`, and a modifier applied *before* an overlay
            // covers the overlay with it -- the composer would stop answering
            // while a page is being placed, which is the one thing the gate
            // must not do.
            conversationScroll(proxy: proxy)
                .task(id: PlacementKey(sessionId: sessionId, round: placementRound)) {
                    await placeInitially(proxy: proxy)
                }
                // The composer floats over the conversation instead of sitting under
                // it. A bar in its own row clips the message behind it at a hard
                // edge; floating, the content runs underneath and reads through the
                // glass.
                .overlay(alignment: .bottom) {
                    bottomStack(proxy: proxy)
                }
                .task(id: sessionId) { await watchStream() }
                // The working tree changes on the computer, not here, so this
                // is a read rather than an event: once when the page appears and
                // then slowly, only while the screen is in front of the
                // operator and the socket is up. The key carries every one of
                // those facts so a change cancels a sleeping tick instead of
                // leaving it to wake up against a page that is gone.
                .task(id: WorkspaceGitWatch(
                    sessionId: sessionId,
                    epoch: model.connectionGeneration,
                    active: scenePhase == .active,
                    connected: model.isConnected,
                    local: model.isLocalAgentMode,
                    historical: isHistoricalSession,
                )) {
                    await watchWorkspaceGit()
                }
                // On an iPad with the index column put away, the turns stay at the
                // edge as a rail to scrub.
                .overlay(alignment: .trailing) {
                    // On a spread the shell draws the rail instead: it sits on
                    // the pane's edge, which only the shell knows, and it must
                    // be drawn whether or not the hosting controller's window
                    // happens to report a regular width.
                    if sizeClass == .regular, !shell.indexPinnedVisible, !isSpreadPane {
                        TurnRail()
                            .padding(.vertical, 90)
                            .padding(.bottom, composerHeight)
                            .padding(.trailing, 6)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(.mizarSmooth, value: shell.indexPinnedVisible)
                .overlay(alignment: .topLeading) {
                    if composerStyle == .appleDesign, let appleFlight {
                        AppleMorphFlightOverlay(flight: appleFlight)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    } else if composerStyle == .classic, let flight {
                        FlightGhost(flight: flight)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                // The session's goal and plan, and the card one of them opens.
                // It is the page's own chrome rather than a modal: it rides
                // under the model drawer like the rest.
                .overlay {
                    ZStack(alignment: .top) {
                        if composerStyle == .appleDesign {
                            AppleComposerOverlay(bridge: appleBridge)
                                .zIndex(appleBridge.openCard != nil ? 20 : 10)
                        }
                        if topRowVisible {
                            topDockOverlayContent
                                .zIndex(topDockPresentation.isExpanded ? 20 : 10)
                        }
                    }
                }
                // The model drawer sits above the conversation and the composer
                // but below the held message's menu: the dim has to cover both
                // surfaces it is choosing between.
                .overlay(alignment: .bottom) {
                    if showingModelDrawer {
                        ZStack(alignment: .bottom) {
                            Theme.scrim
                                .ignoresSafeArea()
                                .onTapGesture { withMizarAnimation(.mizarSmooth) { showingModelDrawer = false } }
                                .transition(.opacity)
                            ModelDrawer(
                                sessionId: sessionId,
                                stats: shownStats,
                                onClose: { withMizarAnimation(.mizarSmooth) { showingModelDrawer = false } },
                            )
                            .transition(.modelDrawer)
                        }
                    }
                }
                // A held user bubble opens the system's own context menu, which
                // draws in its own window above everything here. The only part
                // this screen still owns is the receipt after a copy.
                .environment(\.messageActions, MessageActions(
                    didCopy: {
                        showAnswerReceipt(String(localized: "Copied"))
                    },
                ))
        }
        .coordinateSpace(.named(Self.space))
        // The gallery's source cards live in the session's coordinate space,
        // including inside the composer's nested hosting controller. Recording
        // this container's global origin lets a global frame be converted back
        // exactly.
        .onGeometryChange(for: CGPoint.self) { proxy in
            proxy.frame(in: .global).origin
        } action: { origin in
            ComposerGeometry.shared.sessionOriginInGlobal = origin
        }
        .environment(\.mediaGalleryController, mediaGallery)
        .environment(\.mediaGalleryNamespace, mediaGalleryNamespace)
        .fullScreenCover(item: Binding(
            get: { mediaGallery.active },
            set: { value in
                if let value {
                    mediaGallery.active = value
                } else {
                    mediaGallery.dismiss()
                }
            },
        )) { presentation in
            MediaGalleryLightbox(
                presentation: presentation,
                namespace: mediaGalleryNamespace,
                onDismiss: { mediaGallery.dismiss() },
            )
        }
        .onChange(of: shell.isDragging || shell.isSettling || shell.settled != nil) { _, drawerActive in
            guard drawerActive else { return }
            if composerFocused {
                composerFocused = false
            }
            withMizarAnimation(.mizarMorphOut) {
                appleBridge.onDismiss()
            }
        }
        .onAppear { onComposerBindingAvailable?($composerExpanded) }
        .onChange(of: placement, initial: true) { _, value in onPlacementChanged?(value) }
        .navigationTitle(shownStats?.title ?? String(localized: "Session"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // A subtitle with the workspace, under the session's own title.
            // The session's title, with its workspace and how many turns it
            // has under it -- and a button: the turn index comes out of it, the
            // way a document's outline comes out of its name.
            ToolbarItem(placement: .principal) {
                Button {
                    shell.toggleTrailing(compact: sizeClass != .regular)
                } label: {
                    SessionToolbarTitle(
                        sessionId: sessionId,
                        title: shownStats?.title ?? String(localized: "Session"),
                        turnCount: shownTurns.count,
                    )
                    .padding(.horizontal, 10)
                    .contentShape(.rect)
                }
                .buttonStyle(.pressable(scale: 0.96))
                .animation(.mizarSmooth, value: shownStats?.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(String(format: String(localized: "Turns, %lld"), shownTurns.count)))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("session.turnIndex")
                .interfaceTourAnchor(.sessionTitle)
            }
            if !isHistoricalSession {
                ToolbarItem(placement: .topBarTrailing) {
                    // A session that has gone quiet is the reason this screen is
                    // open at all; pulling the conversation down is invisible, and
                    // the composer sits on top of it.
                    Button {
                        // Nothing to read without a socket: the note comes out of
                        // the button instead of a glyph that would only turn.
                        guard model.isConnected else {
                            showingUnreachable = true
                            return
                        }
                        Task {
                            refreshing = true
                            await reload(refreshDirectory: true)
                            // The manual refresh is also the way to re-read the
                            // palette's skills: the host's skill list changes when
                            // the operator adds one on the computer, and the
                            // palette's own onAppear throttle would otherwise hold
                            // that change back for twenty seconds.
                            await model.syncAgentSkills(force: true)
                            refreshing = false
                        }
                    } label: {
                        // The same glyph the sidebar's refresh wears: a ring while
                        // the read is on the socket, a check when it lands, the
                        // arrow between. There is no window here to reopen -- a
                        // reload of one conversation is over in a round trip -- so
                        // the control is only ever the three states.
                        RefreshGlyph.live(running: refreshing, fraction: nil, size: 16)
                    }
                    .disabled(refreshing)
                    .accessibilityLabel(Text("Refresh"))
                    .accessibilityIdentifier("session.refresh")
                    .mizarPopover(isPresented: $showingUnreachable, arrowEdge: .top) {
                        RefreshUnreachableNote()
                    }
                }
            }
        }
        .onAppear {
            // `onDisappear` withdraws the index. On return, restore the index
            // from the turns this screen still has even before the reload
            // below lands; `show(turns:)` is the update for later reads.
            if turnIndex.sessionId != sessionId {
                turnIndex.publish(sessionId: sessionId, title: shownStats?.title, turns: shownTurns)
            }
        }
        .task(id: sessionId) {
            // A different session is a different conversation, and the typewriter
            // state belongs to the one that was on screen.
            settledAnswerIds = []
            userHasScrolled = false
            forceEager = false
            // And a different stream: the turn this screen watched in the last
            // session is history now, drawn by its own row.
            stream = TurnStream()
            streamTurnId = nil
            streamStartedAt = nil
            replayedTurnId = nil
            streamTypingEnabled = false
            streamSawLive = false
            realized = RealizedTurns()
            stashProcess = [:]
            // What was typed here last time and never sent. Read before the
            // first frame the field draws, so the paragraph is simply there
            // rather than appearing a moment after the screen does.
            draft = DraftStore.text(for: sessionId)
            // Auto-focus, when the operator asked for it, once per live
            // session. A historical page has no sendable composer, and the
            // switch repairs itself from the settings screen.
            if !isHistoricalSession,
               model.settings.values.autoFocusComposerOnOpen,
               autoFocusedSessionId != sessionId,
               shell.settled == nil,
               !shell.isDragging,
               !shell.isSettling {
                autoFocusedSessionId = sessionId
                composerFocused = true
            }
            // A session just started from the home screen arrives with its first
            // prompt already sent: put it where it will land, and watch for the
            // host to record it, exactly as for a send from this screen.
            if let first = model.pendingFirstPrompt.removeValue(forKey: sessionId) {
                outgoing.append(OutgoingMessage(text: first, landed: true))
                Task { await refreshAfterSend(first) }
            }
            // Once per appearance. Coming back to a session should land at its
            // newest message again; a pull-to-refresh should not.
            didReachBottom = false
            await reload()
            #if DEBUG
            goalPlan.installFixtureIfRequested(sessionId: sessionId)
            #endif
        }
        .onDisappear {
            // A rewrite or a recording does not outlive the screen that asked
            // for it, and neither result is written under a conversation that
            // is no longer on screen.
            composerOnDevice.cancelAll()
            // The turns leave with the screen: this drops only the page's
            // evidence, which stops a poll that was up for a conversation nobody
            // is looking at any more.
            model.noteConversationTurns([], for: sessionId)
            turnIndex.withdraw(sessionId: sessionId)
            // The last keystrokes, written now rather than by the debounce that
            // this screen is about to take with it.
            draftSaveTask?.cancel()
            DraftStore.save(draft, for: sessionId)
        }
        .onChange(of: draft) { _, _ in
            scheduleDraftSave()
        }
        // A page being moved is no longer a conversation at rest: a card is
        // about the conversation above it, and the notice goes with the move.
        .onChange(of: userScrolling) { _, scrolling in
            guard scrolling else { return }
            goalNotice = nil
            openTopCard = nil
            if composerStyle == .appleDesign {
                let editingGoal = goalEdit != nil && topDockPresentation == .peek(.goal)
                if !editingGoal, topDockPresentation != .collapsed {
                    setTopDockPresentation(.collapsed)
                }
            }
        }
        .onChange(of: sessionId) { _, _ in
            // A panel outlived the conversation it was opened on: the strip
            // and the drawer are about the session that was on screen, and
            // neither belongs to the next one.
            showingModelPicker = false
            showingModelDrawer = false
            openTopCard = nil
            goalEdit = nil
            topDockDismissTask?.cancel()
            setTopDockPresentation(.collapsed, animated: false)
            workspaceGitDetail = nil
            workspaceGitDetailLoading = false
            workspaceGitDetailError = nil
            selectedGitDiffEntry = nil
            selectedGitDiff = nil
            selectedGitDiffLoading = false
            selectedGitDiffError = nil
            seenInteractionIDs = []
        }
        .onChange(of: model.connectionGeneration) { _, _ in
            workspaceGitDetail = nil
            workspaceGitDetailLoading = false
            workspaceGitDetailError = nil
            selectedGitDiffEntry = nil
            selectedGitDiff = nil
            selectedGitDiffLoading = false
            selectedGitDiffError = nil
        }
        .onChange(of: topDockPresentation) { _, presentation in
            guard composerStyle == .appleDesign else { return }
            if presentation.isExpanded {
                appleBridge.onDismiss()
            }
            if presentation == .expanded(.git) {
                loadWorkspaceGitDetail(force: true)
            }
        }
        .onChange(of: sessionPendingInteractionIDs, initial: true) { _, ids in
            guard composerStyle == .appleDesign else { return }
            let newIDs = Set(ids)
            let arrived = newIDs.subtracting(seenInteractionIDs)
            let departed = seenInteractionIDs.subtracting(newIDs)
            seenInteractionIDs = newIDs
            if !arrived.isEmpty {
                setTopDockPresentation(
                    SessionTopDockReducer.onInteractionsArrived(
                        current: topDockPresentation,
                        composerFocused: composerFocused,
                    ),
                )
            } else if !departed.isEmpty {
                setTopDockPresentation(
                    SessionTopDockReducer.reconcile(
                        current: topDockPresentation,
                        visibleKinds: topDockVisibleKinds,
                    ),
                )
            }
        }
        .onChange(of: topDockVisibleKinds) { _, kinds in
            guard composerStyle == .appleDesign else { return }
            setTopDockPresentation(
                SessionTopDockReducer.reconcile(
                    current: topDockPresentation,
                    visibleKinds: kinds,
                ),
            )
        }
        .onChange(of: composerFocused) { _, focused in
            guard composerStyle == .appleDesign else { return }
            setTopDockPresentation(
                SessionTopDockReducer.onComposerFocusChanged(
                    focused: focused,
                    current: topDockPresentation,
                    hasInteractions: !sessionPendingInteractionIDs.isEmpty,
                ),
            )
            if focused, topDockPresentation == .expanded(.interactions) {
                setTopDockPresentation(.peek(.interactions))
            }
        }
        .onChange(of: goalEdit) { _, edit in
            guard composerStyle == .appleDesign else { return }
            if edit != nil {
                setTopDockPresentation(.peek(.goal))
            } else {
                setTopDockPresentation(
                    SessionTopDockReducer.reconcile(
                        current: topDockPresentation,
                        visibleKinds: topDockVisibleKinds,
                    ),
                )
            }
        }
        .onChange(of: appleBridge.openCard) { _, card in
            guard composerStyle == .appleDesign, card != nil else { return }
            if goalEdit == nil {
                setTopDockPresentation(.collapsed)
            }
        }
        .onChange(of: composerExpanded) { _, expanded in
            if expanded, composerStyle == .appleDesign {
                setTopDockPresentation(.collapsed)
            }
        }
        .onChange(of: isHistoricalSession, initial: true) { _, historical in
            guard historical else { return }
            showingModelPicker = false
            showingModelDrawer = false
            showingCommands = false
            showingEnhance = false
            showingPermissionPicker = false
            showingSkillPalette = false
            showingUnreachable = false
            composerFocused = false
            composerExpanded = false
            openTopCard = nil
            goalEdit = nil
            setTopDockPresentation(.collapsed, animated: false)
        }
        .onChange(of: shownStats?.title) { _, title in
            turnIndex.publish(sessionId: sessionId, title: title, turns: shownTurns)
        }
        .onChange(of: model.contentRevisionCompletion(for: sessionId)) { previous, completion in
            // A corrected body is durable in this phone's cache. The page
            // reads its own copy rather than asking the host: one local read,
            // and only when the proof actually changed. The snapshot freezes
            // what the page was showing when the proof arrived, so a live or
            // network answer that lands before the read finishes wins.
            guard let completion, completion != previous else { return }
            let started = conversationSnapshot
            Task { await applyCompletedContentRevision(completion, since: started) }
        }
        .onChange(of: model.runningPollTicks) { _, _ in
            guard !isHistoricalSession else { return }
            // The model's poll found a new session list; the turn rows live here,
            // so the cache is re-read for the running row to become the finished
            // one without a tap.
            Task { await refreshConversationForRunningPoll() }
        }
        .onChange(of: model.runningPollIsActive) { _, active in
            guard !isHistoricalSession, !active else { return }
            // The poll sleeps before its first tick. A turn that finishes
            // inside that gap used to leave the page on the empty read it
            // took when the session opened.
            Task { await refreshConversationForRunningPoll() }
        }
        .onChange(of: model.deliveredPrompts[sessionId]) { _, delivered in
            // A message that was held for the end of a turn has gone. Draw it
            // the way a send from the field is drawn, and follow it down: the
            // bar disappeared when it left, so without this the operator's own
            // words would be missing until the next read landed.
            //
            // Taken, not merely read: one screen draws one delivery. See
            // ``AppModel/acknowledgeDeliveredPrompt(_:)``.
            guard !isHistoricalSession, let delivered else { return }
            model.acknowledgeDeliveredPrompt(delivered)
            if composerStyle == .appleDesign {
                launchApple(AppleSendLaunchPayload(
                    id: UUID(),
                    text: delivered.text,
                    rawUserText: delivered.text,
                    drafts: [],
                    fromCapsule: ComposerGeometry.shared.capsule,
                    fromField: ComposerGeometry.shared.field,
                    fromAttachmentFrames: [:],
                ))
            } else {
                launch(delivered.text)
            }
            Task { await refreshAfterSend(delivered.text) }
        }
        // A durable send becomes visible as a turn receipt only after the
        // computer's completed operation names the turn. Consuming here makes
        // the proof one-shot, including when the screen appears after the pump
        // already received it.
        .onChange(of: model.provenTurnReceipts, initial: true) { _, receipts in
            guard !isHistoricalSession else { return }
            for operationID in receipts.keys {
                guard model.queuedComposerOperations.contains(where: {
                    $0.id == operationID
                        && $0.scope.sessionId == sessionId
                }), let turnID = model.consumeProvenTurnReceipt(for: operationID),
                      let receipt = ConfirmedComposerTurnReceipt(
                          operationID: operationID,
                          turnID: turnID,
                      ) else {
                    continue
                }
                showAnswerReceipt(receipt.receipt.text)
                // The receipt names the turn. It does not carry the reply.
                // Read the page now: the running poll may already have stopped.
                Task { await refreshConversationForRunningPoll() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else {
                // Nothing on-device keeps running once the operator has left:
                // a rewrite nobody is waiting for and a microphone still
                // listening are both stopped, and neither is written.
                composerOnDevice.cancelAll()
                return
            }
            guard !isHistoricalSession else { return }
            // Ask again when the operator comes back: suspending cancels whatever
            // was in flight, and this screen had no way to notice.
            guard !reloading else { return }
            Task { await reload() }
        }
        .onChange(of: showingPermissionPicker) { _, showing in
            guard !isHistoricalSession else { return }
            // The window closes on a switch the host took and on one it refused
            // alike, and after either the bar should be drawn from the newest
            // frame the app has rather than from the one read before the window
            // opened. A refusal keeps the window up, so this is the operator's
            // own dismissal; it changes nothing when nothing changed.
            guard !showing else { return }
            Task { await refreshStatsFromCache() }
        }
        .onChange(of: composerOnDevice.enhancementAvailability, initial: true) { _, availability in
            switch availability {
            case .unknown, .checking:
                interfaceTour?.reportEnhancementAvailable(nil)
            default:
                interfaceTour?.reportEnhancementAvailable(availability.isAvailable)
            }
        }
        .onChange(of: composerFocused, initial: true) { _, focused in
            interfaceTour?.reportComposerFocused(focused)
        }
        // The command and skill palette, from the `+` window or from the lone
        // `/` hint. Its content is a property rather than an inline closure:
        // this body's modifier chain is long enough that inlining the sheet
        // pushed the type checker past its budget.
        .sheet(
            isPresented: $showingSkillPalette,
            onDismiss: { paletteReplacesSlash = false },
        ) { skillPaletteSheet }
        .sheet(item: $selectedGitDiffEntry) { entry in
            WorkspaceGitDiffSheet(
                entry: entry,
                diff: selectedGitDiff,
                loading: selectedGitDiffLoading,
                errorMessage: selectedGitDiffError,
                onReload: { loadWorkspaceGitDiff(for: entry) },
                onCopyPath: { copyGitPath(entry.path) },
                onDismiss: { selectedGitDiffEntry = nil },
            )
        }
        .sheet(isPresented: $showingGitPaywall) {
            NavigationStack {
                AccountScreen()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingGitPaywall = false }
                        }
                    }
            }
        }
    }

    /// The palette sheet, as presented from this screen.
    ///
    /// A sheet rather than a popover because the skill list is a page: search
    /// at the top, the list under it, and Done when the operator is finished
    /// reading. The leaf it draws owns no environment, so the same page renders
    /// from fixtures in the snapshot suite.
    private var skillPaletteSheet: some View {
        CommandSkillPaletteSheet(
            support: skillPaletteSupport,
            skills: model.agentSkills,
            onDone: { showingSkillPalette = false },
            onPick: { literal in
                // Closed first, then written: the sheet's dismissal is
                // animated, and a field written underneath it is a write that
                // can be lost with the presentation. The insertion is consumed
                // once by the editor; `replacesSlashToken` is only true when a
                // lone `/` opened the palette.
                showingSkillPalette = false
                composerInsertion = ComposerInsertion(
                    literal: literal,
                    replacesSlashToken: paletteReplacesSlash,
                )
                paletteReplacesSlash = false
                composerFocused = true
                slashTokenActive = false
            },
        )
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !isHistoricalSession else {
                showingSkillPalette = false
                return
            }
            // The list may be stale from the last connection, and this is the
            // one screen where the operator is looking for a skill: read the
            // delta again. A cached list stays on screen while it fails.
            Task { await model.syncAgentSkills(force: false) }
        }
    }

    /// The page's true end: room for the floating composer, and the anchor
    /// every bottom aim names.
    private var endSpacer: some View {
        Color.clear
            .frame(height: isHistoricalSession ? 72 : (composerReservedHeight ?? composerHeight) + 16)
            .id(Self.endAnchor)
            .onGeometryChange(for: CGFloat.self) { [space = Self.space] geometry in
                geometry.frame(in: .named(space)).minY
            } action: { bottom in
                onConversationContentBottomChanged?(bottom)
            }
    }

    /// The conversation's scroll view, gated until its first position is known.
    ///
    /// The gate is opacity, hit-testing and the accessibility tree together,
    /// and nothing is removed: the layout stays in the tree because there has
    /// to be something laid out before there is a position to place, and a
    /// lightweight placeholder stands in for what is being placed. The reveal
    /// is a change of one flag, so the first frame an operator can read is the
    /// one the geometry has already accepted.
    private func conversationScroll(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                conversation

                // What was just sent, drawn where it will land before the
                // host has recorded it. Hidden from the accessibility tree:
                // the conversation's own copy, read back from the host, is
                // the proof the message arrived -- this is only the promise.
                ForEach(outgoing) { message in
                    if composerStyle == .appleDesign {
                        PendingOutgoingTurn(
                            message: message,
                            sessionId: sessionId,
                            onBubbleFrame: { id, frame in
                                reportAppleBubbleFrame(id, at: frame)
                            },
                            onMediaFrame: { id, frame in
                                reportAppleMediaFrame(id, at: frame)
                            },
                            onRetry: { id in
                                retryOutgoing(id)
                            },
                            onReturnToEditor: { id in
                                returnOutgoingToEditor(id)
                            },
                        )
                        .padding(.top, 14)
                        .transition(.opacity)
                    } else {
                        PendingBubble(text: message.text, visible: message.landed)
                            .onGeometryChange(for: CGRect.self) { [space = Self.space] proxy in
                                proxy.frame(in: .named(space))
                            } action: { frame in
                                land(message.id, at: frame)
                            }
                            .padding(.top, 14)
                            .transition(.opacity)
                    }
                }

                // The turn's stream, under the bubble it answers: the status
                // lines it passed through, the bodies it wrote between them,
                // and -- while it runs -- the clock that says it is still
                // going. It lives outside the lazy list on purpose: the block
                // a row scrolls away from must not lose its typing state.
                if showsStream {
                    liveStream
                        .padding(.top, 14)
                }

                // The running clock is the page's last line, not a row inside
                // the turn it measures: the operator may have sent another
                // prompt since, and the status must not scroll up above it.
                // The live stream already ends with the same clock while it
                // owns the running turn, so this only fills the gap when the
                // screen is reading the turn from history.
                if let runningTurn, !streamOwnsRunningTail {
                    TurnSummary(turn: runningTurn)
                        .padding(.top, 14)
                        .accessibilityIdentifier("conversation.runningTail")
                }

                // Room for the floating composer and the dock, as content
                // rather than as a margin: a margin is ignored when the
                // conversation is shorter than the screen, and the newest
                // turn sat under the dock on an iPad. The anchor is the true
                // end of the page -- below the stand-ins for anything sent.
                //
                // An expanded composer is the size of the screen; reserving
                // that as content would park the conversation a page above
                // its own end, so the reservation stays at the resting
                // height while the composer is open. It also stays there
                // while the composer is *becoming* open or closed: at the
                // start of a collapse the measured height is still a
                // screenful, and reserving it would grow the page by a
                // screen and then shrink it back over the animation --
                // the bounce that made a collapse feel broken.
                endSpacer
            }
            .padding(.horizontal, 18)
            .padding(.top, topRowVisible ? 58 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A conversation is read from the bottom, and it stays pinned there
        // as the composer and the dock change height.
        //
        // Two roles, answering to two different moments. `.initialOffset` is
        // the first frame's intent: a cached page is often laid out before
        // anything has *changed* size -- which is exactly why the page used
        // to open at the top and jump a moment later, since the `.sizeChanges`
        // role never fired for it. `.sizeChanges` then keeps the page at the
        // bottom as the composer, the dock and the rows settle their heights.
        //
        // Neither role is trusted alone, and that is the lesson of the black
        // conversation this screen once opened with: an anchor applied against
        // content that had not arrived left the scroll view parked in the
        // empty space under the page. The initial placement is what makes the
        // anchor safe to use -- the message area is gated until the geometry
        // says the newest turn is in view, so a first layout that lands wrong
        // is corrected rather than shown, and the overshoot correction below
        // stays live as the backstop.
        //
        // Suspended while a jump plays. A long jump swaps the whole list
        // for one staged turn and back, and each swap is a size change:
        // with the anchor live, every swap yanks the page to the bottom,
        // the jump's own `scrollTo` pulls it back to the turn, and the two
        // take turns for as long as the rows are settling -- the shudder
        // seen at the end of a jump to the newest turn.
        //
        // Also suspended while the composer grows or shrinks. Collapsing
        // the expanded composer hands back a screenful of height: every
        // intermediate size change fired the bottom anchor as an instant
        // jump while the composer's own animation was still easing, and
        // the instant jumps and the easing fought the whole way down --
        // the shudder that followed every collapse.
        //
        // And suspended while the operator is scrolling. The rows a scroll
        // brings into view are built as it goes, at heights that differ from
        // the stack's estimates, and every one of them is a size change: held
        // to the bottom, each re-measure moved the page under the thumb, and a
        // scroll towards the newest message was pulled back again and again.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(
            // Once the reader has moved the page, a row that finishes
            // measuring must not pull it back to the newest message. The
            // far-from-bottom flag only flips after most of a screen, so a
            // shorter drag was snapped back before the next frame was read.
            // A reader who never left the bottom still stays pinned.
            jumping || composerAnimating || userScrolling || userHasScrolled
                || chrome.distance > Self.pinnedDistance ? nil : .bottom,
            for: .sizeChanges,
        )
        .onScrollPhaseChange { _, phase in
            // Whatever the finger set going: a drag, the coast after it, and
            // the spring back from past either end. Not `.animating`, which
            // is this screen's own scrolls.
            userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            if userScrolling {
                userHasScrolled = true
                bottomSeek &+= 1
            }
        }
        // Dragging the conversation puts the keyboard away, which is what
        // every messaging app does and what a thumb already expects.
        .scrollDismissesKeyboard(model.settings.values.scrollDismissesKeyboard ? .interactively : .never)
        // A long jump dips the page rather than travelling it. Applied to
        // the scroll view and not to the screen, so the composer and the
        // rail stay where they are while the conversation moves under
        // them: what is travelling is the page, not the furniture.
        .opacity(placementRevealed ? jumpFade : 0)
        .offset(y: jumpShift)
        .allowsHitTesting(placementRevealed && !jumping)
        .accessibilityHidden(!placementRevealed)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .refreshable {
            guard !isHistoricalSession else { return }
            await reload(refreshDirectory: true)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            let distance = geometry.contentSize.height - (geometry.visibleRect.maxY - geometry.contentInsets.bottom)
            return distance > max(320, geometry.containerSize.height * 0.8)
        } action: { _, far in
            withMizarAnimation(.mizarBouncy) {
                chrome.farFromBottom = far
                if !far { chrome.unseen = 0 }
            }
        }
        // …and the mirror case: past the end of the content rather than
        // short of it. That is where the first layout sometimes parks the
        // page, and what a few swipes by hand fixed.
        //
        // Initial placement owns the hidden page and has a bounded correction
        // budget. Once revealed, correct only on entering an overshoot, not on
        // every changing offset: a failed correction must not scroll forever.
        // Insets belong to the raw visible rect, not to conversation content.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.minY + geometry.contentInsets.top - geometry.contentSize.height > 2
        } action: { _, overshoot in
            // A jump owns the position until it lands: its staged turn is
            // deliberately a short page, which reads as past the end, and
            // correcting then is a second scroll fighting the first.
            //
            // Nor while the operator is scrolling: past the end is also where
            // a bounce goes, and an instant scroll there is the page jumping
            // back instead of springing back.
            guard overshoot, placement == .ready, !jumping, !composerAnimating, !userScrolling,
                  !shownItems.isEmpty else { return }
            reachBottomNow(proxy)
        }
        // How far the operator is from the newest message, kept current so
        // the way-back button can choose between a scroll and a journey.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentSize.height - (geometry.visibleRect.maxY - geometry.contentInsets.bottom)
        } action: { _, distance in
            // The scroll callback can run more than once per frame. Writing the
            // same value back each time is a state write per tick; only a real
            // move is worth invalidating the screen for.
            let clamped = max(0, distance)
            if abs(clamped - chrome.distance) > 1 {
                chrome.distance = clamped
            }
        }
        // The placement's acceptance test: the same distance, kept signed.
        // Positive when the newest message is still below the viewport,
        // negative when the page sits past the end of the content -- the one
        // shape the clamped distance above reports as "at the bottom", and
        // the shape the black conversation used to open in.
        .onScrollGeometryChange(for: ConversationPlacementGeometry.self) { geometry in
            ConversationPlacementGeometry(
                contentHeight: geometry.contentSize.height,
                viewportHeight: geometry.containerSize.height,
                visibleMinY: geometry.visibleRect.minY,
                visibleMaxY: geometry.visibleRect.maxY,
                topInset: geometry.contentInsets.top,
                bottomInset: geometry.contentInsets.bottom
            )
        } action: { _, geometry in
            // Keep the latest value for the re-aim loops, but outside SwiftUI's
            // observation: a scroll tick must not rebuild the screen.
            placementGeometry.value = geometry
            // A late success is still valid after the bounded re-aim budget.
            // Accept it without starting another scroll or network read.
            finishInitialPlacement()
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.containerSize.height
        } action: { _, height in
            if height != scrollViewportHeight {
                scrollViewportHeight = height
            }
        }
        .onChange(of: revealRequest) { _, _ in
            Task { await revealWhenPlaced(proxy: proxy) }
        }
        .onChange(of: newMessageArrived) { _, _ in
            // A jump owns the position until it lands; a send mid-jump is
            // picked up by the jump's own final aim instead.
            guard !jumping else { return }
            Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled, placementRevealed else { return }
                withMizarAnimation(.mizarSmooth) {
                    proxy.scrollTo(Self.endAnchor, anchor: .bottom)
                }
            }
        }
        .onChange(of: composerHeight) { _, _ in
            // The dock arriving or the field growing is the bottom moving
            // up; a reader who was at the bottom stays at it.
            guard !jumping, !composerAnimating, !userScrolling, !chrome.farFromBottom, didReachBottom else { return }
            withMizarAnimation(.mizarSmooth) {
                proxy.scrollTo(Self.endAnchor, anchor: .bottom)
            }
        }
        .onChange(of: composerExpanded) { _, expanded in
            // The expanded field is the whole page; the top row and its card
            // leave with the rest of the chrome.
            if expanded {
                goalNotice = nil
                openTopCard = nil
            }
            // While the composer trades places with its expanded self the
            // bottom corrections stand down (see `defaultScrollAnchor`);
            // when the move has played out, a reader who was at the bottom
            // is put back at it once, exactly.
            composerAnimating = true
            Task { @MainActor in
                do {
                    try await Task.sleep(for: .milliseconds(600))
                } catch { return }
                guard !Task.isCancelled else { return }
                composerAnimating = false
                guard !expanded, !jumping, !chrome.farFromBottom, didReachBottom else { return }
                proxy.scrollTo(Self.endAnchor, anchor: .bottom)
            }
        }
        .onChange(of: turnIndex.jumpCount) { _, _ in
            // A turn chosen in the index: go there, then let it glow once
            // so the eye finds it.
            guard turnIndex.sessionId == sessionId, let target = turnIndex.jumpTarget else { return }
            Task { await jump(to: target, proxy: proxy) }
        }
        .onChange(of: shownItems.count) { old, new in
            // Something new arrived below while the operator was reading
            // further up: count it on the way-back button. Not while the
            // initial placement is running -- before it has settled, "below
            // the viewport" is where the page is by construction, not a
            // message that arrived while somebody was reading.
            let isFar = chrome.farFromBottom
            guard isFar, placementRevealed, new > old, old > 0 else { return }
            chrome.unseen += new - old
        }
        .onChange(of: newestContent) { _, _ in
            holdAtBottom(proxy: proxy)
        }
        // The live stream is not a turn row, so nothing above told the page it
        // had grown. Every block that arrives below the last message is a size
        // change at the bottom: follow it when the operator is already there,
        // and never when they have scrolled away.
        .onChange(of: streamRevision) { _, _ in
            holdAtBottom(proxy: proxy)
        }
        .onChange(of: streamTurnId) { _, _ in
            holdAtBottom(proxy: proxy)
        }
        .onChange(of: showsStream) { _, _ in
            // The clock alone is already a row: a send shows it before the
            // first status frame, and that insertion is a size change too.
            holdAtBottom(proxy: proxy)
        }
        // Tapping the conversation puts the keyboard away. On a tap catcher
        // behind the content, not a gesture on the scroll view: as a
        // simultaneous gesture on the container it swallowed taps meant for
        // the controls drawn on top of it.
        .background {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { composerFocused = false }
        }
        .overlay {
            if !placementRevealed {
                placementPlaceholder
            }
        }
    }


    /// What the message area shows while the initial placement runs.
    ///
    /// The conversation stays laid out underneath. Positioning failure offers
    /// a local retry, separately from the network failure state in the log.
    @ViewBuilder
    private var placementPlaceholder: some View {
        // An opaque cover, not a transparent spinner. The page underneath is
        // being aimed at the bottom with several no-animation scrolls; those
        // aims were visible through the old overlay as a page that scrolled
        // down on its own, started in the wrong place, or flashed the
        // way-back button. Nothing under this cover is seen until it has
        // arrived.
        ZStack {
            Color(.systemBackground)
            ProgressView()
                .controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading the conversation")
        .accessibilityIdentifier("session.placement.cover")
    }

    /// The conversation itself.
    ///
    /// A property rather than an expression inline in `body`: the view takes
    /// enough parameters and closures that naming it keeps the body's type
    /// checker inside its budget.
    private var conversation: some View {
        // The older-page row asks by itself while it is on screen. Before the
        // initial placement has settled there is no such thing as "on screen"
        // -- the page sits at the top by construction until it is placed --
        // so the question is not asked until the placement says where the
        // conversation starts.
        //
        // The row is drawn all the same, and only its asking waits. It used to
        // be left out until the placement settled, which made the reveal an
        // insertion at the very top of a lazy stack scrolled to its very
        // bottom -- and the stack answered that by throwing away the rows on
        // screen and building nothing in their place: the blank page that
        // opened a session, until a swipe made it look again.
        let canReadHistory = placement == .ready || placement == .navigating
        let onLoadOlder: (() async -> Int?)? = isHistoricalSession ? nil : {
            guard !Task.isCancelled, placement == .ready || placement == .navigating else { return nil }
            let arrived = await model.loadOlder(sessionId: sessionId)
            guard !Task.isCancelled else { return nil }
            // Re-read what is on screen; the page was folded into the
            // cache, and the cache is what the screen draws from after a
            // successful fetch.
            if let arrived, arrived > 0,
               let cached = await model.cachedConversation(for: sessionId) {
                guard !Task.isCancelled else { return nil }
                items = cached.items
                show(turns: cached.turns ?? [])
            }
            return arrived
        }
        return ConversationView(
            sessionId: sessionId,
            items: shownItems,
            forceEager: forceEager,
            turns: displayedTurns,
            stagedTurn: stagedTurn,
            loading: loadingConversation,
            failure: shownItems.isEmpty ? model.conversationError : nil,
            onLoadOlder: onLoadOlder,
            historyReady: canReadHistory,
            suppressedTurnId: showsStream ? streamTurnId : nil,
            stashProcess: stashProcess,
            typingAnswerId: typingAnswerId,
            onAnswerTypingStarted: noteAnswerTypingStarted,
            onTurnRealized: { id, built, sequence in
                let current = realized.sequences[id] ?? 0
                guard sequence > current else { return }
                realized.sequences[id] = sequence
                if built {
                    realized.ids.insert(id)
                } else {
                    realized.ids.remove(id)
                }
                if built, id == shownTurns.last?.id {
                    finishInitialPlacement()
                }
            },
        )
    }

    /// The tokens the field may draw as pills.
    ///
    /// The two commands are the phone's own; the skills are the computer's,
    /// synced per machine and already deduplicated by the host. The field only
    /// needs the names: what a token means is the host's problem.
    private var composerTokenNames: [String] {
        ComposerCommand.all.map(\.name) + model.agentSkills.map(\.name)
    }

    /// How the palette's skills half should read on this connection.
    ///
    /// Local mode is checked first: the on-device agent never advertises the
    /// capability, so asking "does the host support it" would draw the
    /// "update your desktop app" sentence for what is really "this agent has no
    /// skills". A host that has not been asked yet reads as ready, because the
    /// palette triggers its own read and an "unsupported" flash before the
    /// first answer would be a guess.
    private var skillPaletteSupport: CommandSkillPalette.Support {
        if model.isLocalAgentMode { return .localMode }
        if model.agentSkillSupport == .unsupported { return .unsupported }
        return .ready
    }

    /// The capsules above the field, oldest first.
    ///
    /// Ordered by when the operator first saw each one, not by kind. SwiftUI
    /// redraws this on every Git tick, so the order is derived from stamps
    /// rather than kept in a mutable array: a figure that changed must not make
    /// its capsule jump to the right, and an item that left must not leave a
    /// hole that later items keep their old distance from.
    private var composerStatusItems: [ComposerStatusItem] {
        var items: [(appearedAt: Date, slot: Int, item: ComposerStatusItem)] = []
        if let git = workspaceGit,
           workspaceGitTag?.sessionId == sessionId,
           let appearedAt = gitAppearedAt {
            items.append((appearedAt, 0, .git(git)))
        }
        if slashTokenActive, !showingSkillPalette, let appearedAt = hintAppearedAt {
            items.append((appearedAt, 1, .paletteHint))
        }
        if let receipt = answerReceipt {
            items.append((receipt.appearedAt, 2, .receipt(receipt)))
        }
        if let goalEdit {
            items.append((goalEdit.startedAt, 3, .goalEditing))
        }
        return items
            .sorted {
                $0.appearedAt == $1.appearedAt
                    ? $0.slot < $1.slot
                    : $0.appearedAt < $1.appearedAt
            }
            .map(\.item)
    }

    /// Put the "Answer sent" receipt in the composer's row for its moment.
    ///
    /// The receipt is owned here rather than by the request dock because the
    /// question card -- and the dock with it -- may be gone by the time the
    /// answer lands. The delay is the same 1.7 seconds the approval receipt has
    /// always used; a second answer replaces the first rather than queueing
    /// behind it.
    private func showAnswerReceipt(_ text: String) {
        showTopReceipt(ComposerReceipt(text: text, allowed: true))
    }

    private func showTopReceipt(_ receipt: ComposerReceipt) {
        withMizarAnimation(.mizarSmooth) { answerReceipt = receipt }
        Task {
            try? await Task.sleep(for: Self.answerReceiptDuration)
            guard answerReceipt?.id == receipt.id else { return }
            withMizarAnimation(.mizarSmooth) { answerReceipt = nil }
        }
    }

    private func dismissTopTransient() {
        if appleAttachmentError != nil {
            appleAttachmentError = nil
            clearAttachmentErrorTrigger &+= 1
            return
        }
        if composerOnDevice.isEnhancingSlow {
            composerOnDevice.cancelEnhancement()
            return
        }
        if composerOnDevice.notice != nil {
            composerOnDevice.dismissNotice()
            return
        }
        answerReceipt = nil
    }

    // MARK: - Top status dock actions

    private func setTopDockPresentation(
        _ next: SessionTopDockPresentation,
        animated: Bool = true,
    ) {
        guard next != topDockPresentation else { return }
        guard animated else {
            topDockPresentation = next
            return
        }
        let spring = SessionTopDockAnimation.pick(
            from: topDockPresentation,
            to: next,
        )
        withMizarAnimation(spring) {
            topDockPresentation = next
        }
    }

    private func tapTopOrb(_ kind: SessionTopOrbKind) {
        goalNotice = nil
        let transition = SessionTopDockReducer.tapOrb(
            kind,
            current: topDockPresentation,
            composerFocused: composerFocused,
        )
        if transition.dismissKeyboard {
            composerFocused = false
        }
        setTopDockPresentation(transition.next)
    }

    private func dismissTopDock() {
        goalNotice = nil
        openTopCard = nil
        if composerStyle == .appleDesign,
           topDockPresentation == .expanded(.interactions),
           !composerFocused {
            // An outside touch on the composer field arrives at touch-down,
            // before focus moves. Give the focus change a beat to tuck the
            // approval card into its peek pill; a touch anywhere else still
            // collapses the card on the next turn.
            topDockDismissTask?.cancel()
            topDockDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                if topDockPresentation == .expanded(.interactions) {
                    setTopDockPresentation(
                        SessionTopDockReducer.dismiss(current: topDockPresentation),
                    )
                }
            }
            return
        }
        setTopDockPresentation(
            SessionTopDockReducer.dismiss(current: topDockPresentation),
        )
    }

    private func loadWorkspaceGitDetail(force: Bool = false) {
        guard !isHistoricalSession else { return }
        guard model.workspaceGitDetailUnlocked else {
            workspaceGitDetailLoading = false
            workspaceGitDetail = nil
            workspaceGitDetailError = nil
            return
        }
        if workspaceGitDetailLoading { return }
        if !force, workspaceGitDetail != nil { return }
        let session = sessionId
        let epoch = model.connectionGeneration
        workspaceGitDetailLoading = true
        workspaceGitDetailError = nil
        Task {
            let answer = await model.workspaceGitDetail(for: session)
            guard !Task.isCancelled,
                  sessionId == session,
                  model.connectionGeneration == epoch else { return }
            withMizarAnimation(.mizarSmooth) {
                workspaceGitDetailLoading = false
                switch answer {
                case .detail(let detail):
                    workspaceGitDetail = detail
                case .locked:
                    workspaceGitDetail = nil
                case .unsupported:
                    workspaceGitDetailError = String(localized: "The computer does not support this yet.")
                case .failed:
                    workspaceGitDetailError = String(localized: "Could not load workspace changes")
                }
            }
        }
    }

    private func selectGitEntry(_ entry: WorkspaceGitFileEntry) {
        selectedGitDiffEntry = entry
        selectedGitDiff = nil
        selectedGitDiffError = nil
        loadWorkspaceGitDiff(for: entry)
    }

    private func loadWorkspaceGitDiff(for entry: WorkspaceGitFileEntry) {
        guard !isHistoricalSession else { return }
        guard model.workspaceGitDetailUnlocked else {
            selectedGitDiff = nil
            selectedGitDiffLoading = false
            selectedGitDiffError = nil
            return
        }
        let session = sessionId
        let epoch = model.connectionGeneration
        selectedGitDiffLoading = true
        selectedGitDiffError = nil
        selectedGitDiff = nil
        Task {
            let answer = await model.workspaceGitDiff(for: session, path: entry.path)
            guard !Task.isCancelled,
                  sessionId == session,
                  model.connectionGeneration == epoch,
                  selectedGitDiffEntry?.path == entry.path else { return }
            selectedGitDiffLoading = false
            switch answer {
            case .diff(let diff):
                selectedGitDiff = diff
            case .locked:
                selectedGitDiff = nil
            case .unsupported:
                selectedGitDiffError = String(localized: "The computer does not support this yet.")
            case .failed:
                selectedGitDiffError = String(localized: "Diff unavailable")
            }
        }
    }

    private func copyGitPath(_ path: String) {
        UIPasteboard.general.string = path
        showTopReceipt(ComposerReceipt(text: String(localized: "Copied"), allowed: true))
    }

    private func askAboutGitFile(_ path: String) {
        setTopDockPresentation(.collapsed)
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = path
        } else {
            draft += "\n" + path
        }
        composerFocused = true
    }

    // MARK: - Goal and plan cards

    /// One capsule opens its card; tapping the open capsule puts it away.
    ///
    /// The chip's own `mizarSnappy` answers the tap; the card's rise is the
    /// overlay's `mizarSmooth`, so each animates at the speed it is named for.
    private func toggleTopCard(_ card: SessionTopCard) {
        goalNotice = nil
        openTopCard = openTopCard == card ? nil : card
    }

    /// A tap outside the glass, or a second tap on the title, puts the card away.
    private func dismissTopCard() {
        guard openTopCard != nil else { return }
        goalNotice = nil
        openTopCard = nil
    }

    private func goalCard(_ goal: SessionGoal) -> some View {
        SessionGoalCard(
            goal: goal,
            now: .now,
            notice: goalNotice,
            onEdit: { beginGoalEdit(goal) },
            onPause: {
                runGoalAction {
                    try await goalPlan.actions.pause(sessionId: sessionId, goalId: goal.id)
                }
            },
            onResume: {
                runGoalAction {
                    try await goalPlan.actions.resume(sessionId: sessionId, goalId: goal.id)
                }
            },
            onDelete: {
                runGoalAction {
                    try await goalPlan.actions.delete(sessionId: sessionId, goalId: goal.id)
                }
            },
            onCollapse: { dismissTopDock() },
        )
    }

    /// The card behind the open capsule, drawn from the store's current value.
    @ViewBuilder
    private func topCard(_ card: SessionTopCard) -> some View {
        switch card {
        case .goal:
            if let goal = topGoal {
                SessionGoalCard(
                    goal: goal,
                    now: .now,
                    notice: goalNotice,
                    onEdit: { beginGoalEdit(goal) },
                    onPause: {
                        runGoalAction {
                            try await goalPlan.actions.pause(sessionId: sessionId, goalId: goal.id)
                        }
                    },
                    onResume: {
                        runGoalAction {
                            try await goalPlan.actions.resume(sessionId: sessionId, goalId: goal.id)
                        }
                    },
                    onDelete: {
                        runGoalAction {
                            try await goalPlan.actions.delete(sessionId: sessionId, goalId: goal.id)
                        }
                    },
                )
            }
        case .plan:
            if let plan = topPlan {
                SessionPlanCard(plan: plan)
            }
        }
    }

    /// Run one of the goal's verbs. Nothing is wired yet, so a refusal is the
    /// honest answer; the card says so until it is reopened.
    private func runGoalAction(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await operation()
                goalNotice = nil
            } catch {
                goalNotice = String(localized: "The computer does not support this yet.")
            }
        }
    }

    /// Put the goal's objective in the field, keeping what was typed before.
    private func beginGoalEdit(_ goal: SessionGoal) {
        openTopCard = nil
        goalNotice = nil
        goalEdit = GoalEditSession(goalId: goal.id, backup: draft, startedAt: .now)
        draft = "/goal " + goal.objective
        composerFocused = true
    }

    /// Put the draft back the way the operator left it.
    private func cancelGoalEdit() {
        guard let goalEdit else { return }
        draft = goalEdit.backup
        self.goalEdit = nil
    }

    /// Read the working-tree figures, then keep them warm while the page is up.
    ///
    /// The read runs once on appearance and then on a slow tick: the working
    /// tree changes on the computer, and nobody is waiting on the number, so a
    /// round trip every few seconds would be traffic spent on a caption. The
    /// loop checks the facts the task key also names, because a socket can go
    /// away between two ticks without the view being rebuilt.
    private func watchWorkspaceGit() async {
        guard !isHistoricalSession else { return }
        let epoch = model.connectionGeneration
        let tag = WorkspaceGitTag(sessionId: sessionId, epoch: epoch)
        if workspaceGitTag != tag {
            workspaceGitTag = tag
            workspaceGitUnsupported = false
            gitAppearedAt = nil
            withMizarAnimation(.mizarSmooth) { workspaceGit = nil }
        }
        guard scenePhase == .active, model.isConnected, !model.isLocalAgentMode,
              !workspaceGitUnsupported else { return }

        await readWorkspaceGit(epoch: epoch)
        while !Task.isCancelled, !workspaceGitUnsupported {
            do {
                try await Task.sleep(for: Self.workspaceGitInterval)
            } catch {
                return
            }
            guard !Task.isCancelled, !isHistoricalSession,
                  scenePhase == .active, model.isConnected else { return }
            await readWorkspaceGit(epoch: epoch)
        }
    }

    /// One read, guarding the page and the connection it was asked for.
    ///
    /// A reply that arrives after the operator switched sessions, switched
    /// computers or walked away is dropped rather than drawn: the capsule is
    /// about one working tree, and the next page's figures have nothing to do
    /// with this one's. A failed read keeps whatever is already on screen; only
    /// an answer that says "no repository" takes the capsule away.
    private func readWorkspaceGit(epoch: Int) async {
        guard !Task.isCancelled, model.selectedSessionId == sessionId else { return }
        let answer = await model.workspaceGit(for: sessionId)
        guard !Task.isCancelled,
              model.connectionGeneration == epoch,
              model.selectedSessionId == sessionId,
              workspaceGitTag == WorkspaceGitTag(sessionId: sessionId, epoch: epoch)
        else { return }

        switch answer {
        case .unsupported:
            // Older computer: stop asking for the rest of this connection.
            // There is nothing to draw and no reason to spend a round trip on
            // the same "no" every fifteen seconds.
            workspaceGitUnsupported = true
        case .failed:
            break
        case .status(let status):
            if let status {
                if workspaceGit == nil { gitAppearedAt = .now }
                withMizarAnimation(.mizarSmooth) { workspaceGit = status }
            } else {
                gitAppearedAt = nil
                withMizarAnimation(.mizarSmooth) { workspaceGit = nil }
            }
        }
    }

    /// The dock, the way back to the newest message, and the composer.
    ///
    /// Only as tall as those controls. A reader that filled the screen took
    /// the drag that scrolls the conversation, so the page never moved.
    private func bottomStack(proxy: ScrollViewProxy) -> some View {
        ZStack(alignment: .bottom) {
            if isHistoricalSession {
                historicalStatsFooter
            } else {
            // Classic blurs the field under the thinking strip and needs a
            // full-screen tap to put it away. Apple Design morphs that strip
            // into a card and dismisses from the window observer, so this
            // catcher would steal the conversation's scroll.
            if classicModelStrip {
                Color.clear
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .onTapGesture { withMizarAnimation(.mizarMorphOut) { showingModelPicker = false } }
                    .accessibilityHidden(true)
            }
            if composerStyle == .appleDesign {
                appleBottomStack(proxy: proxy)
            } else {
                classicBottomStack(proxy: proxy)
            }
            }
        }
        // Hug the controls. Accepting the overlay's full height left an
        // invisible layer over the conversation, and a drag there never
        // scrolled the page. The classic thinking strip is the exception: its
        // dim has to cover the screen so a tap outside it can put it away.
        .fixedSize(horizontal: false, vertical: !classicModelStrip && !composerExpanded)
        .onChange(of: composerStyle) { _, style in
            animateComposerReserve = true
            if style == .appleDesign {
                composerExpanded = false
            }
        }
    }

    /// Classic keeps its full bottom stack above the composer: the request
    /// deck, the status row, the held prompt and the on-device notes.
    private func classicBottomStack(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 8) {
            jumpToLatestChrome(proxy: proxy)
            measuredBottomStack {
                VStack(spacing: 8) {
                    // The dock leaves while the composer is expanded: the open
                    // field is the whole height of the screen, and a queue of
                    // pending requests above it is the opposite of the focus
                    // the expansion is for.
                    if !composerExpanded {
                        InteractionsDock(
                            composerFocused: composerFocused,
                            onExpand: { composerFocused = false },
                            maxHeight: max(160, scrollViewportHeight * 0.34),
                            onQuestionAnswered: { text in showAnswerReceipt(text) },
                        )
                    }
                    // The small facts that belong to this session, on one line
                    // directly above the field: the working tree's figures, the
                    // palette's door while a lone `/` is typed, and the receipt
                    // that follows an answered question. They share a row
                    // because they are the same kind of thing -- true for a
                    // moment, about this conversation -- and because a column of
                    // three capsules would push the field down the screen.
                    //
                    // The row is gone while the field is expanded: the open
                    // field is the whole height of the screen, and these are
                    // facts about what was typed, not what is being typed.
                    if !composerExpanded, !composerStatusItems.isEmpty {
                        ComposerStatusRow(
                            items: composerStatusItems,
                            onOpenPalette: {
                                paletteReplacesSlash = true
                                showingSkillPalette = true
                            },
                            onCancelGoalEdit: { cancelGoalEdit() },
                        )
                        .transition(.fromBelow)
                    }
                    // The message waiting for the running turn, directly above
                    // the field and a little narrower than it. It leaves with
                    // the expanded composer for the same reason the dock does,
                    // and it comes and goes through the field's top edge --
                    // see ``FromBelowTransition``.
                    if !composerExpanded, let held = model.pendingPrompt(for: sessionId) {
                        PendingPromptBar(
                            prompt: held,
                            onSend: { await sendHeldPrompt() },
                            onReturn: { returnHeldPrompt() },
                            onDelete: { deleteHeldPrompt() },
                        )
                        // Slightly narrower than the composer's own slab, which
                        // insets itself by ten points on each side.
                        .padding(.horizontal, 18)
                        .transition(.fromBelow)
                    }
                    // The on-device entries' one quiet line: a rewrite that is
                    // taking a moment, or a refusal that left the draft alone.
                    if !composerExpanded, let notice = composerOnDevice.notice {
                        ComposerOnDeviceNote(
                            text: notice,
                            onDismiss: { composerOnDevice.dismissNotice() },
                        )
                        .padding(.horizontal, 18)
                        .transition(.fromBelow)
                    }
                    if !composerExpanded, composerOnDevice.isEnhancingSlow {
                        ComposerOnDeviceNote(
                            text: String(localized: "Rewriting the prompt…"),
                            isBusy: true,
                            onCancel: { composerOnDevice.cancelEnhancement() },
                        )
                        .padding(.horizontal, 18)
                        .transition(.fromBelow)
                    }
                    bottomComposer(forwardAppleAttachmentError: false)
                }
            }
        }
    }

    /// Apple Design's bottom stack keeps only what belongs next to the field:
    /// the held prompt and the palette's lone-`/` door. Requests, Git, receipts,
    /// goal editing and on-device notes live in the top status dock instead.
    private func appleBottomStack(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 8) {
            jumpToLatestChrome(proxy: proxy)
            measuredBottomStack {
                VStack(spacing: 8) {
                    if !composerExpanded, slashTokenActive, !showingSkillPalette {
                        CommandPaletteHint(onTap: {
                            paletteReplacesSlash = true
                            showingSkillPalette = true
                        })
                        .frame(maxWidth: .infinity, alignment: .center)
                        .transition(.fromBelow)
                    }
                    if !composerExpanded, let held = model.pendingPrompt(for: sessionId) {
                        PendingPromptBar(
                            prompt: held,
                            onSend: { await sendHeldPrompt() },
                            onReturn: { returnHeldPrompt() },
                            onDelete: { deleteHeldPrompt() },
                        )
                        .padding(.horizontal, 18)
                        .transition(.fromBelow)
                    }
                    bottomComposer(forwardAppleAttachmentError: true)
                }
                .animation(Motion.pick(.mizarSmooth), value: slashTokenActive)
            }
        }
    }

    private func jumpToLatestChrome(proxy: ScrollViewProxy) -> some View {
        // The way back is hidden while a jump plays -- the conversation
        // is already on its way somewhere -- and while the composer is
        // expanded or moving between its two sizes, when there is no
        // conversation in view to return to. Also hidden while the
        // initial placement runs: the page is at the top by
        // construction until it is placed, and "far from bottom" then
        // describes the placement, not the operator.
        JumpToLatestChrome(
            chrome: chrome,
            isAvailable: placementRevealed && !jumping && !composerExpanded && !composerAnimating,
            action: { returnToLatest(proxy: proxy) },
        )
    }

    private func measuredBottomStack<Content: View>(
        @ViewBuilder _ content: () -> Content,
    ) -> some View {
        content()
            // One animation for the held prompt's arrival and departure, and
            // only that value drives it: the bar's height is part of this
            // stack, so the room it takes and the room handed back move with
            // the same spring as the surface itself.
            .animation(Motion.pick(.mizarSmooth), value: model.pendingPrompt(for: sessionId)?.id)
            // The row arrives and leaves through the field's top edge, like
            // the held-prompt bar above it. Its own members are animated by
            // `ComposerStatusRow`, which knows which of them changed.
            .animation(Motion.pick(.mizarSmooth), value: composerStatusItems.isEmpty)
            .overlayPreferenceValue(ComposerShellBoundsKey.self) { shellBounds in
                GeometryReader { stack in
                    let measuredStack = SessionGeometryProxy(proxy: stack)
                    let expandedNow = composerExpanded
                    let animatingNow = composerAnimating
                    Color.clear
                        .onGeometryChange(for: CGFloat?.self) { _ in
                            let stack = measuredStack.proxy
                            guard !expandedNow, !animatingNow,
                                  let shell = shellBounds.shell,
                                  let chrome = shellBounds.chrome,
                                  let fieldHeight = shellBounds.fieldHeight,
                                  let insets = shellBounds.insets else { return nil }
                            let shellHeight = stack[shell].height
                            let target = fieldHeight + stack[chrome].height + insets
                            guard target.isFinite, target > 0, shellHeight.isFinite,
                                  abs(shellHeight - target) <= 0.5 else { return nil }
                            let extra = stack.size.height - shellHeight
                            return extra.isFinite && extra >= 0 ? extra : nil
                        } action: { extra in
                            guard !composerExpanded, !composerAnimating, let extra else { return }
                            collapsedComposerExtra = extra
                            if let height = collapsedComposerHeight {
                                assignComposerReserve(height + extra)
                            }
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if !composerExpanded && !composerAnimating && collapsedComposerHeight == nil {
                    assignComposerReserve(height)
                }
                composerHeight = height
            }
            .onGeometryChange(for: CGRect.self) { [space = Self.space] geometry in
                geometry.frame(in: .named(space))
            } action: { frame in
                onComposerFrameChanged?(frame)
            }
    }

    private func bottomComposer(forwardAppleAttachmentError: Bool) -> some View {
        let appleMaxFieldHeight = max(
            AppleComposerMetrics.island - AppleComposerMetrics.fieldVerticalInset * 2,
            AppleComposerMetrics.maxCapsuleHeight(
                availableHeight: scrollViewportHeight,
                keyboardVisible: composerFocused,
            ) - AppleComposerMetrics.fieldVerticalInset * 2,
        )
        return ComposerView(
            sessionId: sessionId,
            stats: shownStats,
            text: $draft,
            focused: $composerFocused,
            expanded: $composerExpanded,
            showingModel: $showingModelPicker,
            showingContext: $showingContextDetail,
            showingCommands: $showingCommands,
            showingEnhance: $showingEnhance,
            showingPermission: $showingPermissionPicker,
            onOpenModelDrawer: {
                // The strip goes back into the capsule, then the
                // drawer rises from the bottom edge. The beat
                // between them is the point: two surfaces
                // arriving at once read as one jump.
                withMizarAnimation(.mizarMorphOut) {
                    showingModelPicker = false
                    appleBridge.showingModel = false
                }
                composerFocused = false
                Task {
                    try? await Task.sleep(for: .milliseconds(90))
                    withMizarAnimation(.mizarSmooth) { showingModelDrawer = true }
                }
            },
            onPermissionApplied: { await refreshStatsFromCache() },
            onDevice: composerOnDevice,
            appleBridge: appleBridge,
            onWillSend: { text in launch(text) },
            onSent: { sent in
                // The edit is over the moment its text leaves;
                // the cancel capsule must not outlive the send.
                goalEdit = nil
                await refreshAfterSend(sent)
            },
            onSendFailed: { text in withdraw(text) },
            onWillSendApple: { payload in launchApple(payload) },
            onAppleUploadProgress: { id, value in
                updateOutgoingUploadProgress(id, value: value)
            },
            onAppleSendSucceeded: { id, _ in
                markOutgoingAccepted(id)
            },
            onAppleSendFailed: { id, reason in
                failOutgoing(id, reason: reason)
            },
            restoredDraftsRequest: restoredDraftsRequest,
            onRestoredDraftsHandled: { id in
                if restoredDraftsRequest?.id == id {
                    restoredDraftsRequest = nil
                }
            },
            onCollapsedHeightChanged: { height in
                collapsedComposerHeight = height
                if let extra = collapsedComposerExtra {
                    assignComposerReserve(height + extra)
                }
            },
            onContextChanged: {
                if let fresh = await model.stats(for: sessionId) {
                    stats = fresh
                    statsSessionId = sessionId
                }
            },
            knownTokenNames: composerTokenNames,
            insertion: composerInsertion,
            onInsertionApplied: { composerInsertion = nil },
            onSlashTokenChanged: { active in
                // Off while the palette is open: the hint under a
                // modal is a control nothing can tap.
                let wasActive = slashTokenActive
                slashTokenActive = active && !showingSkillPalette
                // A hint that comes back after the operator typed
                // on is a new appearance, so it joins the row on the
                // right like anything else. A hint hidden only
                // because the palette opened keeps its place: it is
                // the same door.
                if slashTokenActive, !wasActive {
                    hintAppearedAt = .now
                }
            },
            onBrowseCommands: {
                // Not a replacement for a `/`: the field was empty
                // when the `+` window opened, so the chosen literal
                // goes in as ordinary text.
                paletteReplacesSlash = false
                showingSkillPalette = true
            },
            maxDynamicHeight: composerStyle == .classic ? nil : appleMaxFieldHeight,
            liveTurnRunning: streamStartedAt == nil ? nil : streamIsRunning,
            onAppleAttachmentErrorChanged: forwardAppleAttachmentError
                ? { error in appleAttachmentError = error }
                : nil,
            clearAttachmentErrorTrigger: clearAttachmentErrorTrigger,
        )
        // Expanded, the composer fills the overlay up to just under
        // the title; at rest it wraps its content.
        .frame(maxHeight: composerExpanded ? .infinity : nil)
    }

    /// Classic owns the full-screen model dim. Apple Design does not.
    private var classicModelStrip: Bool {
        showingModelPicker && composerStyle == .classic
    }

    /// Write the scroll reserve. A style switch animates the next value; a
    /// keystroke writes it directly so the spacer tracks the field.
    private func assignComposerReserve(_ height: CGFloat) {
        let changed = composerReservedHeight.map { abs($0 - height) > 0.5 } ?? true
        guard changed else { return }
        if animateComposerReserve {
            animateComposerReserve = false
            withMizarAnimation(.mizarSmooth) { composerReservedHeight = height }
        } else {
            composerReservedHeight = height
        }
    }

    /// The only bottom chrome a historical page gets: its saved figures.
    private var historicalStatsFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Read only", systemImage: "archivebox")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let line = historicalStatsLine {
                Text(verbatim: line)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session.historicalStats")
    }

    private var historicalStatsLine: String? {
        guard let stats = shownStats else { return nil }
        var parts: [String] = []
        if let name = stats.model?.lastUsed?.model, !name.isEmpty {
            parts.append(String(format: String(localized: "Model, %@"), name))
        }
        if let percent = stats.context?.percent {
            parts.append(String(format: String(localized: "Context %lld%"), Int64(percent)))
        }
        if let usage = stats.tokenUsage {
            let total = usage.billedInputTokens + usage.outputTokens
            parts.append(String(format: String(localized: "%@ tokens"), total.formatted()))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Back to the newest message.
    ///
    /// Two ways, the same choice a turn jump makes. Close enough to see, an
    /// animated scroll says where the bottom is. A long way back -- the
    /// threshold mirrors the turn index's `animatedReach`: past a couple of
    /// screens the rows along the way do not exist, and animating across them
    /// is work spent on frames nobody asked to see -- is *travelled*, the same
    /// dip and arrive a long turn jump uses.
    ///
    /// - Parameter proxy: the conversation's scroll view.
    private func returnToLatest(proxy: ScrollViewProxy) {
        // The button only appears when the page is far enough to be missing
        // the newest turn, so this is always a jump. The old near branch did a
        // bare `scrollTo(endAnchor)` -- and for a lazy page whose end is not
        // built that is a no-op, leaving the button on screen and the page
        // where it was. The staged jump below is the only path that has a real
        // row to aim at.
        Task { await jumpToBottom(proxy: proxy) }
    }

    /// A long way back is a jump, not a journey.
    ///
    /// The old path ran its staging and its seek while the page was visible:
    /// a fast facsimile of the operator scrolling through every turn. What was
    /// asked for is "take me to the newest message", so the page fades out,
    /// the scroll jumps with animations off, and the page fades in at the
    /// bottom. The fade hides the jump; there is no travel to watch.
    private func jumpToBottom(proxy: ScrollViewProxy) async {
        jumpGeneration &+= 1
        let generation = jumpGeneration
        jumping = true
        jumpShift = 0
        // Go all the way to zero before anything moves. A page at twelve
        // percent opacity still shows its rows sliding, which is the
        // frame-by-frame stutter this transition had.
        withAnimation(Motion.pick(.easeOut(duration: 0.18))) {
            jumpFade = 0
        }
        try? await Task.sleep(for: .milliseconds(200))
        guard isCurrentJump(generation) else {
            jumping = false
            return
        }
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        // The end anchor lives after the last row. Far away it is not in the
        // lazy stack at all, and `scrollTo` on an id that is not in the
        // hierarchy does nothing -- the button then "does nothing" or leaves
        // the page blank. Stage the newest turn first so there is a real row
        // to aim at, restore the list, then aim at the end.
        if let newest = shownTurns.last?.id {
            // Always stage. A realized row can still be out of the lazy stack's
            // built range at the moment of the scroll; a staged turn cannot.
            withTransaction(transaction) { stagedTurn = newest }
            await settleLayout()
            guard isCurrentJump(generation) else {
                stagedTurn = nil
                jumping = false
                return
            }
            // Aim at the top edge while staged; the turn's bottom does not
            // exist until the lazy stack builds the row.
            for _ in 0..<10 where !realized.ids.contains(newest) {
                try? await Task.sleep(for: .milliseconds(16))
            }
            withTransaction(transaction) {
                proxy.scrollTo(newest, anchor: .top)
            }
            await settleLayout()
            guard isCurrentJump(generation) else {
                stagedTurn = nil
                jumping = false
                return
            }
            withTransaction(transaction) {
                stagedTurn = nil
                proxy.scrollTo(newest, anchor: .bottom)
            }
            await settleLayout()
        }
        withTransaction(transaction) {
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
        await settleLayout()
        guard isCurrentJump(generation) else {
            jumping = false
            return
        }
        withTransaction(transaction) {
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
        _ = await seekBottom(proxy: proxy, attempts: 8, while: {
            isCurrentJump(generation)
        }, stopsWhenStill: true)
        await recoverIfPastContent(proxy: proxy)
        guard isCurrentJump(generation) else {
            jumping = false
            return
        }
        // Still fully hidden: let the rows above the target realize and do
        // the one exact correction here, not after the page is back on screen.
        // The old order faded in first and then scrolled again, which read as
        // a second, visible twitch.
        try? await Task.sleep(for: .milliseconds(220))
        await settleLayout()
        var settle = Transaction()
        settle.animation = nil
        settle.disablesAnimations = true
        withTransaction(settle) {
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
        await settleLayout()
        if turnIndex.visible.isEmpty {
            await forceEagerAndLand(proxy: proxy)
        }
        guard isCurrentJump(generation) else {
            jumping = false
            return
        }
        withAnimation(Motion.pick(.easeIn(duration: 0.20))) {
            jumpFade = 1
        }
        try? await Task.sleep(for: .milliseconds(220))
        jumping = false
    }

    /// The long way back to the newest message: the page dips, the scroll
    /// jumps with no animation at all, and the page arrives from above.
    ///
    /// The same staging as ``travel(to:anchor:proxy:generation:)``, for the
    /// newest turn: the bottom anchor is always in the hierarchy, but where it
    /// is, from a long way up, is an estimate. `jumping` runs throughout: it
    /// suspends the bottom anchor and the corrections that would fight the
    /// jump for the whole of the move.
    private func travelToBottom(proxy: ScrollViewProxy) async {
        jumpGeneration &+= 1
        let generation = jumpGeneration
        if jumping {
            jumpFade = 1
            jumpShift = 0
            jumping = false
        }
        jumping = true
        // The newest message is below: the content leaves upwards, as it would
        // have moved had the operator swiped all the way there.
        withAnimation(Motion.pick(.easeIn(duration: 0.1))) {
            jumpFade = 0.08
            jumpShift = Motion.reduced ? 0 : -30
        }
        try? await Task.sleep(for: .milliseconds(140))
        guard isCurrentJump(generation) else {
            jumping = false
            return
        }
        // Not an aim at the end of the page. From a long way up, everything
        // between here and the end is estimated, the end of a long
        // conversation can be tens of thousands of points of estimate away
        // from where the rows really end, and an aim at it landed in space the
        // stack had built nothing for: the blank page that a few swipes by
        // hand used to fix. So the newest turn is staged first -- drawn alone,
        // at the top of the content, where a lazy stack always builds it --
        // and the scroll is aimed at the built row, exactly as a long turn
        // jump does (see ``travel(to:anchor:proxy:generation:)``). The rest of
        // the conversation comes back with the row still built and on screen.
        await stageNewest(proxy: proxy) { isCurrentJump(generation) }
        // Then down to the true end, below the room left for the composer, and
        // until the geometry says it is there.
        await seekBottom(proxy: proxy, attempts: 24) { isCurrentJump(generation) }
        guard isCurrentJump(generation) else {
            jumping = false
            return
        }

        jumpShift = Motion.reduced ? 0 : 18
        withAnimation(Motion.pick(.mizarSmooth)) {
            jumpFade = 1
            jumpShift = 0
        }
        try? await Task.sleep(for: .milliseconds(220))
        jumping = false
        // The rows whose heights settled while the page was arriving. Not
        // through `holdAtBottom`: that one refuses when the page is far from the
        // bottom, and far from the bottom is exactly where a bad landing leaves
        // it -- so the correction that exists for this case was the one that
        // never ran, and the page stayed in the empty space below the rows.
        bottomSeek &+= 1
        let seek = bottomSeek
        await settleLayout()
        await seekBottom(proxy: proxy, attempts: 16) {
            bottomSeek == seek && placement == .ready && !jumping && !composerAnimating && !userScrolling
        }
    }

    // MARK: - Sending

    /// Put a message in flight: an optimistic bubble at the bottom of the
    /// conversation, and a ghost of the text lifting out of the field towards
    /// it.
    /// Write the draft down, one keystroke burst at a time.
    ///
    /// Debounced rather than per-character: the defaults database is not the
    /// place for sixty writes a second, and nothing is lost by a third of a
    /// second's delay -- the screen going away writes the last one by hand.
    private func scheduleDraftSave() {
        draftSaveTask?.cancel()
        let text = draft
        let id = sessionId
        draftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            DraftStore.save(text, for: id)
        }
    }

    private func launch(_ text: String) {
        // A send starts a new turn. Whatever the last one produced belongs to
        // the history from here on; the stream is this turn's.
        stream = TurnStream()
        streamTurnId = nil
        streamStartedAt = Date()
        replayedTurnId = nil
        streamSawLive = false
        streamTypingEnabled = false
        let message = OutgoingMessage(text: text)
        let fly = !chrome.farFromBottom && !Motion.reduced && ComposerGeometry.shared.field != .zero
        withMizarAnimation(.mizarSmooth) {
            outgoing.append(OutgoingMessage(id: message.id, text: text, landed: !fly))
        }
        if fly {
            flight = Flight(id: message.id, text: text, from: ComposerGeometry.shared.field)
        }
        newMessageArrived += 1
    }

    /// Apple Design's zero-delay launch: an optimistic turn is on the page at
    /// the same instant the capsule clears, and starts flying the moment its
    /// own layout reports where it landed.
    private func launchApple(_ payload: AppleSendLaunchPayload) {
        stream = TurnStream()
        streamTurnId = nil
        streamStartedAt = Date()
        replayedTurnId = nil
        streamSawLive = false
        streamTypingEnabled = false

        if let previous = appleFlight {
            if let index = outgoing.firstIndex(where: { $0.id == previous.id }) {
                outgoing[index].landed = true
            }
            appleFlightFrames.scheduled.remove(previous.id)
            appleFlightFrames.bubble[previous.id] = nil
            appleFlightFrames.media[previous.id] = nil
            appleFlight = nil
        }

        let fly = !chrome.farFromBottom && !Motion.reduced
            && (payload.fromCapsule != .zero || payload.fromField != .zero)
        let running = model.sessions.first { $0.sessionId == sessionId }
            .map(model.sessionIsRunning) ?? false
        let guided = model.settings.values.guidedSendByDefault
        let mode: PromptMode = running && guided ? .steer : .queue
        let initialUpload: OutgoingUploadState = payload.drafts.isEmpty
            ? .sending
            : .uploading(0.05)
        let message = OutgoingMessage(
            id: payload.id,
            text: payload.text,
            rawUserText: payload.rawUserText,
            drafts: payload.drafts,
            uploadState: initialUpload,
            mode: mode,
            landed: !fly,
        )
        withMizarAnimation(.mizarSmooth) {
            outgoing.append(message)
        }
        appleFlightFrames.bubble[payload.id] = nil
        appleFlightFrames.media[payload.id] = nil
        if fly {
            appleFlight = AppleMorphFlight(
                id: payload.id,
                text: payload.text,
                rawUserText: payload.rawUserText,
                drafts: payload.drafts,
                fromCapsule: payload.fromCapsule,
                fromField: payload.fromField,
                fromAttachmentFrames: payload.fromAttachmentFrames,
                toBubble: nil,
                toMedia: nil,
                progress: 0,
            )
            let id = payload.id
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                guard let current = appleFlight, current.id == id,
                      !appleFlightFrames.scheduled.contains(id) else { return }
                appleFlight = nil
                if let index = outgoing.firstIndex(where: { $0.id == id }) {
                    outgoing[index].landed = true
                }
                appleFlightFrames.bubble[id] = nil
                appleFlightFrames.media[id] = nil
            }
        }
        newMessageArrived += 1
    }

    private func reportAppleBubbleFrame(_ id: UUID, at frame: CGRect) {
        appleFlightFrames.bubble[id] = frame
        startAppleFlightIfReady(id)
    }

    private func reportAppleMediaFrame(_ id: UUID, at frame: CGRect) {
        appleFlightFrames.media[id] = frame
        startAppleFlightIfReady(id)
    }

    /// The optimistic turn's own layout reported its destination. No artificial
    /// beat: yield once so the frame is committed, then animate the next tick.
    private func startAppleFlightIfReady(_ id: UUID) {
        guard let current = appleFlight, current.id == id,
              !appleFlightFrames.scheduled.contains(id) else { return }
        let needsBubble = !current.isMediaOnly
        let needsMedia = !current.drafts.isEmpty
        let bubble = appleFlightFrames.bubble[id]
        let media = appleFlightFrames.media[id]
        guard !needsBubble || (bubble?.width ?? 0) > 0,
              !needsMedia || (media?.width ?? 0) > 0 else { return }
        appleFlightFrames.scheduled.insert(id)
        var prepared = current
        prepared.toBubble = bubble
        prepared.toMedia = media
        appleFlight = prepared
        Task { @MainActor in
            await Task.yield()
            guard var live = appleFlight, live.id == id else {
                appleFlightFrames.scheduled.remove(id)
                return
            }
            if let bubble = appleFlightFrames.bubble[id] { live.toBubble = bubble }
            if let media = appleFlightFrames.media[id] { live.toMedia = media }
            live.progress = 1
            withAnimation(Motion.pick(.spring(duration: 0.38, bounce: 0.08))) {
                appleFlight = live
            } completion: {
                if let index = outgoing.firstIndex(where: { $0.id == id }) {
                    outgoing[index].landed = true
                }
                if appleFlight?.id == id { appleFlight = nil }
                appleFlightFrames.scheduled.remove(id)
                appleFlightFrames.bubble[id] = nil
                appleFlightFrames.media[id] = nil
            }
        }
    }

    private func updateOutgoingUploadProgress(_ id: UUID, value: Double) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        if case .failed = outgoing[index].uploadState { return }
        outgoing[index].uploadState = .uploading(min(max(value, 0), 1))
    }

    private func markOutgoingAccepted(_ id: UUID) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        if outgoing[index].drafts.isEmpty {
            outgoing[index].uploadState = .sending
        } else {
            outgoing[index].uploadState = .uploading(1)
        }
    }

    private func failOutgoing(_ id: UUID, reason: String) {
        withMizarAnimation(.mizarSmooth) {
            if let index = outgoing.firstIndex(where: { $0.id == id }) {
                outgoing[index].uploadState = .failed(reason)
                outgoing[index].landed = true
            }
            if appleFlight?.id == id { appleFlight = nil }
        }
        appleFlightFrames.scheduled.remove(id)
        appleFlightFrames.bubble[id] = nil
        appleFlightFrames.media[id] = nil
    }

    private func returnOutgoingToEditor(_ id: UUID) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        let message = outgoing[index]
        withMizarAnimation(.mizarSmooth) {
            outgoing.remove(at: index)
            if appleFlight?.id == id { appleFlight = nil }
            restoredDraftsRequest = RestoredComposerDraft(
                id: UUID(),
                text: message.rawUserText,
                drafts: message.drafts,
            )
            composerFocused = true
        }
        appleFlightFrames.scheduled.remove(id)
        appleFlightFrames.bubble[id] = nil
        appleFlightFrames.media[id] = nil
    }

    private func retryOutgoing(_ id: UUID) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        let message = outgoing[index]
        let drafts = message.drafts
        let raw = message.rawUserText
        let display = message.text
        let mode = message.mode
        let queueSupported = !model.isLocalAgentMode
            && model.sessionQueueCapability == .supported
        withMizarAnimation(.mizarSmooth) {
            outgoing[index].uploadState = drafts.isEmpty ? .sending : .uploading(0.05)
            outgoing[index].landed = true
        }
        Task { @MainActor in
            if queueSupported {
                let queued = await model.enqueueComposerMessage(
                    text: raw,
                    attachments: drafts,
                    sessionId: sessionId,
                    mode: mode,
                )
                if queued != nil {
                    if !drafts.isEmpty {
                        updateOutgoingUploadProgress(id, value: 1)
                    }
                    await refreshAfterSend(display)
                } else {
                    let reason = model.problem
                        ?? conversationSettingsCopy("The message could not be queued durably.")
                    failOutgoing(id, reason: reason)
                }
                return
            }
            do {
                var ids: [String] = []
                if !drafts.isEmpty {
                    let reporter = AppleUploadProgressReporter(id: id, total: drafts.count) { messageId, value in
                        updateOutgoingUploadProgress(messageId, value: value)
                    }
                    for (draftIndex, draft) in drafts.enumerated() {
                        let ref = try await model.uploadAttachment(
                            data: draft.data,
                            kind: draft.kind,
                            name: draft.name,
                            mediaType: draft.mediaType,
                            sessionId: sessionId,
                            progress: { value in
                                Task { @MainActor in
                                    reporter.report(index: draftIndex, value: value)
                                }
                            },
                        )
                        ids.append(ref.attachmentId)
                    }
                    reporter.finish()
                }
                let accepted: Bool
                if drafts.isEmpty {
                    accepted = await model.sendPrompt(raw, to: sessionId, mode: mode)
                } else {
                    accepted = await model.sendPrompt(
                        raw,
                        attachmentIds: ids,
                        to: sessionId,
                        mode: mode,
                    )
                }
                if accepted {
                    if !drafts.isEmpty {
                        let promptText = AttachmentDraft.promptText(raw, drafts: drafts)
                        SentMediaStore.shared.record(
                            drafts: drafts,
                            promptText: promptText,
                            rawUserText: raw,
                            sessionId: sessionId,
                        )
                        DeliveredAttachments.record(
                            drafts.map { DeliveredAttachment(isImage: $0.isImage, name: $0.name) },
                            for: promptText,
                        )
                        updateOutgoingUploadProgress(id, value: 1)
                    }
                    await refreshAfterSend(display)
                } else {
                    let reason = model.problem
                        ?? conversationSettingsCopy("Could not send the message. Check the connection and try again.")
                    failOutgoing(id, reason: reason)
                }
            } catch {
                failOutgoing(id, reason: Self.describeRetryFailure(error))
            }
        }
    }

    private static func describeRetryFailure(_ error: any Error) -> String {
        let fallback = conversationSettingsCopy("Could not send the attachment. Check the connection and try again.")
        if let mizar = error as? MizarError {
            switch mizar.code {
            case "NOT_IMPLEMENTED", "MALFORMED_FRAME", "UPLOAD_UNKNOWN":
                return String(localized: "This computer's DSH plugin is too old to receive attachments. Update DSH on the computer, then try again.")
            case "NO_CONNECTION", "SOCKET_CLOSED":
                return AppModel.displayMessage(for: mizar)
            default:
                return mizar.known == nil ? fallback : AppModel.displayMessage(for: mizar)
            }
        }
        return fallback
    }

    /// The stand-in has a place on screen; send the ghost to it.
    ///
    /// Not on the first frame it is given: the conversation is still settling
    /// against its bottom anchor as the stand-in arrives, so the first frame is
    /// where it was for an instant rather than where it stays. A beat later, the
    /// latest frame is the destination.
    private func land(_ id: UUID, at frame: CGRect) {
        let frames = FlightFrames.shared
        frames.frames[id] = frame
        guard let current = flight, current.id == id, current.to == nil,
              !frames.scheduled.contains(id) else { return }
        frames.scheduled.insert(id)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            frames.scheduled.remove(id)
            guard var current = flight, current.id == id,
                  let destination = frames.frames[id], destination.width > 0 else { return }
            current.to = destination
            flight = current
            withAnimation(Motion.pick(.mizarSmooth)) {
                current.progress = 1
                flight = current
            } completion: {
                if let index = outgoing.firstIndex(where: { $0.id == id }) {
                    outgoing[index].landed = true
                }
                if flight?.id == id { flight = nil }
                frames.frames[id] = nil
            }
        }
    }

    /// The host refused it: the text is back in the field, so take the promise
    /// back too.
    private func withdraw(_ text: String) {
        withMizarAnimation(.mizarSmooth) {
            outgoing.removeAll { $0.text == text }
            if flight?.text == text { flight = nil }
            if appleFlight?.text == text { appleFlight = nil }
        }
    }

    /// The host's copy has arrived; the stand-in goes.
    private func settle(_ text: String) {
        // A failed send stays until the operator retries or returns it to the
        // editor. A same-text send that settled afterwards must not erase it,
        // and when several identical placeholders are pending (for example
        // consecutive media-only `[Photo]` sends) only the oldest live one
        // settles.
        if let index = outgoing.firstIndex(where: { message in
            guard message.text == text else { return false }
            if case .failed = message.uploadState { return false }
            return true
        }) {
            outgoing.remove(at: index)
        }
        if flight?.text == text { flight = nil }
        if appleFlight?.text == text { appleFlight = nil }
        DraftStore.clear(sessionId)
    }

    // MARK: - The held prompt

    /// Hand the held prompt over now, as guidance into the running turn.
    ///
    /// The model takes the prompt out of the pending map before the request goes
    /// out, so the bar has already left by the time this returns. The accepted
    /// delivery is what draws the sent message -- see the observation in the
    /// body -- which is also the path the automatic hand-over takes at the end
    /// of the turn.
    private func sendHeldPrompt() async {
        await model.sendPendingPrompt(for: sessionId, as: .steer)
    }

    /// Put the held prompt back in the field and let the bar go.
    ///
    /// Appended, not substituted: the operator may have started the next thought
    /// while this one waited, and replacing it would be a silent loss. The
    /// keyboard comes back with the text, because that is where the caret is
    /// going.
    private func returnHeldPrompt() {
        guard let held = model.takePendingPrompt(for: sessionId) else { return }
        withMizarAnimation(.mizarSmooth) {
            draft = draft.isEmpty ? held.text : draft + "\n" + held.text
            composerFocused = true
        }
    }

    /// Throw the held prompt away.
    ///
    /// No confirmation: it never left the phone, and the words are one undo away
    /// only in the field -- which is exactly why the bar has a return key next
    /// to this one.
    private func deleteHeldPrompt() {
        withMizarAnimation(.mizarSmooth) {
            model.discardPendingPrompt(for: sessionId)
        }
    }

    /// Put the conversation's turns on screen, and tell the model whether one is
    /// running.
    ///
    /// The model cannot see this screen's `@State`, but the running poll's start
    /// condition needs this evidence as much as the session list does: after a
    /// send, and on a launch with a stored list, the page can be the newer
    /// answer. Every assignment of `turns` goes through here, so no read path
    /// can put a running turn on screen without saying so.
    ///
    /// The turns are settled here before they are drawn, and that is the last
    /// line of a policy the model and the views share: the agent ends a turn
    /// before starting the next, so a turn with a later turn after it cannot be
    /// running. A page the phone skipped can leave the cache holding exactly
    /// that shape, and a cache written before the model learned to repair it is
    /// only ever this screen's to fix -- so the rule is applied at draw time as
    /// well as at write time. It is the same pure function, so the two cannot
    /// disagree.
    ///
    /// - Parameter incoming: the turns the screen is about to draw.
    private func show(turns incoming: [ConversationTurn]) {
        // A chain that swallowed a turn which is also present on its own was
        // folded from a page whose prompt had been cut away. Repair it before
        // it draws, so a cache written before the merge learned the same rule
        // still shows each answer once.
        let turns = repairingOverfoldedChains(in: settlingStaleRuns(in: incoming))
        // `load()` shows the cache, the network answer and the cache again.
        // Republishing the same array invalidates the whole screen and the turn
        // index for nothing; a long conversation paid for that three times.
        let changed = turns != self.turns || conversationSessionId != sessionId
        guard changed else {
            // Leaving this screen withdraws the turn index; coming back to the
            // same session keeps `turns` and `conversationSessionId` unchanged,
            // so the cheap equality guard used to return here forever. The
            // header still said "5 turns", but the index page was empty until
            // the title or the content changed. Re-publish only when the index
            // itself has been withdrawn or belongs to another session.
            if turnIndex.sessionId != sessionId {
                turnIndex.publish(sessionId: sessionId, title: shownStats?.title, turns: turns)
            }
            return
        }
        self.turns = turns
        conversationSessionId = sessionId
        model.noteConversationTurns(turns, for: sessionId)
        turnIndex.publish(sessionId: sessionId, title: shownStats?.title, turns: turns)
    }

    // MARK: - The initial placement

    /// Start the initial placement, if this page has not been placed yet.
    ///
    /// Called the moment a conversation is committed to the page -- the cached
    /// copy first, the host's answer when it lands. The first of the two is
    /// what the operator's first frame is drawn from, and the placement is
    /// what makes that frame the bottom of the conversation rather than the
    /// top of it.
    ///
    /// A page whose first read failed is re-armed rather than left settled: a
    /// late answer deserves the same first frame the first one would have had.
    private func beginInitialPlacementIfNeeded() {
        let nextRound = placementRound + 1
        if placement.beginIfNeeded(generation: nextRound) {
            placementRound = nextRound
        }
    }

    /// Settle a page nothing was ever committed to.
    ///
    /// An empty session and a first read that failed are both answers: the
    /// content *is* the empty state or the failure card, and gating it would
    /// hold a spinner over a screen that has already replied. Called from
    /// `load()` when the read answered with nothing, and from `reload()` once
    /// it has run out of attempts; a retry that lands content re-arms the
    /// placement instead of settling.
    private func settleUnplacedWithoutContent() {
        guard placement == .waitingForContent else { return }
        placement = SessionPlacementPolicy.terminalStateWithoutContent(
            hasConversationError: model.conversationError != nil,
        )
    }

    private func noteDrawerPerf(_ name: StaticString, generation: Int) {
        let perf = shell.perf
        guard perf.enabled else { return }
        perf.event(
            name,
            generation,
            (shell.isDragging ? 1 : 0) | (shell.isSettling ? 2 : 0)
        )
    }

    /// Put the conversation at its newest message before it is shown, and
    /// reveal it once the geometry says it is there.
    ///
    /// The task's identity carries the round, so a conversation committed
    /// while an earlier placement was still running takes over cleanly, and a
    /// page going away cancels the correction rather than leaving it to
    /// scroll a view that is gone. Re-aims have a finite budget, but acceptance
    /// stays live in the geometry callback after that budget expires. Slower
    /// layout must not permanently hide a successfully positioned conversation.
    ///
    /// - Parameter proxy: the conversation's scroll view.
    /// Follow the host's state channel for this session, and build the turn's
    /// stream out of it.
    ///
    /// Sampling the channel's newest state is not enough: three state changes
    /// inside one second are three lines on screen, and a screen that only ever
    /// reads the last one draws a transcript that never happened. The frames are
    /// drained in order instead, and the accumulator decides which ones become
    /// blocks.
    ///
    /// The journal replay is the other half. A socket that was away while the
    /// turn kept running missed frames the channel cannot resend, so every new
    /// socket is a reason to ask the host what the turn already said and drop
    /// what this phone had.
    private func watchStream() async {
        guard !isHistoricalSession else { return }
        var sawState = false
        var generation = model.connectionGeneration
        // The state channel is the primary source, not the only one. If it goes
        // quiet while the history still says a turn is running, ask the page
        // itself; otherwise a dropped terminal frame leaves the clock counting
        // until the screen is reopened. Eight seconds is one heartbeat and a
        // little slack, not another polling loop while frames are arriving.
        var lastFrameAt = Date()
        var lastHistorySyncAt = Date()

        if let newest = shownTurns.last, newest.isRunning {
            await replayTurnInFlight()
        }

        // The frames that arrived while a drawer was moving. They are applied
        // in order once it stops: a frame that is dropped would lose the text
        // it carries, and the conversation must not grow under the finger.
        var heldFrames: [StateFrame] = []

        /// Apply one frame to the stream.
        ///
        /// Only a turn that is still running may take over the history or type.
        /// Frames buffered from a turn that ended before this screen opened are
        /// history: revealing them on entry starts a typewriter for text nobody
        /// watched arrive -- and, on a long answer, a Markdown layout per frame
        /// for the whole reveal.
        func applyStreamFrame(_ frame: StateFrame) {
            let turnRunning = streamTurn?.isRunning
                ?? shownTurns.last?.isRunning
                ?? false
            if stream.apply(frame) {
                sawState = true
                if turnRunning {
                    streamSawLive = true
                    if frame.state.carriesText, !frame.text.isEmpty {
                        streamTypingEnabled = true
                    }
                }
            }
        }

        while !Task.isCancelled, !isHistoricalSession {
            for frame in await model.drainStateFrames(for: sessionId) {
                // A frame is the first evidence that this host has a state
                // channel at all. Before it, a session opened mid-turn has no
                // stream to show and the history is the only clock; after it,
                // the stream owns the turn.
                if streamStartedAt == nil, frame.state != .idle, frame.state != .unknown {
                    streamStartedAt = shownTurns.last?.startedAt ?? Date()
                }
                lastFrameAt = Date()
                // A drawer mid-flight owns the frames, the way it owns the
                // typewriter and the turning mark: the conversation must not
                // grow under the finger. A row that grows is a row that moves
                // -- the page follows it to the bottom -- and the card's own
                // motion needs these frames more than the answer does.
                if shell.isDragging || shell.isSettling {
                    heldFrames.append(frame)
                    continue
                }
                // The drawer may have stopped while the frames were held: they
                // go in first, in the order they arrived. The stream drops an
                // older interval as a late frame, so a held frame that came
                // after this one would lose its text.
                if !heldFrames.isEmpty {
                    let held = heldFrames
                    heldFrames.removeAll()
                    shell.perf.event("drawer.held.replay", held.count)
                    for heldFrame in held { applyStreamFrame(heldFrame) }
                }
                applyStreamFrame(frame)
            }
            // The drawer may have stopped and no frame may have arrived since:
            // the held ones go in now, in the order they arrived.
            if !heldFrames.isEmpty, !shell.isDragging, !shell.isSettling {
                let held = heldFrames
                heldFrames.removeAll()
                shell.perf.event("drawer.held.replay", held.count)
                for frame in held { applyStreamFrame(frame) }
            }

            if model.connectionGeneration != generation {
                generation = model.connectionGeneration
                stream.markReconnected()
                await replayTurnInFlight()
                // The new socket has not said anything yet. Pretending it had
                // would make the very next `liveState` nil look like a drop --
                // every reconnect would flash "remote connection failed" and,
                // three seconds later, take every Live Activity down.
                sawState = false
            }

            if let live = await model.liveState(for: sessionId) {
                sawState = true
                if live.stale, !stream.finished {
                    stream.markDisconnected()
                } else if stream.disconnected {
                    stream.markReconnected()
                    await replayTurnInFlight()
                }
            } else if sawState, !stream.finished {
                // The socket, not the host, has gone: the turn may still be
                // running on the computer, and the clock must not keep counting
                // as if this phone were watching it.
                stream.markDisconnected()
            }

            if let newest = shownTurns.last, newest.isRunning, replayedTurnId != newest.id,
               !shell.isDragging, !shell.isSettling {
                replayedTurnId = newest.id
                await replayTurnInFlight()
            }
            associateStream()
            sweepCardsForDisconnect()
            // A terminal frame can be lost without the socket dying. The
            // journal is the same source a fresh launch replays, so use it
            // every few seconds while the stream is live; the page itself is
            // heavier and only needs the slower history read.
            let liveTurn = shownTurns.last?.isRunning == true
                || (!stream.finished && streamStartedAt != nil)
            if liveTurn, Date().timeIntervalSince(lastFrameAt) >= 3, !reloading,
               !shell.isDragging, !shell.isSettling {
                await replayTurnInFlight()
                lastFrameAt = Date()
            }
            if liveTurn,
               Date().timeIntervalSince(lastHistorySyncAt) >= 8,
               !reloading,
               !shell.isDragging,
               !shell.isSettling {
                let generation = shell.perf.generation
                let waitSpan = shell.perf.begin("drawer.history.wait")
                let synced = await model.syncConversation(for: sessionId)
                let cached = await model.cachedConversation(for: sessionId)
                shell.perf.end(waitSpan)
                noteDrawerPerf("drawer.history.result", generation: generation)
                let mainSpan = shell.perf.begin("drawer.history.main")
                if !synced.items.isEmpty {
                    items = synced.items
                    conversationSessionId = sessionId
                }
                if let cached {
                    show(turns: cached.turns ?? [])
                }
                if let frame = synced.stats {
                    stats = frame
                    statsSessionId = sessionId
                }
                shell.perf.end(mainSpan)
                lastHistorySyncAt = Date()
            }
            try? await Task.sleep(for: .milliseconds(110))
        }
    }

    /// Draw the turn that was already running when this screen opened, or that
    /// ran while the link was away.
    ///
    /// Only for a turn the history still calls running: the host keeps the
    /// journal of the last turn, and replaying a finished one would draw it a
    /// second time beside the history that already has it.
    private func replayTurnInFlight() async {
        guard let turn = shownTurns.last else { return }
        // The history row can already say finished while the live stream is
        // still stuck on a terminal frame that never arrived; in that shape the
        // journal is still the only way to settle the visible stream.
        guard turn.isRunning || (!stream.finished && streamStartedAt != nil) else { return }
        let generation = shell.perf.generation
        let waitSpan = shell.perf.begin("drawer.replay.wait")
        let replay = await model.streamReplay(for: sessionId)
        shell.perf.end(waitSpan)
        noteDrawerPerf("drawer.replay.result", generation: generation)
        guard let replay, !replay.entries.isEmpty else {
            // An older host has no journal. The history's own running row still
            // says how long the turn has been going, and the screen keeps it:
            // drawing a second clock from here would say it twice.
            return
        }
        let mainSpan = shell.perf.begin("drawer.replay.main")
        stream.replace(with: replay)
        streamTypingEnabled = false
        // The screen adopted this running turn, so it owns the settled view
        // when it ends too -- even though the replay itself is not typed.
        streamSawLive = true
        // Bind before `associateStream` runs: leaving the previous turn's id in
        // place would make it look like a new turn began and clear the replay
        // that was just drawn.
        streamTurnId = turn.id
        replayedTurnId = turn.id
        // The host's clock, not the moment this screen first saw the turn: a
        // reconnect in the middle of a long turn must not restart the count.
        if let started = turn.startedAt {
            streamStartedAt = started
        } else if streamStartedAt == nil {
            streamStartedAt = Date()
        }
        shell.perf.end(mainSpan)
    }

    /// Bind the stream to the turn it belongs to, and start a new one when the
    /// history shows a new turn running.
    private func associateStream() {
        guard let newest = shownTurns.last else { return }
        // The first turn after a send: the bubble may already be in the
        // history, or still a stand-in. Either way this is the row the stream
        // hangs under.
        // Nothing has been heard yet: the history's own running row is the
        // clock, and taking the turn over now would hide the answer without
        // having anything to put in its place.
        //
        // A turn that has just *finished* is still the turn this stream is
        // about: binding it is what gives the header its end time and keeps the
        // history from drawing the same answer underneath. Waiting for
        // `isRunning` missed exactly that case, and the header said "Completed"
        // with no duration for the rest of the screen's life.
        if streamTurnId == nil, streamStartedAt != nil, !stream.blocks.isEmpty,
           newest.isRunning || streamSawLive {
            streamTurnId = newest.id
            if streamStartedAt == nil { streamStartedAt = newest.startedAt }
            return
        }
        // A later turn while this screen is open is a later send: the blocks
        // of the turn before it belong to the history now.
        if let id = streamTurnId, id != newest.id, newest.isRunning {
            stream = TurnStream()
            streamTurnId = newest.id
            streamStartedAt = newest.startedAt ?? Date()
        }
    }

    /// The turn the stream belongs to, when the history has it.
    private var streamTurn: ConversationTurn? {
        guard let streamTurnId else { return nil }
        return shownTurns.first(where: { $0.id == streamTurnId })
    }

    /// The stream view, isolated in its own property.
    ///
    /// The type checker cannot see through this expression inline in the
    /// scroll content, and keeping it here makes its inputs explicit: the
    /// typewriter only runs for a turn this screen watched live.
    private var liveStream: some View {
        ConversationStreamView(
            sessionId: sessionId,
            stream: stream,
            turn: streamTurn,
            startedAt: streamStartedAt ?? streamTurn?.startedAt,
            endedAt: streamTurn?.endedAt,
            running: streamIsRunning,
            offline: !model.hostIsLive,
            typing: streamTypingEnabled && model.settings.values.typewriterStreaming,
            onTypingStarted: { typingBodies += 1 },
            onTypingStopped: { typingBodies = max(0, typingBodies - 1) },
            fallbackAnswer: streamFallbackAnswer,
        )
        // A new turn is a new piece of paper: the typewriter that already ran
        // must not decide that this turn's answer was typed too.
        .id(streamTurnId ?? "pending")
    }

    /// The newest turn the history still calls running.
    private var runningTurn: ConversationTurn? {
        shownTurns.last(where: { $0.isRunning })
    }

    /// Whether the live stream already ends with that turn's clock.
    private var streamOwnsRunningTail: Bool {
        showsStream && streamTurnId == runningTurn?.id
    }

    /// Whether the stream has anything to draw, including the moment between
    /// the send and the first frame.
    private var showsStream: Bool {
        guard streamStartedAt != nil else { return false }
        if streamTurnId != nil {
            // Only a stream this screen watched live may take over a turn. A
            // finished turn opened from history keeps its history row.
            guard streamSawLive || streamIsRunning else { return false }
            return !stream.blocks.isEmpty || stream.finished
        }
        // Before the host has recorded the turn, the send's own clock is the
        // only thing there is to show. It leaves with the stand-in bubble, so a
        // send that failed does not leave a clock counting nothing.
        return !outgoing.isEmpty
    }

    /// The answer the history holds for the stream's turn, when it has one.
    ///
    /// The stream usually carries it, but a host without a journal ends a turn
    /// with status lines and no body. The history's last assistant message is
    /// then the answer, and the stream draws it in the body's place.
    private var streamFallbackAnswer: String? {
        guard let turn = streamTurn ?? shownTurns.last else { return nil }
        for item in turn.steps.reversed() {
            if case .message(_, .assistant, let text, _) = item,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    /// Whether the turn is still working, from whichever side knows better.
    private var streamIsRunning: Bool {
        if stream.finished { return false }
        return streamTurn?.isRunning ?? true
    }

    /// Take the Live Activity down once the link has been gone long enough.
    ///
    /// Three seconds: a lift, a Wi-Fi handover and a relay hop all reconnect
    /// inside it, and each of them is a disconnect that was not one. After it,
    /// the card is describing a computer nobody can reach.
    private func sweepCardsForDisconnect() {
        guard stream.disconnected else {
            disconnectSince = nil
            endedCardsForDisconnect = false
            return
        }
        let now = Date()
        if disconnectSince == nil { disconnectSince = now }
        guard !endedCardsForDisconnect, let since = disconnectSince,
              now.timeIntervalSince(since) >= 3 else { return }
        endedCardsForDisconnect = true
        Task { await model.endLiveActivitiesForDisconnect() }
    }

    private func placeInitially(proxy: ScrollViewProxy) async {
        // Only a committed conversation has a bottom to place against. The
        // empty and failed terminals reveal at commit; there is nothing here
        // for them to do.
        guard !Task.isCancelled, case .placing(let generation) = placement, !shownItems.isEmpty else { return }
        // One turn of the runloop is not enough: a row exists after the
        // runloop has taken the update, and a scroll asked for before that has
        // nothing to place against.
        await settleLayout()
        guard !Task.isCancelled, placement == .placing(generation: generation) else { return }

        // The anchors have the first frame's intent; these aims are the
        // fine-tune for rows that settle their heights after it, and they must
        // not inherit an animation from whatever transaction is running -- the
        // sidebar closing is the one that used to carry the initial position.
        // Hidden content cannot be dragged away by a reader, so the whole
        // budget is the seek's.
        //
        // The first frame's anchor can land, like the long way back, on an
        // end the stack has built nothing for. Then the newest turn is staged
        // first, as it is there.
        await stageNewest(proxy: proxy) { placement == .placing(generation: generation) }
        if await seekBottom(proxy: proxy, attempts: SessionPlacementPolicy.placementAttempts, while: {
            placement == .placing(generation: generation)
        }) {
            finishInitialPlacement()
            return
        }
        // The end may be an anchor outside the lazy hierarchy. The reveal will
        // make one final aim under the cover and recover if it is still past
        // the content.
        guard !Task.isCancelled, case .placing = placement else { return }
        scheduleInitialReveal()
    }

    /// Reveal the placed conversation, once.
    private func finishInitialPlacement() {
        // A geometry tick at the bottom only says the *estimates* put the page
        // there. Schedule the reveal; the final aim runs after the rows have
        // had a chance to realize, while the cover is still opaque.
        guard !Task.isCancelled, !shownItems.isEmpty,
              placementGeometry.value?.isAtBottom(tolerance: SessionPlacementPolicy.tolerance) == true
        else { return }
        scheduleInitialReveal()
    }

    /// Ask for the one deferred reveal, if this placement still owns the page.
    private func scheduleInitialReveal() {
        guard case .placing = placement, !revealScheduled else { return }
        revealScheduled = true
        revealRequest &+= 1
    }

    /// The reveal itself: a final no-animation aim against settled rows, then
    /// show the page. Runs under the cover, so none of the aims are seen.
    private func revealWhenPlaced(proxy: ScrollViewProxy) async {
        await settleLayout()
        if ProcessInfo.processInfo.arguments.contains("-mizarSlowPlacement") {
            try? await Task.sleep(for: .milliseconds(8000))
        } else {
            try? await Task.sleep(for: .milliseconds(180))
        }
        guard !Task.isCancelled, case .placing = placement else {
            revealScheduled = false
            return
        }
        // Put a real turn under the viewport, from behind the cover. No
        // endAnchor aim: an unbuilt end is the source of the blank page.
        await stageNewest(proxy: proxy, while: {
            if case .placing = placement { return true }
            return false
        })
        guard !Task.isCancelled, case .placing = placement else {
            revealScheduled = false
            return
        }
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
        await settleLayout()
        try? await Task.sleep(for: .milliseconds(80))
        guard !Task.isCancelled, case .placing = placement else {
            revealScheduled = false
            return
        }
        withTransaction(transaction) {
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
        await settleLayout()
        await recoverIfPastContent(proxy: proxy)
        guard !Task.isCancelled, case .placing = placement else {
            revealScheduled = false
            return
        }
        if turnIndex.visible.isEmpty {
            await forceEagerAndLand(proxy: proxy)
        }
        placement = .ready
        didReachBottom = true
        revealScheduled = false
        // The page was far from the bottom by construction while it was being
        // placed. Re-derive the chrome from the geometry the page actually
        // landed at; zeroing it would hide a legitimate way-back button when
        // the anchor was wrong and the last turn sits far above the true end.
        synchroniseChromeFromGeometry()
    }


    private func synchroniseChromeFromGeometry() {
        guard let geometry = placementGeometry.value else {
            chrome.farFromBottom = false
            chrome.unseen = 0
            return
        }
        let distance = max(0, geometry.contentHeight - (geometry.visibleMaxY - geometry.bottomInset))
        chrome.farFromBottom = distance > max(320, scrollViewportHeight * 0.8)
        if !chrome.farFromBottom { chrome.unseen = 0 }
    }

    /// Arrive at the bottom after an explicit move, and keep correcting.
    ///
    /// Unlike ``holdAtBottom`` this asks no questions about the current
    /// distance or a running typewriter: the operator pressed "back to the
    /// newest", and the page must end up on it. It still stands down if a
    /// newer correction supersedes it, a jump starts, or the operator grabs
    /// the page.
    private func settleAtBottom(
        proxy: ScrollViewProxy,
        attempts: Int = SessionPlacementPolicy.explicitNavigationAttempts,
    ) {
        bottomSeek &+= 1
        let seek = bottomSeek
        Task { @MainActor in
            await settleLayout()
            await seekBottom(proxy: proxy, attempts: attempts, while: {
                bottomSeek == seek && placement == .ready && !jumping
                    && !composerAnimating && !userScrolling
            }, stopsWhenStill: true)
        }
    }

    /// Scroll to the end now, without the one-shot guard.
    ///
    /// Used by the correction that finds the page parked past the end of the
    /// content: there the question is not "has this happened before" but "get
    /// back onto the conversation".
    private func reachBottomNow(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            // One turn of the runloop, so the lazy stack has laid the rows out
            // and there is something to scroll to.
            await Task.yield()
            guard !Task.isCancelled, placement == .ready, !jumping, !composerAnimating, !userScrolling else { return }
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
    }

    /// Put the page at its newest message, and keep aiming until it is there.
    ///
    /// One aim is not an arrival. A lazy stack places what it has not built at
    /// estimated heights, so an aim at the end of the page lands where the
    /// estimate puts the end; the rows down there are then built at their real
    /// heights, the end moves, and the page is left above it -- or below it,
    /// in space nothing was drawn into. So the aim is repeated until the
    /// geometry says the page is at the bottom with the newest turn built.
    ///
    /// That converges from close by, where the estimates are few. From a long
    /// way up it does not: each aim corrects only the rows it lands on, and
    /// the end of a long conversation can be tens of thousands of points of
    /// estimate away from where the rows really end. The long way back stages
    /// the newest turn first for that reason -- see ``travelToBottom(proxy:)``.
    ///
    /// Always at the end anchor, which is outside the lazy stack. An aim at the
    /// newest turn itself, from a page that has not built it, made the stack
    /// lay out every turn on the way there: seconds of a frozen screen on a
    /// long conversation.
    ///
    /// No animation: this is a correction, and the moves are small once the
    /// first has landed.
    ///
    /// - Parameters:
    ///   - proxy: the conversation's scroll view.
    ///   - attempts: how many aims it may spend.
    ///   - wanted: whether the seek is still wanted, asked after every aim.
    /// - Returns: whether the page arrived.
    @discardableResult
    private func seekBottom(
        proxy: ScrollViewProxy,
        attempts: Int,
        while wanted: () -> Bool,
        stopsWhenStill: Bool = false,
    ) async -> Bool {
        var last: ConversationPlacementGeometry?
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        for _ in 0..<attempts {
            withTransaction(transaction) {
                proxy.scrollTo(Self.endAnchor, anchor: .bottom)
            }
            // A sleep that came back nil is a cancellation.
            guard (try? await Task.sleep(
                for: .milliseconds(SessionPlacementPolicy.placementAttemptSpacingMilliseconds),
            )) != nil,
                  !Task.isCancelled, wanted() else { return false }
            let current = placementGeometry.value
            if current?.isAtBottom(tolerance: SessionPlacementPolicy.tolerance) == true {
                return true
            }
            // An explicit arrival can be parked at the bottom already (or the
            // newest row is not realized yet) while the at-bottom test stays
            // false. Aiming again changes nothing and costs a layout; stop once
            // the geometry has stopped answering.
            if SessionPlacementPolicy.shouldStopWhenStill(
                previous: last,
                current: current,
                stopsWhenStill: stopsWhenStill,
            ) {
                return false
            }
            last = current
        }
        return false
    }

    /// Bring the newest turn into the stack and the page to it, from wherever
    /// the page is: the newest turn drawn alone first, at the top of the
    /// content, where a lazy stack always builds it; the scroll aimed at it;
    /// then the rest of the conversation put back, with the row still built
    /// and on screen, and the scroll aimed at it again.
    ///
    /// Nothing to do when the turn is already built, or for a flat list.
    ///
    /// - Parameters:
    ///   - proxy: the conversation's scroll view.
    ///   - wanted: whether the move is still wanted.
    private func stageNewest(proxy: ScrollViewProxy, while wanted: () -> Bool) async {
        // Always stage, even when the row was reported realized. "Realized"
        // can be true while the end anchor is outside the lazy hierarchy; a
        // real turn id is the only target that can be trusted to scroll.
        guard let newest = shownTurns.last?.id else { return }
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) { stagedTurn = newest }
        await settleLayout()
        // A row taller than the viewport cannot be built by aiming at its
        // bottom: the bottom is not in the lazy stack yet. Aim at its top,
        // which is the edge that exists when the row is created.
        for _ in 0..<10 where !realized.ids.contains(newest) {
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard wanted() else {
            stagedTurn = nil
            return
        }
        withTransaction(transaction) { proxy.scrollTo(newest, anchor: .top) }
        await settleLayout()
        withTransaction(transaction) {
            stagedTurn = nil
            proxy.scrollTo(newest, anchor: .bottom)
        }
        await settleLayout()
    }

    /// Keep a reader who is at the newest message there, as what is under it
    /// changes: the host's answer replacing the cached page, a new turn, an
    /// answer arriving in the last one.
    ///
    /// The size-change anchor is the first line of this and usually enough;
    /// this is the second, for the rows whose real heights arrive a frame
    /// after the change. Never while the operator is scrolling, and never for
    /// a reader who has scrolled away.
    private func holdAtBottom(proxy: ScrollViewProxy) {
        guard placement == .ready, !jumping, !composerAnimating, !userScrolling,
              chrome.distance <= Self.pinnedDistance else { return }
        bottomSeek &+= 1
        let seek = bottomSeek
        Task { @MainActor in
            await settleLayout()
            await seekBottom(
                proxy: proxy,
                attempts: SessionPlacementPolicy.bottomCorrectionAttempts,
            ) {
                bottomSeek == seek && placement == .ready && !jumping && !composerAnimating && !userScrolling
            }
        }
    }

    /// Go to a turn chosen in the index.
    ///
    /// Two ways there, and which one is right is decided by whether the
    /// conversation still has the turn built. A turn within reach is scrolled to
    /// with the same spring every other move on this screen uses. One that is
    /// not -- because a lazy stack throws away what is more than a screen or two
    /// away -- is *travelled* to, and that is the fix for a real report: a turn
    /// could be listed in the index, be tapped, and simply not be shown, because
    /// the row it named had been destroyed and a scroll to a row that does not
    /// exist goes nowhere.
    ///
    /// - Parameters:
    ///   - target: the turn to show.
    ///   - proxy: the conversation's scroll view.
    private func jump(to target: String, proxy: ScrollViewProxy) async {
        jumpGeneration &+= 1
        let generation = jumpGeneration
        // A jump still playing when this one was asked for leaves the page
        // dipped and half-way through a swap. Put it back first: the two must
        // not take turns holding the fade.
        if jumping {
            jumpFade = 1
            jumpShift = 0
            jumping = false
        }
        // A turn this screen does not hold -- an index from a session that has
        // just been replaced, or a turn whose page has not arrived. There is
        // nothing to show and nothing to say.
        guard turnIndex.turns.contains(where: { $0.id == target }) else { return }
        // Explicit navigation owns the scroll position from this point. Cancel
        // the initial bottom placement before its next awaited correction.
        placementRound += 1
        placement = .navigating
        // A beat for the card to start coming back on a phone, so the jump is
        // seen rather than finished behind it.
        try? await Task.sleep(for: .milliseconds(sizeClass == .regular ? 0 : 140))
        guard isCurrentJump(generation) else { return }

        let anchor = UnitPoint(x: 0.5, y: 0.08)
        guard turnIndex.travels(to: target) else {
            withMizarAnimation(.mizarSmooth) {
                proxy.scrollTo(target, anchor: anchor)
            }
            try? await Task.sleep(for: .milliseconds(320))
            guard isCurrentJump(generation) else { return }
            turnIndex.glow(target)
            return
        }
        await jumpDirectly(to: target, anchor: anchor, proxy: proxy, generation: generation)
    }

    /// A far turn jump that arrives instead of travelling.
    ///
    /// The staging is the same as the old travel -- a row outside the lazy
    /// stack cannot be scrolled to, so the target is drawn alone first -- but
    /// there is no long fade, no directional shift and no page travelling
    /// through the turns. A short fade covers the swap; the operator sees the
    /// turn, not the journey.
    private func jumpDirectly(
        to target: String,
        anchor: UnitPoint,
        proxy: ScrollViewProxy,
        generation: Int,
    ) async {
        jumping = true
        jumpShift = 0
        // Fast enough to hide the swap, slow enough not to blink.
        withAnimation(Motion.pick(.easeOut(duration: 0.06))) {
            jumpFade = 0.05
        }
        try? await Task.sleep(for: .milliseconds(70))
        guard isCurrentJump(generation) else {
            abortJump()
            return
        }

        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) { stagedTurn = target }
        await settleLayout()
        guard isCurrentJump(generation) else {
            stagedTurn = nil
            abortJump()
            return
        }
        withTransaction(transaction) {
            proxy.scrollTo(target, anchor: .top)
        }
        await settleLayout()
        guard isCurrentJump(generation) else {
            stagedTurn = nil
            abortJump()
            return
        }
        withTransaction(transaction) {
            stagedTurn = nil
            proxy.scrollTo(target, anchor: anchor)
        }
        await settleLayout()
        guard isCurrentJump(generation) else {
            abortJump()
            return
        }
        withTransaction(transaction) {
            proxy.scrollTo(target, anchor: anchor)
        }
        withAnimation(Motion.pick(.easeIn(duration: 0.12))) {
            jumpFade = 1
        }
        turnIndex.glow(target)
        try? await Task.sleep(for: .milliseconds(120))
        jumping = false
        await correctJumpLanding(to: target, anchor: anchor, proxy: proxy, generation: generation)
        await recoverIfPastContent(proxy: proxy)
    }

    /// Undo a jump that was overtaken before it could land.
    ///
    /// Every early exit from ``travel(to:anchor:proxy:generation:)`` has to put
    /// the page back the way it found it. The dimming and the shift are what
    /// make the jump read as travel, and a jump that never lands must not leave
    /// them behind: an eight-percent-opacity conversation is a screen that
    /// answers to nothing, and the operator has no way to know a tap was
    /// overtaken.
    private func abortJump() {
        jumping = false
        withAnimation(Motion.pick(.easeOut(duration: 0.18))) {
            jumpFade = 1
            jumpShift = 0
        }
    }

    /// The long way: dip the page, put the turn back in the conversation, jump
    /// with no animation at all, and come back up with the turn under the eye.
    ///
    /// The order is the whole trick. A row that is not in the hierarchy cannot be
    /// scrolled to, so the turn asked for is drawn *alone* first -- at the top of
    /// the content, where a lazy stack always builds it, whatever the offset --
    /// and only then is the scroll asked for. The rest of the conversation comes
    /// back in the same update as the final scroll, while the row is still built
    /// and still on screen, so the anchor holds as everything above it is put
    /// back. The neighbours the operator is most likely to flip to next are the
    /// two turns drawn with it; everything beyond them is the lazy stack's own
    /// business, exactly as it is anywhere else in the conversation.
    ///
    /// - Parameters:
    ///   - target: the turn to show.
    ///   - anchor: where the turn should sit once it is there.
    ///   - proxy: the conversation's scroll view.
    ///   - generation: which jump this is, so a later tap takes over cleanly.
    private func travel(
        to target: String,
        anchor: UnitPoint,
        proxy: ScrollViewProxy,
        generation: Int,
    ) async {
        // Which way the page would have gone, so the dip carries it: a turn
        // above the operator brings the content down, as scrolling up does.
        let direction = turnIndex.direction(to: target)
        jumping = true
        // Fast enough that the page is gone before the swap below, slow enough
        // to read as leaving rather than as blinking.
        withAnimation(Motion.pick(.easeIn(duration: 0.1))) {
            jumpFade = 0.08
            jumpShift = Motion.reduced ? 0 : direction * 30
        }
        try? await Task.sleep(for: .milliseconds(140))
        guard isCurrentJump(generation) else {
            // Somebody else owns the page now. Give the dimming back before
            // leaving: this returned with `jumpFade` still at eight percent,
            // and a conversation at eight percent opacity with a shifted
            // content offset is a screen that looks frozen -- which is exactly
            // how "tapping a turn sometimes freezes the app" was reported.
            abortJump()
            return
        }

        stagedTurn = target
        await settleLayout()
        guard isCurrentJump(generation) else {
            stagedTurn = nil
            abortJump()
            return
        }
        proxy.scrollTo(target, anchor: .top)

        // The conversation back, and the scroll re-aimed in the same update:
        // the row is built and on screen at this instant, so the anchor holds
        // while the turns above it are put back.
        await settleLayout()
        stagedTurn = nil
        proxy.scrollTo(target, anchor: anchor)
        await settleLayout()
        // A second aim, for the update the first one may have raced. Harmless
        // when the first landed: it is the position the view is already at.
        proxy.scrollTo(target, anchor: anchor)

        // Arriving from the far side, so the dip reads as travel rather than as
        // a screen that blinked.
        jumpShift = Motion.reduced ? 0 : -direction * 18
        withAnimation(Motion.pick(.mizarSmooth)) {
            jumpFade = 1
            jumpShift = 0
        }
        turnIndex.glow(target)
        try? await Task.sleep(for: .milliseconds(220))
        jumping = false
        // And then make sure it really is there. Putting the conversation back
        // moves the rows above the target from estimates to real heights, and a
        // row that is a screen tall can move the anchor by more than the
        // screenful it was aimed at -- the page ends up above the turn, in the
        // space the stack had not drawn yet. A few aims at the same row, once
        // the layout has stopped moving, is what puts it under the eye.
        await correctJumpLanding(to: target, anchor: anchor, proxy: proxy, generation: generation)
    }

    /// Aim at a turn again until the page is showing it.
    ///
    /// Only for the jump that is still current, and only a handful of times: a
    /// row that will not settle is a row that is still being built, and the
    /// conversation's own bottom correction will pick it up from there.
    ///
    /// - Parameters:
    ///   - target: the turn that should be on screen.
    ///   - anchor: where it should sit.
    ///   - proxy: the conversation's scroll view.
    ///   - generation: which jump this is.
    private func correctJumpLanding(
        to target: String,
        anchor: UnitPoint,
        proxy: ScrollViewProxy,
        generation: Int,
    ) async {
        for _ in 0..<SessionPlacementPolicy.jumpCorrectionAttempts {
            guard isCurrentJump(generation), !userScrolling else { return }
            if turnIndex.visible.contains(target) { return }
            var transaction = Transaction()
            transaction.animation = nil
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo(target, anchor: anchor)
            }
            await settleLayout()
        }
    }

    /// The last turn that can draw anything, preferred over a bare anchor.
    private var lastReadableTurnId: String? {
        if let turn = shownTurns.last(where: { !$0.items.isEmpty }) { return turn.id }
        if let turn = shownTurns.last { return turn.id }
        // A flat conversation has no turns to name; its rows are the items.
        return shownItems.last?.id
    }

    /// If the viewport is past the content, put it back on a real turn.
    ///
    /// This is geometry, not `TurnIndex.visible`: on a real cached page the
    /// visibility callbacks can stay empty even while rows are on screen, and a
    /// recovery based on that set scrolled a correct landing back to the top.
    /// The viewport is blank only when it does not intersect the content
    /// rectangle at all.
    private func recoverIfPastContent(proxy: ScrollViewProxy) async {
        for _ in 0..<SessionPlacementPolicy.pastContentRecoveryAttempts {
            await settleLayout()
            try? await Task.sleep(
                for: .milliseconds(SessionPlacementPolicy.pastContentRecoverySpacingMilliseconds),
            )
            guard let geometry = placementGeometry.value else { return }
            guard SessionPlacementPolicy.needsPastContentRecovery(geometry) else { return }
            guard let target = lastReadableTurnId else { return }
            var transaction = Transaction()
            transaction.animation = nil
            transaction.disablesAnimations = true
            withTransaction(transaction) { stagedTurn = target }
            await settleLayout()
            guard !Task.isCancelled else {
                stagedTurn = nil
                return
            }
            withTransaction(transaction) {
                proxy.scrollTo(target, anchor: .top)
            }
            await settleLayout()
            guard !Task.isCancelled else {
                stagedTurn = nil
                return
            }
            withTransaction(transaction) {
                stagedTurn = nil
                proxy.scrollTo(target, anchor: .bottom)
            }
            await settleLayout()
        }
    }

    /// Rebuild this page eagerly and put the true end under the viewport.
    ///
    /// `TurnIndex.visible` is only a hint: it can be empty on a page that is
    /// fine. The cost of being wrong is an eager page; the cost of not
    /// rebuilding is the blank conversation that a jump or a switch left
    /// behind. The final aim runs after the eager rows exist.
    private func forceEagerAndLand(proxy: ScrollViewProxy) async {
        guard !forceEager else { return }
        // Eager layout is only a recovery for a page small enough to afford it.
        // On the long page it would build every turn and block the main thread.
        let rows = shownTurns.isEmpty
            ? shownItems.count
            : shownTurns.reduce(0) { $0 + $1.items.count }
        guard SessionPlacementPolicy.shouldForceEager(rowCount: rows) else { return }
        forceEager = true
        await settleLayout()
        try? await Task.sleep(for: .milliseconds(120))
        var transaction = Transaction()
        transaction.animation = nil
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(Self.endAnchor, anchor: .bottom)
        }
        await settleLayout()
    }

    /// Let the lazy stack build and lay out what it was just given.
    /// Let the lazy stack build and lay out what it was just given.
    ///
    /// A scheduler yield is not enough: a row exists after the runloop has taken
    /// the update, and a `scrollTo` asked for before that turn has nothing to
    /// place.
    private func settleLayout() async {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(16))
    }

    /// Whether a jump is still the one the operator is waiting for.
    private func isCurrentJump(_ generation: Int) -> Bool {
        jumpGeneration == generation
    }

    /// Reload the conversation after a send, allowing for the host's lag.
    ///
    /// The host accepts a prompt and records it a moment later, so reading the
    /// log once straight after a send returns a page without the message in it.
    /// Before this, a sent message simply did not appear until the operator
    /// pulled to refresh -- the send worked, the screen did not say so. Found by
    /// a smoke assertion that counts the message in the log rather than trusting
    /// the `accepted` flag.
    ///
    /// Through the same gate as ``reload()``, and that is not tidiness. This was
    /// a second load of the same session on the same socket, started from outside
    /// the gate: send a message while the screen is reloading -- one tap on a
    /// screen that reloads on appearance, on a return to the foreground and on a
    /// pull -- and the pair interleaves exactly as ``reload()`` documents, each
    /// one's failed request reconnecting out from under the other.
    ///
    /// - Parameter sent: the text that was accepted.
    private func refreshAfterSend(_ sent: String) async {
        for _ in 0..<8 {
            // Claimed rather than merely waited for. Waiting and then reading
            // leaves a window in which the reload this waited for can start, and
            // that window is the whole bug.
            guard await takeConversationReadLock() else { return }
            // Synced rather than merely read. `conversation(for:)` returns the
            // flat list, and the screen draws *turns* whenever the host gave
            // turn numbers -- so a message that arrived only in the flat list
            // was a message that did not appear. It went unnoticed because the
            // stored conversation, from a previous visit, happened to contain an
            // equivalent prompt: pull-to-refresh fixed it, and a fresh install
            // did not need fixing.
            // Only a page with something in it replaces what is on screen: a
            // sync that failed returns an empty list, and assigning that over a
            // conversation the operator is reading is the same erasure this
            // screen just stopped doing to its figures.
            let synced = await model.syncConversation(for: sessionId)
            conversationLoads -= 1
            let cached = await model.cachedConversation(for: sessionId)
            withMizarAnimation(.mizarSmooth) {
                if !synced.items.isEmpty {
                    items = synced.items
                    conversationSessionId = sessionId
                }
                if let cached {
                    show(turns: cached.turns ?? [])
                }
            }
            // The page carries the context figure on every refresh, so the
            // bar's occupancy ring and its popover move with the turn instead
            // of waiting for the next full load. Put it up whether or not the
            // sent text has landed yet: the figure is this reply's, and the
            // send poll is the first refresh that runs after a prompt.
            if let frame = synced.stats {
                stats = frame
                statsSessionId = sessionId
            }
            let arrived = shownItems.contains { item in
                if case .message(_, .user, let text, _) = item { return text == sent }
                return false
            }
            if arrived {
                // What was just typed is at the bottom, and a sent message that
                // lands below the fold reads as a send that did not happen.
                settle(sent)
                newMessageArrived += 1
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        // Not read back in time. The host has it -- it said so -- and the next
        // read will draw it; the stand-in does not get to stay as if it were
        // the record.
        withMizarAnimation(.mizarSmooth) { settle(sent) }
    }

    /// Refresh the conversation rows on a running-poll tick.
    ///
    /// The model's tick has already re-read the session list; this is the screen
    /// taking the second half of it. Only the conversation page is fetched, and
    /// that page also carries the current context figure -- so a tick costs one
    /// conversation page, never an extra stats read, and the occupancy ring and
    /// its breakdown still move with the running turn.
    ///
    /// **Skipped, not queued.** A load already in flight owns the socket, and a
    /// tick that joined a queue behind it would be a second load stacked on the
    /// one the queue was for. The next tick asks again in ten seconds; a dropped
    /// tick is a delay, and a stacked one is the interleaved pair ``reload()``
    /// describes.
    private func refreshConversationForRunningPoll() async {
        guard scenePhase == .active,
              !reloading,
              !model.isSyncing,
              model.selectedSessionId == sessionId,
              // A drawer mid-flight owns the frames; this tick is skipped
              // like any busy one, and the next asks again.
              !shell.isDragging,
              !shell.isSettling,
              claimConversationReadIfIdle()
        else { return }
        defer { conversationLoads -= 1 }
        let generation = shell.perf.generation
        let waitSpan = shell.perf.begin("drawer.running.wait")
        // Through the cache, like every other read of this conversation: the
        // turns are what the screen draws, and they are written beside the page
        // by `syncConversation`.
        let synced = await model.syncConversation(for: sessionId)
        let cached = await model.cachedConversation(for: sessionId)
        shell.perf.end(waitSpan)
        noteDrawerPerf("drawer.running.result", generation: generation)
        // The same rule `reload()` and the poll after a send follow: only a page
        // that came back may replace one already on screen. Animated, because
        // this is the moment a running turn becomes a finished one and its
        // answer rises into place.
        let mainSpan = shell.perf.begin("drawer.running.main")
        withMizarAnimation(.mizarSmooth) {
            if !synced.items.isEmpty {
                items = synced.items
                conversationSessionId = sessionId
            }
            if let cached {
                show(turns: cached.turns ?? [])
            }
        }
        // The context figure above the composer, from the same page. This is the
        // tick that keeps it live while a turn runs: the token-meter projection
        // moves with every model request, and the page carries the current
        // occupancy rather than a figure frozen at the last full load.
        if let frame = synced.stats {
            stats = frame
            statsSessionId = sessionId
        }
        shell.perf.end(mainSpan)
    }

    /// Draw a corrected body the model has already proven durable.
    ///
    /// No request is made. The model's completion says this phone's own cache
    /// holds the exact catalog revision, so the refresh is one local read. The
    /// snapshot taken when the proof arrived and the completion's own identity
    /// are checked before and after that read, so a network or stream answer
    /// that landed in between wins: an async local read may never overwrite a
    /// newer live view.
    ///
    /// - Parameters:
    ///   - completion: the proof the page's observation delivered.
    ///   - started: what the page was drawing when the proof arrived.
    private func applyCompletedContentRevision(
        _ completion: AppModel.ContentRevisionCompletion,
        since started: ConversationSnapshot,
    ) async {
        guard !isHistoricalSession,
              model.selectedSessionId == sessionId,
              model.contentRevisionCompletion(for: sessionId) == completion,
              conversationSnapshot == started
        else { return }
        guard let cached = await model.cachedConversation(for: sessionId),
              !cached.items.isEmpty
        else { return }
        guard !Task.isCancelled,
              !isHistoricalSession,
              model.selectedSessionId == sessionId,
              model.contentRevisionCompletion(for: sessionId) == completion,
              cached.contentRevision == completion.revision,
              conversationSnapshot == started
        else { return }
        withMizarAnimation(.mizarSmooth) {
            items = cached.items
            if let frame = cached.stats {
                stats = frame
                statsSessionId = sessionId
            }
            show(turns: cached.turns ?? [])
            loadingConversation = false
        }
        // A page that had nothing yet is placed from this first content, the
        // same way `load()` places the cache it finds. A page already placed
        // keeps its position: a correction replaces text, it does not move the
        // reader.
        if placement == .waitingForContent {
            beginInitialPlacementIfNeeded()
        }
    }

    /// Take the conversation read lock only if it is free.
    ///
    /// The poll's half of the gate. ``takeConversationReadLock()`` waits, which
    /// is right for the poll after a send -- its whole job is to see the sent
    /// message arrive -- and wrong for a tick that comes round again in ten
    /// seconds: waiting here would make the tick a queued second load, and
    /// skipping later is indistinguishable from never having tried.
    ///
    /// - Returns: whether the lock was taken. The caller must release it.
    private func claimConversationReadIfIdle() -> Bool {
        guard conversationLoads == 0 else { return false }
        conversationLoads += 1
        return true
    }

    /// Take the conversation read lock, waiting for whoever holds it.
    ///
    /// Two callers, one lock. `reload()` runs on appearance, on a return to the
    /// foreground and on a pull; this poll runs after every send. Both are loops,
    /// and a loop that checks "is anyone reading" and then starts reading is not
    /// exclusion -- two of them can check before either has started. The claim is
    /// this one method: a single `MainActor` step that decides and increments
    /// together, which is the only place either caller may start from.
    ///
    /// Bounded, because a read that never comes back must not leave a send's
    /// refresh waiting for ever. After the deadline it takes the lock anyway:
    /// its own reads then fail on their own terms, which is a worse answer than
    /// waiting but a better one than a poll that never runs again.
    ///
    /// - Returns: whether the lock was taken. `false` only when the task was
    ///   cancelled while waiting -- the screen is going away and there is nothing
    ///   left to refresh. A caller that gets `false` must not release the lock:
    ///   it never took it, and decrementing here is how a counter-style lock ends
    ///   up negative and stops excluding anybody.
    private func takeConversationReadLock() async -> Bool {
        while conversationLoads > 0 {
            // The yields come first and only once: SwiftUI starts a reload in a
            // Task, and a claim made before that Task has run would see an idle
            // screen and start the second read this exists to prevent.
            await Task.yield()
            await Task.yield()
            guard conversationLoads > 0 else { break }
            let waitedLongEnough = ContinuousClock.now.advanced(by: .seconds(20))
            // One sleep at a time, with the deadline re-measured: the lock is
            // held for the length of a network round trip, and giving up on a
            // slow computer while it is about to release would be a second reader
            // rather than a patient one.
            while conversationLoads > 0, ContinuousClock.now < waitedLongEnough {
                // Cancellation is the session going away, and there is nothing
                // left to refresh when it has.
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return false }
            }
        }
        conversationLoads += 1
        return true
    }

    // MARK: - The typewriter's gate

    /// How long after a turn finished its answer may still be typed.
    ///
    /// The reveal stands in for a voice that has just finished talking, so it
    /// plays only while the answer is fresh: a session viewed within a minute
    /// of the turn completing plays it; a session opened later is a record
    /// being read, and records appear as records -- instantly. Typing an answer
    /// that finished hours ago presents a turn long over as one that finished
    /// while you watched, and that is the lie this window closes.
    private static let typewriterFreshness: TimeInterval = 60

    /// The answer currently being typed, if any.
    ///
    /// Only the newest answer can be typed, and only while it is fresh: its own
    /// timestamp -- the host's record of when the turn ended -- has to be within
    /// ``typewriterFreshness`` of now. Freshness is read off the answer, not off
    /// what this phone has fetched: a page pulled in just now can be carrying
    /// an answer that finished last night, and that answer is history.
    ///
    /// The decision freezes the moment the row draws: the answer is recorded as
    /// started (``noteAnswerTypingStarted``), so a later redraw or the minute
    /// running out cannot turn a voice back into history, and a row that first
    /// appears after the minute is simply the message, whole.
    ///
    /// Reduce Motion is the one switch that turns the reveal off entirely: a
    /// reader who asked for less motion gets the answer, not a slower one.
    private var typingAnswerId: String? {
        guard !reduceMotion, model.settings.values.typewriterStreaming else { return nil }
        guard let newest = shownItems.last(where: { item in
            if case .message(_, .assistant, _, _) = item { return true }
            return false
        }), !settledAnswerIds.contains(newest.id),
            Self.previewTypesNewestAnswer
                || Date().timeIntervalSince(newest.at) <= Self.typewriterFreshness
        else { return nil }
        return newest.id
    }

    /// Record that an answer's reveal has begun.
    ///
    /// Called from the row before its first character. From here on the answer
    /// is drawn by the typewriter's own state, so a parent redraw cannot restart
    /// it, and a row rebuilt after scrolling cannot start it again.
    ///
    /// - Parameter answerId: the item id of the answer being typed.
    private func noteAnswerTypingStarted(_ answerId: String) {
        settledAnswerIds.insert(answerId)
    }

    /// Whether the Debug launch argument asked for the effect on open.
    ///
    /// The demo replays the newest answer whatever its age -- the point is to
    /// watch (and capture) the reveal without waiting for a live turn to
    /// finish -- so the gate skips the freshness check for it.
    private static var previewTypesNewestAnswer: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-mizarTypewriterDemo")
        #else
        false
        #endif
    }

    /// Re-read the figures the toolbar is drawn from, after the permission
    /// picker has been used.
    ///
    /// The switch itself is local by the time the call returns -- the app keeps
    /// the accepted preset and the cache holds the newer frame -- but the frame
    /// on screen is the one read before the popover opened. Reading the cache
    /// again is one local read with no request behind it, so the shield is right
    /// without the screen fetching the whole session over again.
    private func refreshStatsFromCache() async {
        guard let known = await model.cachedStats(for: sessionId) else { return }
        stats = known
        statsSessionId = sessionId
    }

    /// Refresh everything the screen shows.
    ///
    /// Not re-entrant, and that is load-bearing rather than tidy. Three things
    /// call this -- the screen appearing, the app returning to the foreground,
    /// and a pull-to-refresh -- and they overlap freely. Two overlapping loads
    /// interleave on one socket: the first one's failed request reconnects,
    /// which replaces the connection the second one is using, whose request then
    /// fails too and reconnects again.
    ///
    /// Measured from the host's side, that pair sustained itself: a fresh
    /// WebSocket every few seconds, each one re-downloading the same 244 KB
    /// page, `session.stats` printing twice for every `session.messages`, and no
    /// answer ever settling on screen. Every request the computer received was
    /// answered correctly, which is why this looked like "cannot connect" while
    /// the connection was in fact fine.
    private func reload(refreshDirectory: Bool = false) async {
        if isHistoricalSession {
            if reloading { return }
            reloading = true
            defer { reloading = false }
            await loadHistoricalCache()
            return
        }
        if reloading {
            // Remembered rather than dropped. The guard has to exist -- two
            // loads interleaving on one socket is what produced a fresh
            // WebSocket every few seconds -- but a request that arrived while
            // one was running used to be discarded, which is a screen that
            // ignores the operator asking it to refresh.
            reloadWanted = true
            return
        }
        reloading = true
        defer { reloading = false }

        if refreshDirectory {
            // The toolbar and the pull ask for the directory as well as this
            // page. A computer without session.catalog only reports an archive
            // by omitting the row, and this is one of the refreshes an operator
            // uses to ask for that answer.
            await model.refreshSessions()
            if isHistoricalSession {
                await loadHistoricalCache()
                return
            }
        }

        var landed = await load()
        // A read that did not land, on a connection that is up, is worth asking
        // about again -- twice more, and the second attempt is the one that
        // matters most.
        //
        // The first request after a launch lands while the socket is still
        // settling; a reconnect holds `connection` at nil for anything from a
        // second to ten, and a read asked for during that window fails without
        // the host ever hearing about it. This screen used to have one retry
        // conditioned on the figures being *blank*, and the figures are no longer
        // blanked by a failure (see `load`), so the condition follows what the
        // reads actually did rather than what is drawn. A failure with the
        // connection down is a different thing and is left alone -- `reconnect`
        // is already working on it.
        for _ in 0..<2 where model.phase == .ready && !landed {
            try? await Task.sleep(for: .milliseconds(700))
            landed = await load()
        }
        while reloadWanted {
            reloadWanted = false
            await load()
        }
        if await model.refreshCompactionHistory(for: sessionId),
           let cached = await model.cachedConversation(for: sessionId) {
            items = cached.items
            show(turns: cached.turns ?? [])
            if let frame = cached.stats {
                stats = frame
                statsSessionId = sessionId
            }
        }
        // A manual refresh is also the operator asking "where is this turn
        // now". `load()` refreshes the history and stats, but the live body
        // comes from the state journal; if the state channel has gone quiet,
        // reading only the page leaves the old "calling a tool" body on screen.
        // Replaying the in-flight journal is what a fresh launch does, so a
        // refresh now gets the same answer without relaunching the app.
        if shownTurns.last?.isRunning == true || (!stream.finished && streamStartedAt != nil) {
            await replayTurnInFlight()
        }
        // Out of attempts with nothing ever committed: the page has its
        // terminal state. A session that answered with nothing settled as
        // empty inside `load()`; this is the read that never came back, and
        // the failure card is the content -- a message area held transparent
        // for ever is the one answer that is never right.
        settleUnplacedWithoutContent()
        // The turn is over, and a goal that was running a moment ago may now
        // have completed a step. Read once more at the end of the refresh, and
        // again only write what arrived.
        if let frame = await model.fetchGoalPlan(for: sessionId) {
            goalPlan.apply(frame)
        }
        // History and the settings revision are different reads. "Check again"
        // and a pull to refresh have to ask for the revision, or a session that
        // opened before the computer answered stays on the unknown-support row.
        await model.refreshSelectedSessionAuthority()
    }

    /// One pass over everything this screen draws.
    ///
    /// Writes only what a read actually produced, and that rule is the whole
    /// point of this function. Every value here was assigned unconditionally
    /// once, so a read that failed -- or a socket that answered nothing while it
    /// was reconnecting -- took the title, the model and the context figure off
    /// the screen together, having drawn them from the cache a moment earlier.
    /// Reported exactly that way: "刚点进去一个会话，然后该会话的标题、正在使用的
    /// 模型、上下文用量显示全部消失", repaired by leaving the session and coming
    /// back. A screen that has an answer and loses it is worse than one that
    /// never had it.
    ///
    /// One pass holds ``conversationLoads`` for the whole of its conversation
    /// read, so the poll after a send cannot read the same session alongside it.
    /// Claimed through ``takeConversationReadLock()`` rather than by incrementing
    /// here, and released by the `defer` below so that an early return cannot
    /// leave it held -- a leaked lock is a screen that never loads again.
    ///
    /// - Returns: whether every read landed. The caller asks again when one did
    ///   not -- a failure is not fatal here, it just is not an answer.
    @discardableResult
    private func load() async -> Bool {
        if isHistoricalSession {
            await loadHistoricalCache()
            return conversationSessionId == sessionId
        }
        // Claimed, not re-checked: the one place either caller may start from,
        // and it is a single step so that two callers cannot both see an idle
        // screen before either of them starts. `false` is the screen being torn
        // down, and a `defer` below is only installed once the lock is held.
        guard await takeConversationReadLock() else { return false }
        defer { conversationLoads -= 1 }
        loading = true
        loadingConversation = true
        // The phone's own copy first. It is instant, it is there when the
        // network is not, and the fetch below replaces it when it lands.
        if let cached = await model.cachedConversation(for: sessionId), !cached.items.isEmpty {
            items = cached.items
            show(turns: cached.turns ?? [])
            loadingConversation = false
            // The first frame's source, and the placement's trigger: the
            // message area is gated from here until the geometry says the
            // newest turn is in view.
            beginInitialPlacementIfNeeded()
        }
        // The process text relay letters carried, read beside the history it
        // belongs to. A turn that only ever arrived as a letter is already in
        // the cache read above; this is the narration for turns the history
        // also had, and it changes nothing about their answers.
        stashProcess = await model.stashedProcess(for: sessionId)
        // The last known figures, drawn before the network is asked. Without
        // this the bar was blank until a read came back, and stayed blank
        // whenever one did not -- the model name and the context percentage
        // appeared and disappeared from one visit to the next.
        if let known = await model.cachedStats(for: sessionId) {
            stats = known
            statsSessionId = sessionId
        }
        // One after the other, deliberately. The two reads are independent, and
        // they were run together once -- which is how one dropped request became
        // two overlapping loads over a single socket, each reconnecting out from
        // under the other. They share one connection, so they take it in turn.
        let freshStats = await model.stats(for: sessionId)
        // `statsError` is how a *read* is told apart from a session that has no
        // usage yet: both come back as no frame, and only the first is worth
        // asking about again.
        let statsLanded = model.statsError == nil
        if let freshStats {
            stats = freshStats
            statsSessionId = sessionId
        }
        // Synced rather than merely read: the result is folded into the cache,
        // so what is on screen and what is on disk are the same thing.
        let conversationResult = await model.syncConversation(for: sessionId)
        // The page's context figure landed after the stats read above and comes
        // from the same read that named the page's cut, so it is the fresher of
        // the two -- and it arrives even when the stats read did not.
        if let frame = conversationResult.stats {
            stats = frame
            statsSessionId = sessionId
        }
        // The session's goal and plan. Written only when an answer arrived: a
        // computer that is too old to answer, a dropped socket and a session
        // with no goal all come back as `nil`, and none of them is a reason to
        // take cards off a screen that already drew them.
        if let frame = await model.fetchGoalPlan(for: sessionId) {
            goalPlan.apply(frame)
        }
        // Only replace what is on screen when there is something to replace it
        // with. A read that failed returns the cache rather than nothing, but a
        // cache can be empty on a first visit -- and assigning that over a
        // populated screen is what "pull to refresh loses my history" was.
        let fresh = conversationResult.items
        if !fresh.isEmpty {
            let oldNewest = items.last?.id
            items = fresh
            conversationSessionId = sessionId
            // The host's answer is also a first frame's source: with no cache
            // this is the first content the page has, and the placement runs
            // against it exactly as it does against the cached copy.
            beginInitialPlacementIfNeeded()
            // The host replacing the cached copy after the cache was placed is
            // a different page: the scroll offset can reset to the top, and a
            // `.ready` placement will not re-run. Re-arm it while the operator
            // has not taken the page; a reader who scrolled is left alone.
            // Only a page whose newest message actually moved needs the
            // first-frame placement again. Re-arming on every successful
            // incremental refresh made a cached long session run its whole
            // aim/fade sequence twice on open.
            if SessionPlacementPolicy.shouldRearmAfterRefresh(
                placement: placement,
                userHasScrolled: userHasScrolled,
                oldNewest: oldNewest,
                newNewest: fresh.last?.id,
            ) {
                placementRound += 1
                placement = .placing(generation: placementRound)
            }
        }
        // The cache again, for the turns: the page was just folded into it.
        //
        // Read and written together with the tag, and that is not tidiness. A
        // page and its grouping are one answer: assigning session B's page while
        // `turns` still holds session A's -- which a failed cache read here used
        // to do -- draws A's rows under B, a conversation that never existed.
        // When the cache does not answer, keep the grouping only if it is
        // already this session's, and drop it if it belongs to another.
        if let cached = await model.cachedConversation(for: sessionId) {
            show(turns: cached.turns ?? [])
        } else if conversationSessionId != sessionId {
            turns = []
        }
        loading = false
        loadingConversation = false
        await model.refreshInteractions()
        // A read that answered with nothing is an empty session, and that is
        // an answer: the empty state is the content, and it is settled here
        // rather than after the retries -- an empty session should not wait
        // for a load that has already replied.
        //
        // A read that *failed* says nothing either way yet: `reload()` asks
        // again, and settles this page only once it has run out of attempts.
        // Showing the failure card on the first failure would flash it over
        // a session that answers a moment later.
        if model.conversationError == nil {
            settleUnplacedWithoutContent()
        }
        // The conversation counts as landed only when this session is the one
        // drawn: an empty page for a session nobody has typed into yet is an
        // answer, but an empty page on a screen showing another session's rows
        // means the read did not arrive.
        return statsLanded && conversationSessionId == sessionId
    }

    /// Load the page and figures a historical row already stores on this phone.
    private func loadHistoricalCache() async {
        guard await takeConversationReadLock() else { return }
        defer { conversationLoads -= 1 }
        loading = true
        loadingConversation = true
        if let cached = await model.cachedConversation(for: sessionId) {
            items = cached.items
            conversationSessionId = sessionId
            show(turns: cached.turns ?? [])
            loadingConversation = cached.items.isEmpty
            if !cached.items.isEmpty {
                beginInitialPlacementIfNeeded()
            }
        }
        stashProcess = await model.stashedProcess(for: sessionId)
        if let known = await model.cachedStats(for: sessionId) {
            stats = known
            statsSessionId = sessionId
        }
        loading = false
        loadingConversation = false
        settleUnplacedWithoutContent()
    }
}

private extension ConversationTurn {
    var readOnlyHistoricalCopy: Self {
        Self(
            turn: turn,
            prompts: prompts,
            steps: steps,
            stepCount: stepCount,
            startedAt: startedAt,
            endedAt: endedAt,
            endedReason: endedReason,
            firstSeq: firstSeq,
            endInferred: endInferred,
            lastTurn: lastTurn,
            endSeq: endSeq,
            tokenUsage: tokenUsage,
            branchUnavailable: true,
            deliverables: deliverables,
        )
    }
}

/// The end of a conversation, as something `onChange` can watch.
private struct NewestContent: Equatable {
    var turn: String?
    var steps: Int
    var item: String?
}

/// The conversation a page was drawing when a local correction's read began.
///
/// One value so the post-read check is one comparison: anything a network or
/// stream answer changed makes it differ, and the local read is discarded.
private struct ConversationSnapshot: Equatable, Sendable {
    var sessionId: String
    var conversationSessionId: String?
    var items: [ConversationItem]
    var turns: [ConversationTurn]
    var stats: SessionStatsFrame?
    var statsSessionId: String?
    var stream: TurnStream
    var streamTurnId: String?
    var streamStartedAt: Date?
}

/// One round of initial placement, as something a `.task(id:)` can watch.
///
/// The session is in the key as well as the round: the shell already keys the
/// page per session, and a key that names the session makes the placement task
/// one the page's own lifetime owns -- cancelled when the page leaves, rather
/// than a saved handle somebody has to remember to release.
private struct PlacementKey: Equatable {
    var sessionId: String
    var round: Int
}

/// The facts a working-tree read depends on, as something `.task(id:)` watches.
///
/// A sleeping tick that wakes up against a page that has gone away, a socket
/// that has dropped or a phone that has gone into the background is a request
/// nobody asked for. Putting the facts in the key is what cancels it instead of
/// letting it finish and be thrown away.
private struct WorkspaceGitWatch: Equatable {
    var sessionId: String
    var epoch: Int
    var active: Bool
    var connected: Bool
    var local: Bool
    var historical: Bool
}

/// Which page, on which connection, a set of Git figures belongs to.
private struct WorkspaceGitTag: Equatable {
    var sessionId: String
    var epoch: Int
}

/// Acceptance uses valid measured geometry, never an unmeasured default zero.
/// The floating way-back button, observing only its own chrome.
///
/// The parent must not read `chrome`: if it did, every threshold crossing would
/// rebuild the conversation body, which is the hitch this object exists to
/// avoid.
private struct JumpToLatestChrome: View {
    let chrome: ScrollChrome
    let isAvailable: Bool
    let action: () -> Void

    var body: some View {
        if isAvailable, chrome.farFromBottom {
            JumpToLatest(unseen: chrome.unseen, action: action)
                .frame(maxWidth: .infinity, alignment: .center)
                .transition(.pop)
                .animation(.mizarSmooth, value: chrome.farFromBottom)
        }
    }
}
