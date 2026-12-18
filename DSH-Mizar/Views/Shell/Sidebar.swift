//
//  Sidebar.swift
//  DSH-Mizar
//
//  The computer's sessions, grouped the way DSH groups them.
//
//  Top to bottom: the computer's name and a refresh, the agent, a search field
//  with the new-session button, then one row per workspace. Workspaces start folded -- a list of five
//  workspaces each holding a dozen sessions is not a list anybody can read --
//  and open with a tap, their sessions rising into place one after another. The
//  workspace holding the session on screen opens by itself, so the operator can
//  always see where they are.
//
//  The shape mirrors the computer's own sidebar because that is what the operator is
//  looking at when they reach for their phone, and a phone that arranges the
//  same sessions differently is a second thing to learn.
//
//  Subagents are left out. They are real sessions, but they are the agent's
//  bookkeeping rather than the operator's work, and a list where half the rows
//  are delegated children is a list nobody can scan. The arrangement itself is
//  `MizarKit.WorkspaceCatalog`'s, shared with the new-session picker.
//

import SwiftUI
import MizarKit
import UIKit

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(ShellState.self) private var shell
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @FocusState private var searching: Bool
    /// How many sessions each workspace shows before offering more.
    @State private var limits: [String: Int] = [:]
    /// The selection highlight's namespace: one highlight that slides from row
    /// to row rather than one per row that blinks.
    @Namespace private var selection

    /// Which small window is out of which control. One at a time, as the
    /// system's own are.
    @State private var showingComputers = false
    /// Isolated store driving both `SidebarMorphOverlay` and `AgentSwitcherOverlay`.
    @State private var morph = SidebarMorphStore()
    /// Presented settings or account sheet, opened from the settings morph menu
    /// or a deep-link banner request.
    @State private var settingsSheet: SidebarSheetDestination?
    @State private var settingsAnimationToken = 0
    @AppStorage(ComposerStyle.storageKey) private var storedDesignStyle: ComposerStyle = .appleDesign
    @Environment(\.composerStyleOverride) private var composerStyleOverride
    /// Tests inject ``composerStyleOverride``. Production reads the setting.
    private var designStyle: ComposerStyle { composerStyleOverride ?? storedDesignStyle }

    private static let pageSize = 10

    var body: some View {
        Group {
            if designStyle == .classic {
                ClassicSidebarView(
                    onOpenSettings: { openSettingsSheet(topic: nil) },
                    onOpenAccount: { openAccountSheet() }
                )
            } else {
                appleSidebar
            }
        }
        // A card grown out of one drawing has no anchor in the other. Put every
        // morph away in the same update that swaps the chrome.
        .onChange(of: designStyle) { _, _ in
            morph.collapseAll()
        }
        .onChange(of: settingsSheet != nil) { _, presented in
            shell.settingsPresented = presented
        }
        .sheet(item: $settingsSheet) { destination in
            switch destination {
            case .account(let token):
                NavigationStack {
                    AccountScreen(onDone: { settingsSheet = nil })
                }
                .id(token)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            case .settings(let token, let topic):
                SettingsView(
                    onDone: { settingsSheet = nil },
                    animationToken: token,
                    initialTopic: topic,
                )
                // One identity per request: a banner that asks for a page
                // while the sheet is already open must land on that page,
                // and a fresh stack is the smallest way to say so.
                .id(token)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
        }
        // The gear is not the only way in any more: a banner's button can
        // ask for one page, and this is what turns that request into the
        // sheet the operator sees. It lives above the style branch so
        // switching Apple Design <-> Classic never tears down the sheet.
        .onChange(of: model.settingsRequest, initial: true) { _, request in
            guard let request else { return }
            let topic = request.topic
            model.consumeSettingsRequest()
            morph.collapseForPresentation {
                openSettingsSheet(topic: topic)
            }
        }
    }

    /// The 16pt Liquid Glass sidebar. Classic is ``ClassicSidebarView``.
    private var appleSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                workspaces()
                    .padding(.top, 16)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollIndicators(.hidden)
        .onScrollPhaseChange { _, phase in
            if phase != .idle {
                morph.collapseAll()
            }
        }
        // A pull is the operator asking "is it still there", and the first half
        // of that answer is which way there is: the model scans the local network
        // once before it re-reads the list, so a phone that came home to the same
        // network switches to the direct link instead of staying on the relay.
        .refreshable { await model.manualRefresh() }
        // The computer, the refresh and the search stay put at the top; the
        // sessions slide underneath them, softened by the bar's edge as they go.
        .safeAreaBar(edge: .top, spacing: 0) {
            pinned
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            SidebarFooter(morph: morph)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .background(Theme.sidebarBackground)
        // The agent capsule and the sidebar's morph cards live in an isolated
        // overlay host so `SidebarView.body` never re-evaluates on open/close.
        .overlay {
            SidebarOverlaysHost(
                morph: morph,
                switchableAgent: switchableAgent,
                refreshing: refreshing,
                connectionStatus: SidebarConnectionCopy.status(for: model),
                connectionRoute: SidebarConnectionCopy.route(for: model),
                onTapRefresh: handleRefreshTap,
                onOpenAccount: { morph.collapseForPresentation { openAccountSheet() } },
                onOpenSettings: { morph.collapseForPresentation { openSettingsSheet(topic: nil) } },
            )
        }
        .background {
            SidebarMorphLifecycleBridge(
                morph: morph,
                shell: shell,
                agentTarget: model.agentTarget,
                switchableAgentGone: switchableAgent == nil,
                searching: searching,
                showingComputers: showingComputers,
                settingsPresented: settingsSheet != nil,
                scenePhase: scenePhase,
            )
        }
        .onChange(of: model.selectedSessionId, initial: true) { _, selected in
            revealSelection(selected)
        }
        .onChange(of: query) { old, new in
            // Titles are one request each and are normally fetched only for a
            // workspace being opened. A search is a question about every
            // session, so the first keystroke asks for the ones not known yet.
            guard old.isEmpty, !new.isEmpty else { return }
            let unknown = model.workspaceGroups
                .flatMap(\.sessions)
                .map(\.sessionId)
                .filter { model.titles[$0] == nil }
            Task { await model.loadTitles(for: Array(unknown.prefix(40))) }
        }
    }

    /// What stays at the top while the list moves.
    private var pinned: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            agentRow
            search
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            computerButton
            Spacer(minLength: 0)
            Button(action: handleRefreshTap) {
                GlassCircleLabel(size: 40) {
                    RefreshGlyph.live(
                        running: refreshing,
                        // A manual pass has a count behind it; an automatic one
                        // has none to report, and says so by turning instead of
                        // filling.
                        fraction: model.isSyncing ? model.syncFraction : nil,
                    )
                }
            }
            .buttonStyle(.plain)
            // An automatic pass has no window of its own to offer, so the button
            // is held down for as long as it runs: it says what is happening and
            // refuses a tap that could only be swallowed.
            .disabled(model.autoRefreshing && !model.isSyncing)
            .modifier(PinnedMorphPlaceholder(store: morph, kind: .syncProgress))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                morph.updatePinnedFrame(.syncProgress, frame)
            }
        }
    }

    /// Who is on this list, and how the phone is reaching them.
    ///
    /// One row because the two facts are read together: whose work this is, and
    /// whether it is arriving. The capsule is the answer to the first question
    /// and the bar to the second; a computer with one agent still names it,
    /// because "which agent" is a fact about the list even when there is only
    /// one answer.
    ///
    /// Nothing is drawn for the on-device agent: its frames never leave the
    /// process, so there is no link to draw, and there is no second agent to
    /// choose between. An unpaired phone has neither fact.
    @ViewBuilder
    private var agentRow: some View {
        if !model.isLocalAgentMode, let link = model.linkStatus {
            HStack(spacing: 8) {
                agentCapsule
                // The bar sits at the row's trailing edge, not against the
                // capsule: the capsule is about the list, the bar is about the
                // link, and the gap says they are two readings rather than one
                // control with a badge.
                Spacer(minLength: 0)
                LinkStatusBar(status: link)
            }
        }
    }

    /// The agent this list belongs to.
    ///
    /// Tappable only when there is a choice to make. With one agent the capsule
    /// still says which one, but it is a label rather than a control -- glass
    /// that answers a touch on something that cannot open is a button that
    /// lies.
    ///
    /// When there is a choice, the row holds an invisible copy: the capsule
    /// itself is drawn by `AgentSwitcherOverlay`, so it can grow into a card
    /// that floats over the session list.
    @ViewBuilder
    private var agentCapsule: some View {
        if let target = model.agentTarget {
            let online = model.isAgentAvailable(target)
            if model.agentChoices.count > 1 {
                AgentCapsuleLabel(target: target, online: online)
                    .hidden()
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .global)
                    } action: { frame in
                        morph.updateAgentCapsuleFrame(frame)
                    }
                    .interfaceTourAnchor(.agentSelector)
            } else {
                AgentCapsuleLabel(target: target, online: online)
                    .background(.fill.tertiary, in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(target.experimentalTitle))
                    .accessibilityValue(
                        Text(online ? String(localized: "Online") : String(localized: "Offline")),
                    )
                    .accessibilityIdentifier("sessions.agent")
                    .interfaceTourAnchor(.agentSelector)
            }
        }
    }

    private func handleRefreshTap() {
        // No socket, no pass: the note says so where the button is,
        // rather than opening a window that would never fill.
        guard model.isConnected else {
            morph.open(.refreshUnreachable)
            return
        }
        // The window first, whatever else happens. A pass already on the
        // socket cannot be started a second time, and a tap on the button
        // that started it is how the operator gets its window back after
        // putting it away -- the one tap that used to do nothing at all.
        morph.open(.syncProgress)
        guard !model.isSyncing else { return }
        Task {
            await model.syncAllConversations()
            // The same tap is a manual refresh for the command palette.
            // Forced, because a manual update is the operator saying
            // "now"; the first load has its own call and is not
            // duplicated here.
            await model.syncAgentSkills(force: true)
        }
    }

    private func openAccountSheet() {
        settingsAnimationToken += 1
        settingsSheet = .account(token: settingsAnimationToken)
    }

    private func openSettingsSheet(topic: SettingsTopic?) {
        settingsAnimationToken += 1
        settingsSheet = .settings(token: settingsAnimationToken, topic: topic)
    }

    /// The agent the capsule can switch away from: the same conditions under
    /// which `agentRow` draws an invisible copy of it.
    private var switchableAgent: AgentTarget? {
        guard !model.isLocalAgentMode, model.linkStatus != nil,
              model.agentChoices.count > 1 else { return nil }
        return model.agentTarget
    }

    /// Whether the refresh button should draw itself as working.
    private var refreshing: Bool { model.isSyncing || model.autoRefreshing }

    /// The computer's name, which is also the way to another computer.
    ///
    /// The name is how the operator knows which machine this is, and it is the
    /// one string on this screen that is theirs rather than the app's -- so it
    /// is the control that chooses the machine, and the chevron beside it turns
    /// to say the window is out.
    /// The name over the session list: the computer it is talking to, or the
    /// agent that lives here. An on-device agent has no machine name to borrow,
    /// and showing the phone's own name would read as a second computer.
    private var headerTitle: String {
        if model.isLocalAgentMode { return String(localized: "On-Device Agent") }
        return model.host?.displayName ?? model.welcome?.hostName ?? String(localized: "Sessions")
    }

    private var computerButton: some View {
        // Read in the body rather than inside the presentation binding, so the
        // prompt is asked about again the moment the drawers stop moving.
        let namingWanted = wantsNamingHere
        return Button {
            showingComputers = true
        } label: {
            HStack(spacing: 8) {
                Text(headerTitle)
                    .font(.title2.weight(.bold))
                    .tracking(-0.3)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showingComputers ? 180 : 0))
                    .animation(Motion.pick(.mizarSnappy), value: showingComputers)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pressable(scale: 0.97))
        .accessibilityIdentifier("sessions.hosts")
        .interfaceTourAnchor(.computerSelector)
        .mizarPopover(isPresented: $showingComputers) {
            HostListView()
                .frame(width: PopoverSize.compact.width, height: PopoverSize.compact.height)
        }
        // A switch that has landed puts the window away: the computer was chosen
        // to look at its sessions, not to keep looking at the list. `old` may be
        // nil -- leaving the on-device agent for a computer is exactly that --
        // so only "the same computer again" is not a switch.
        .onChange(of: model.host?.hostId) { old, new in
            guard new != nil, old != new, showingComputers else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                showingComputers = false
            }
        }
        // The on-device agent has no host id to change, so it needs the same
        // dismissal of its own.
        .onChange(of: model.mode) { _, new in
            guard new == .local, showingComputers else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                showingComputers = false
            }
        }
        // The one-time "what should this computer be called", out of the name it
        // is about -- when the sidebar is where the operator is looking.
        .background {
            Color.clear
                .mizarPopover(
                    isPresented: Binding(
                        get: { namingWanted },
                        set: { if !$0 { model.pendingNameHostId = nil } },
                    ),
                ) {
                    NamingWindow()
                }
        }
    }

    /// Whether the naming prompt hangs off this name, rather than off the
    /// sidebar button on the conversation.
    ///
    /// Held back while a drawer is moving: a window anchored to a control that
    /// is travelling across the display goes away with the travel, and a
    /// one-time prompt that dismisses itself is a prompt nobody answers.
    private var wantsNamingHere: Bool {
        model.pendingNameHostId != nil && !shell.isSettling && !shell.isDragging
            && (shell.settledOpen || sizeClass == .regular)
    }

    // MARK: - Search

    /// Search, and the pinned + that grows into the create card. The two 40pt
    /// circles — this one and the refresh above it — share a trailing edge.
    private var search: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Search sessions", text: $query)
                    .focused($searching)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("sidebar.search")
                if !query.isEmpty {
                    Button {
                        withMizarAnimation(.mizarSnappy) { query = "" }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .transition(.pop)
                    .accessibilityLabel(Text("Clear search"))
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .liquidCapsule()

            SidebarNewSessionButtonChrome {
                morph.open(.newSession)
            } label: {
                GlassCircleLabel(size: 40) {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                }
            }
            .modifier(PinnedMorphPlaceholder(store: morph, kind: .newSession))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                morph.updatePinnedFrame(.newSession, frame)
            }
        }
        .animation(Motion.pick(.mizarSnappy), value: query.isEmpty)
    }

    // MARK: - Workspaces

    private func workspaces() -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(query.isEmpty ? String(localized: "Workspaces") : String(localized: "Results"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
                .contentTransition(.opacity)

            let groups = visibleGroups
            if groups.isEmpty, !query.isEmpty {
                Text("Nothing matches “\(query)”")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .transition(.rise)
            }
            ForEach(groups, id: \.group.id) { entry in
                WorkspaceSection(
                    group: entry.group,
                    sessions: entry.sessions,
                    isOpen: entry.forcedOpen || isExpanded(entry.group.path),
                    limit: entry.forcedOpen ? entry.sessions.count : (limits[entry.group.path] ?? Self.pageSize),
                    query: query,
                    selection: selection,
                    onToggle: { toggle(entry.group) },
                    onMore: { more(entry.group) },
                    onCollapseOthers: { collapseOthers(than: entry.group) },
                    onNewHere: { Task { await model.createSession(cwd: entry.group.path) } },
                )
            }
        }
        .animation(.mizarSmooth, value: query)
    }

    /// The groups to draw, with the sessions each shows.
    ///
    /// Searching filters by the workspace's name, the session's title and its
    /// working directory, and opens every group that has a match -- a search
    /// result hidden inside a folded group is not a result.
    private var visibleGroups: [(group: WorkspaceGroup, sessions: [SessionRow], forcedOpen: Bool)] {
        let groups = model.workspaceGroups
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return groups.map { ($0, $0.sessions, false) } }
        return groups.compactMap { group in
            if group.title.localizedCaseInsensitiveContains(needle) {
                return (group, group.sessions, !group.sessions.isEmpty)
            }
            let matches = group.sessions.filter { session in
                SessionTitle.display(for: session, title: model.titles[session.sessionId])
                    .localizedCaseInsensitiveContains(needle)
                    || (session.cwd ?? "").localizedCaseInsensitiveContains(needle)
            }
            return matches.isEmpty ? nil : (group, matches, true)
        }
    }

    // MARK: - Expansion

    private func isExpanded(_ path: String) -> Bool {
        shell.expanded(for: model.host?.hostId).contains(path)
    }

    private func toggle(_ group: WorkspaceGroup) {
        var open = shell.expanded(for: model.host?.hostId)
        withMizarAnimation(.mizarSmooth) {
            if open.contains(group.path) {
                open.remove(group.path)
            } else {
                open.insert(group.path)
            }
            shell.setExpanded(open, for: model.host?.hostId)
        }
        if open.contains(group.path) { loadTitles(for: group) }
    }

    private func more(_ group: WorkspaceGroup) {
        let shown = limits[group.path] ?? Self.pageSize
        withMizarAnimation(.mizarSmooth) {
            limits[group.path] = shown + Self.pageSize
        }
        // The rows just revealed need their titles too. This used to raise the
        // limit and stop, so "Show 10 more" revealed ten rows named by their
        // directory and an id.
        let revealed = group.sessions.dropFirst(shown).prefix(Self.pageSize).map(\.sessionId)
        Task { await model.loadTitles(for: Array(revealed)) }
    }

    private func collapseOthers(than group: WorkspaceGroup) {
        withMizarAnimation(.mizarSmooth) {
            shell.setExpanded([group.path], for: model.host?.hostId)
        }
        loadTitles(for: group)
    }

    private func loadTitles(for group: WorkspaceGroup) {
        let shown = group.sessions.prefix(limits[group.path] ?? Self.pageSize).map(\.sessionId)
        Task { await model.loadTitles(for: Array(shown)) }
    }

    /// Open the workspace holding the session on screen.
    private func revealSelection(_ selected: String?) {
        guard let selected,
              let group = model.workspaceGroups.first(where: { $0.sessions.contains { $0.sessionId == selected } })
        else { return }
        var open = shell.expanded(for: model.host?.hostId)
        guard !open.contains(group.path) else { return }
        open.insert(group.path)
        shell.setExpanded(open, for: model.host?.hostId)
        // Far enough down a long group to be hidden behind "Show more": raise
        // the limit to include it.
        if let index = group.sessions.firstIndex(where: { $0.sessionId == selected }),
           index >= (limits[group.path] ?? Self.pageSize) {
            limits[group.path] = index + 1
        }
        loadTitles(for: group)
    }
}

/// What to call a session.
///
/// The host's title first, because it describes the conversation. Falling back
/// to the working directory alone makes every row in a workspace read the same
/// -- five sessions all called "DSH-Mizar" -- so a shortened id goes with it:
/// not a name, but still a way to tell one row from the next.
enum SessionTitle {
    static func display(for session: SessionRow, title: String?) -> String {
        if let title, !title.isEmpty {
            return SubagentSnapshot.localizeKnownHostTitle(title)
        }
        if let cwd = session.cwd {
            let name = (cwd as NSString).lastPathComponent
            return "\(name) · \(session.sessionId.prefix(8))"
        }
        return session.sessionId
    }
}

// MARK: - Footer

private enum SidebarSheetDestination: Identifiable {
    case settings(token: Int, topic: SettingsTopic?)
    case account(token: Int)

    var id: Int {
        switch self {
        case .settings(let token, _), .account(let token):
            token
        }
    }
}

enum SidebarConnectionCopy {
    @MainActor
    static func status(for model: AppModel) -> String {
        if model.isConnected { return String(localized: "Connected") }
        if model.reconnecting { return String(localized: "Connecting…") }
        return String(localized: "Offline")
    }

    @MainActor
    static func route(for model: AppModel) -> String {
        guard model.isConnected else {
            return model.hasStoredIndex ? String(localized: "Showing saved history") : String(localized: "Not reachable")
        }
        // A direct link on the operator's own network is the one route worth a
        // name of its own: it costs no relay bandwidth, and it is the reason the
        // paid features are open. The model owns that classification so this
        // line and everything gated on the same fact cannot drift apart.
        // The on-device agent is neither a relay nor the local network: it is
        // this process, and saying "LAN communication" would send somebody
        // looking for a cable.
        if model.isLocalAgentMode { return String(localized: "On this device") }
        if model.isLocalCommunication { return String(localized: "LAN communication") }
        switch model.activeEndpoint {
        case .relay(let baseURL):
            // A self-hosted relay is not a tier of the official one, so it
            // says what it is rather than naming a plan.
            return RelayTier.isSelfHosted(baseURL)
                ? String(localized: "Via self-hosted server")
                : String(localized: "Through the relay")
        case .direct(let authority): return authority
        case .p2p: return String(localized: "P2P direct connection")
        case nil: return model.host?.authority ?? ""
        }
    }

    /// The one line the footer capsule draws. Connected, that is the route in
    /// a few words, with the latest latency beside it when a reading exists.
    /// Disconnected, it is the status itself — there is no second line to spare.
    @MainActor
    static func headline(for model: AppModel) -> String {
        guard model.isConnected else {
            if model.reconnecting { return String(localized: "Connecting…") }
            return String(localized: "Offline")
        }
        var line = shortRoute(for: model)
        if let sample = model.latencySamples.last {
            line += " · \(Int(sample.rounded())) ms"
        }
        return line
    }

    /// A short name for the live route. The longer sentence stays on the
    /// connection card, and in the capsule's accessibility label.
    @MainActor
    static func shortRoute(for model: AppModel) -> String {
        if model.isLocalAgentMode { return String(localized: "On this device") }
        if model.isLocalCommunication { return String(localized: "LAN") }
        switch model.activeEndpoint {
        case .relay(let baseURL):
            return RelayTier.isSelfHosted(baseURL)
                ? String(localized: "Self-hosted")
                : String(localized: "Relay")
        case .direct:
            return String(localized: "Direct")
        case .p2p:
            return String(localized: "P2P")
        case nil:
            return String(localized: "Connected")
        }
    }
}

/// Hides a pinned layout placeholder once `SidebarMorphOverlay` owns its live
/// interactive Liquid Glass control in the persistent `GlassEffectContainer`.
private struct PinnedMorphPlaceholder: ViewModifier {
    let store: SidebarMorphStore
    let kind: SidebarMorphKind

    func body(content: Content) -> some View {
        let handedOff = store.pinnedFrames[kind] != nil
        content
            .opacity(handedOff ? 0 : 1)
            .allowsHitTesting(!handedOff)
            .accessibilityHidden(handedOff)
    }
}

/// How the phone is reaching the computer, and the way to the settings.
///
/// One 44pt rail: the connection capsule flexes, and the two circles stay
/// 44×44 with 8pt between every control.
private struct SidebarFooter: View {
    let morph: SidebarMorphStore
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Button {
                morph.open(.connection)
            } label: {
                SidebarConnectionLabel(
                    isConnected: model.isConnected,
                    headline: SidebarConnectionCopy.headline(for: model),
                    runningPollIsActive: model.runningPollIsActive,
                    isExpanded: false,
                )
                .liquidCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .modifier(PinnedMorphPlaceholder(store: morph, kind: .connection))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                morph.updatePinnedFrame(.connection, frame)
            }

            // The balance is a DSH account fact. On Claude/Codex the capsule
            // takes the space instead, so the footer is one full-width status
            // control rather than a status plus an empty wallet button.
            if model.agentTarget?.engine == .dsh {
                Button {
                    morph.open(.balance)
                } label: {
                    GlassCircleLabel(size: 44) {
                        Image(systemName: "yensign")
                            .font(.system(size: 17, weight: .medium))
                    }
                }
                .buttonStyle(.plain)
                .modifier(PinnedMorphPlaceholder(store: morph, kind: .balance))
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    morph.updatePinnedFrame(.balance, frame)
                }
            }

            Button {
                morph.open(.settingsMenu)
            } label: {
                // Signed in, the button is the account's avatar inside a 3pt
                // Liquid Glass ring. Signed out, it stays a gear.
                if model.account.isLoggedIn {
                    GlassAvatarLabel(
                        user: model.account.user,
                        image: model.account.customAvatar,
                        size: 44,
                        ringInset: 3,
                    )
                } else {
                    GlassCircleLabel(size: 44) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 17, weight: .medium))
                    }
                }
            }
            .buttonStyle(.plain)
            .modifier(PinnedMorphPlaceholder(store: morph, kind: .settingsMenu))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                morph.updatePinnedFrame(.settingsMenu, frame)
            }
            .interfaceTourAnchor(.settings)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .animation(Motion.pick(.mizarSmooth), value: model.isConnected)
        .animation(Motion.pick(.mizarSmooth), value: model.runningPollIsActive)
    }
}

/// Isolates overlay `.zIndex` coordination from `SidebarView.body` so opening
/// or closing any card never re-evaluates the sidebar's scrolling workspace tree.
private struct SidebarOverlaysHost: View {
    let morph: SidebarMorphStore
    let switchableAgent: AgentTarget?
    let refreshing: Bool
    let connectionStatus: String
    let connectionRoute: String
    let onTapRefresh: () -> Void
    let onOpenAccount: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack {
            if let target = switchableAgent {
                AgentSwitcherOverlay(target: target, store: morph)
                    .zIndex(morph.agentExpanded ? 20 : 10)
            }
            SidebarMorphOverlay(
                store: morph,
                refreshing: refreshing,
                connectionStatus: connectionStatus,
                connectionRoute: connectionRoute,
                onTapRefresh: onTapRefresh,
                onOpenAccount: onOpenAccount,
                onOpenSettings: onOpenSettings,
            )
            .zIndex(morph.expandedKind != nil ? 20 : 10)
        }
    }
}

/// Observes shell/focus/scene transitions in a zero-size leaf view so
/// `SidebarView.body` never registers dependencies on `SidebarMorphStore`.
private struct SidebarMorphLifecycleBridge: View {
    let morph: SidebarMorphStore
    let shell: ShellState
    let agentTarget: AgentTarget?
    let switchableAgentGone: Bool
    let searching: Bool
    let showingComputers: Bool
    let settingsPresented: Bool
    let scenePhase: ScenePhase

    var body: some View {
        Color.clear
            .onChange(of: agentTarget) { _, target in
                morph.collapseAgentPicker()
                if morph.expandedKind == .balance, target?.engine != .dsh {
                    morph.collapse()
                }
            }
            .onChange(of: switchableAgentGone) { _, gone in
                if gone { morph.collapseAgentPicker() }
            }
            .onChange(of: shell.isDragging) { _, dragging in
                if dragging { morph.collapseAll() }
            }
            .onChange(of: shell.settledOpen) { _, open in
                if !open { morph.collapseAll() }
            }
            .onChange(of: shell.pinnedVisible) { _, visible in
                if !visible { morph.collapseAll() }
            }
            .onChange(of: searching) { _, focused in
                if focused { morph.collapseAll() }
            }
            .onChange(of: showingComputers) { _, presented in
                if presented { morph.collapseAll() }
            }
            .onChange(of: settingsPresented) { _, presented in
                if presented { morph.collapseAll() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { morph.collapseAll() }
            }
    }
}

/// The one-time naming prompt, for whichever control it hangs from.
struct NamingWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let host = model.pendingNameHostId.flatMap({ id in model.hosts.first { $0.hostId == id } }) {
            RenameForm(host: host) { name in
                Task { await model.rename(hostId: host.hostId, to: name) }
                model.pendingNameHostId = nil
            }
        }
    }
}

#Preview("Classic Sidebar") {
    ClassicSidebarView()
        .environment(AppModel())
        .environment(ShellState())
}
