//
//  ClassicSidebarChrome.swift
//  DSH-Mizar
//
//  The sidebar as it was before the 16pt Liquid Glass grid: a 38pt refresh,
//  a 42pt search capsule, two 48pt doors, a 28pt agent capsule that says
//  Online or Offline in words, and a 54pt footer.
//
//  `SidebarView` installs this only for Classic. Apple Design keeps the morph
//  overlay, and switching styles collapses that overlay first so a card grown
//  out of the other drawing cannot stay on screen.
//
//  Both drawings use `AgentMark` for the real brand marks.
//

import SwiftUI
import MizarKit

struct ClassicSidebarView: View {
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
    @State private var showingSync = false
    /// Whether the "cannot reach the desktop" note is out.
    @State private var showingUnreachable = false
    @State private var showingNewSession = false
    @State private var showingNewWorkspace = false
    /// Whether the agent capsule has grown into its card of agents.
    @State private var showingAgentPicker = false
    /// Where the row's invisible copy of the agent capsule is, in global
    /// coordinates: the overlay draws the real one there.
    @State private var agentCapsuleFrame: CGRect = .zero
    @State private var showingConnection = false
    @State private var showingSettings = false
    /// When provided, the outer sidebar owns the single settings sheet.
    var onOpenSettings: (() -> Void)? = nil
    /// When provided, the outer sidebar owns the account sheet.
    var onOpenAccount: (() -> Void)? = nil

    private static let pageSize = 10

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                newSession
                    .padding(.top, 6)
                workspaces()
                    .padding(.top, 22)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollIndicators(.hidden)
        .onScrollPhaseChange { _, phase in
            if phase != .idle { collapseAgentPicker() }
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
            ClassicSidebarFooter(
                showingConnection: $showingConnection,
                showingSettings: $showingSettings,
                onOpenSettings: onOpenSettings,
                onOpenAccount: onOpenAccount,
            )
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .background(Theme.sidebarBackground)
        // The agent capsule and the card it grows into float over everything
        // else in the sidebar; see `AgentSwitcherOverlay`.
        .overlay {
            if let target = switchableAgent, agentCapsuleFrame != .zero {
                ClassicAgentSwitcherOverlay(
                    target: target,
                    capsuleFrame: agentCapsuleFrame,
                    isExpanded: $showingAgentPicker,
                )
            }
        }
        // The card is about the agent on screen and the sidebar where it
        // opened: any focus loss, scroll, drawer motion, competing window or
        // app deactivation puts it away cleanly.
        .onChange(of: model.agentTarget) { _, _ in collapseAgentPicker() }
        .onChange(of: switchableAgent == nil) { _, gone in
            if gone { collapseAgentPicker() }
        }
        .onChange(of: shell.isDragging) { _, dragging in
            if dragging { collapseAgentPicker() }
        }
        .onChange(of: shell.settledOpen) { _, open in
            if !open { collapseAgentPicker() }
        }
        .onChange(of: shell.pinnedVisible) { _, visible in
            if !visible { collapseAgentPicker() }
        }
        .onChange(of: searching) { _, focused in
            if focused { collapseAgentPicker() }
        }
        .onChange(of: otherSidebarSurfacePresented) { _, presented in
            if presented { collapseAgentPicker() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { collapseAgentPicker() }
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
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 8)
                .padding(.top, 6)
            agentRow
            search
                .padding(.top, 12)
                .padding(.bottom, 10)
        }
        .padding(.horizontal, 12)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            computerButton
            Spacer(minLength: 0)
            Button {
                // No socket, no pass: the note says so where the button is,
                // rather than opening a window that would never fill.
                guard model.isConnected else {
                    showingUnreachable = true
                    return
                }
                // The window first, whatever else happens. A pass already on the
                // socket cannot be started a second time, and a tap on the button
                // that started it is how the operator gets its window back after
                // putting it away -- the one tap that used to do nothing at all.
                showingSync = true
                guard !model.isSyncing else { return }
                Task {
                    await model.syncAllConversations()
                    // The same tap is a manual refresh for the command palette.
                    // Forced, because a manual update is the operator saying
                    // "now"; the first load has its own call and is not
                    // duplicated here.
                    await model.syncAgentSkills(force: true)
                }
            } label: {
                GlassCircleLabel(size: 38) {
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
            .accessibilityLabel(Text("Refresh"))
            .accessibilityIdentifier("sessions.refresh")
            .mizarPopover(isPresented: $showingSync) {
                ClassicSyncProgressSheet()
            }
            // `.top`, not `.bottom`: the arrow edge names where the arrow sits,
            // so `.bottom` puts the window *above* the button -- and this button
            // is at the top of the screen, where the window is clipped by the
            // safe area. That is what the note looked like: a sentence cut in
            // half above the title bar.
            .mizarPopover(isPresented: $showingUnreachable, arrowEdge: .top) {
                RefreshUnreachableNote()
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
            .padding(.horizontal, 8)
            .padding(.top, 4)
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
                        agentCapsuleFrame = frame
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

    private func collapseAgentPicker() {
        guard showingAgentPicker else { return }
        withMizarAnimation(.mizarMorphOut) { showingAgentPicker = false }
    }

    private var otherSidebarSurfacePresented: Bool {
        showingComputers || showingSync || showingUnreachable
            || showingNewSession || showingNewWorkspace
            || showingConnection || showingSettings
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
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showingComputers ? 180 : 0))
                    .frame(width: 22, height: 22)
                    .background(.fill.tertiary, in: Circle())
                    .animation(.mizarBouncy, value: showingComputers)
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

    private var search: some View {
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
        .frame(height: 42)
        .liquidCapsule()
        .animation(.mizarSnappy, value: query.isEmpty)
    }

    // MARK: - New session / new workspace

    /// Two doors, side by side.
    ///
    /// Starting a session and starting a workspace used to be one button and a
    /// menu, which read as one feature with a footnote: the workspace -- the
    /// directory a project lives in -- is the thing an operator arrives with,
    /// and a session is what they do inside it. Half the width each says they
    /// are two decisions, and neither is buried behind a long press.
    private var newSession: some View {
        HStack(spacing: 8) {
            newWorkButton
            newSessionButton
        }
        .interfaceTourAnchor(.newControls)
    }

    /// Start a workspace: a directory on the computer, which DSH then lists.
    private var newWorkButton: some View {
        Button {
            // Two different questions behind one button. A computer already has
            // the directory and a session there is what makes it a workspace; the
            // on-device agent owns its root, so here the workspace *is* the
            // folder, and the sheet asks for a name rather than a path.
            if model.isLocalAgentMode {
                model.localWorkspacePresented = true
            } else {
                showingNewWorkspace = true
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accentText)
                Text("New workspace")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(.rect)
            .liquidSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sessions.newWorkspace")
        .accessibilityValue(model.localWorkspacePresented ? "presented" : "closed")
        .mizarPopover(isPresented: $showingNewWorkspace) {
            ClassicNewWorkspaceSheet()
        }
    }

    /// Start a session, in any of the workspaces the computer has.
    private var newSessionButton: some View {
        Button { showingNewSession = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accentText)
                Text("New session")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .contentShape(.rect)
            .liquidSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sessions.new")
        .mizarPopover(isPresented: $showingNewSession) {
            ClassicNewSessionSheet()
                .frame(width: PopoverSize.compact.width, height: 440)
        }
        // Long-press goes straight to a workspace, for the operator who already
        // knows where the work is.
        .contextMenu {
            ForEach(model.workspaceChoices) { workspace in
                Button {
                    Task { await model.createSession(cwd: workspace.path) }
                } label: {
                    Label(workspace.title, systemImage: "folder")
                }
            }
        }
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

private struct ClassicSidebarFooter: View {
    @Binding var showingConnection: Bool
    @Binding var showingSettings: Bool
    var onOpenSettings: (() -> Void)? = nil
    var onOpenAccount: (() -> Void)? = nil
    /// Bumped on every open so the header's icon starts a fresh load rather
    /// than finishing behind the sheet presentation.
    @State private var settingsAnimationToken = 0
    /// The shelf a banner (or anything else outside the sheet) asked to open.
    @State private var settingsInitialTopic: SettingsTopic?
    @State private var showingBalance = false
    @Environment(AppModel.self) private var model
    /// Whether another window is out, reported to the shell.
    @Environment(ShellState.self) private var shell

    var body: some View {
        HStack(spacing: 8) {
            Button {
                showingConnection = true
            } label: {
                HStack(spacing: 7) {
                    ConnectionDot(live: model.isConnected)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(status)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .contentTransition(.opacity)
                        Text(route)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    if model.runningPollIsActive {
                        // The poll is up: something is running and the phone is
                        // following it.
                        MizarRing(ink: 14, motion: .running)
                            .transition(.pop)
                    }
                    Image(systemName: "chevron.up")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showingConnection ? 180 : 0))
                        .animation(.mizarBouncy, value: showingConnection)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 54)
                .contentShape(.capsule)
                .liquidCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            // One label for the whole capsule: a button is one accessibility
            // element, so the route drawn under the status is not separately
            // voiced and would otherwise be left out of it. The route goes into
            // the catalogue's existing `Connection, %@` sentence rather than a
            // second format argument -- both halves are already localised
            // words, and a new key for the same sentence would be one more
            // translation nobody needs.
            .accessibilityLabel(Text(String(
                format: String(localized: "Connection, %@"),
                "\(status), \(route)",
            )))
            .accessibilityIdentifier("sidebar.connection")
            .mizarPopover(isPresented: $showingConnection, arrowEdge: .bottom) {
                ClassicConnectionPanel()
            }

            // The balance is a DSH account fact. On Claude/Codex the capsule
            // takes the space instead, so the footer is one full-width status
            // control rather than a status plus an empty wallet button.
            if model.agentTarget?.engine == .dsh {
                Button {
                    showingBalance = true
                } label: {
                    GlassCircleLabel(size: 54) {
                        Text("¥")
                            .font(.system(size: 23, weight: .medium))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("balance.title"))
                .accessibilityIdentifier("sidebar.balance")
                .mizarPopover(isPresented: $showingBalance, arrowEdge: .bottom) {
                    ClassicBalanceCard()
                }
            }

            settingsButton
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .animation(.mizarSmooth, value: model.isConnected)
        .animation(.mizarSmooth, value: model.runningPollIsActive)
    }

    private var status: String {
        if model.isConnected { return String(localized: "Connected") }
        if model.reconnecting { return String(localized: "Connecting…") }
        return String(localized: "Offline")
    }

    /// The gear. When the outer sidebar supplies `onOpenSettings`, this is a
    /// plain button that asks it to present the one persistent sheet; the
    /// nested sheet below is kept only for standalone previews and tests that
    /// instantiate the classic chrome on its own.
    private var settingsButtonBase: some View {
        Button {
            if let onOpenSettings {
                onOpenSettings()
            } else {
                settingsAnimationToken += 1
                showingSettings = true
            }
        } label: {
            // Signed in, the button is the account's avatar: who is signed
            // in is the first thing settings answers, and the gear can say
            // it without opening anything. Signed out, it stays a gear.
            if model.account.isLoggedIn {
                GlassAvatarLabel(
                    user: model.account.user,
                    image: model.account.customAvatar,
                    size: 54,
                    ringInset: 3.5,
                )
            } else {
                GlassCircleLabel(size: 54) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 19, weight: .medium))
                        .rotationEffect(.degrees(showingSettings ? 60 : 0))
                        .animation(.mizarBouncy, value: showingSettings)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Settings"))
        .accessibilityIdentifier("sidebar.settings")
        .interfaceTourAnchor(.settings)
    }

    @ViewBuilder
    private var settingsButton: some View {
        if onOpenSettings == nil {
            settingsButtonBase
                // Reported to the shell so the preview sheet does not try to
                // come up on top of this one: two sheets from two hosting
                // roots are two windows the system will not stack.
                .onChange(of: showingSettings) { _, presented in
                    shell.settingsPresented = presented
                }
                .sheet(isPresented: $showingSettings) {
                    SettingsView(
                        onDone: { showingSettings = false },
                        animationToken: settingsAnimationToken,
                        initialTopic: settingsInitialTopic,
                    )
                        // One identity per request: a banner that asks for a
                        // page while the sheet is already open must land on
                        // that page, and a fresh stack is the smallest way to
                        // say so.
                        .id(settingsAnimationToken)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
                // The gear is not the only way in any more: a banner's button
                // can ask for one page, and this is what turns that request
                // into the sheet the operator sees.
                .onChange(of: model.settingsRequest) { _, request in
                    guard let request else { return }
                    settingsInitialTopic = request.topic
                    settingsAnimationToken += 1
                    showingSettings = true
                    model.consumeSettingsRequest()
                }
        } else {
            settingsButtonBase
        }
    }

    private var route: String {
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
}


private struct ClassicAgentCapsuleLabel: View {
    let target: AgentTarget
    let online: Bool

    var body: some View {
        HStack(spacing: 6) {
            AgentMark(engine: target.engine, size: 14)
            Text(target.shortTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(online ? String(localized: "Online") : String(localized: "Offline"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(online ? AgentStatusStyle.onlineInk : AgentStatusStyle.offlineCapsuleInk)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.leading, 9)
        .padding(.trailing, 11)
        .frame(height: 28)
        .contentShape(.capsule)
    }
}

/// The capsule and the card it grows into, drawn over the whole sidebar.
///
/// Laid over the sidebar rather than inside its row so the card can float over
/// the session list and any interaction outside the card can put it away. It is
/// placed by the row's invisible copy of the capsule, measured in global
/// coordinates so the two agree even though they sit in different parts of the
/// hierarchy.

private struct ClassicAgentSwitcherOverlay: View {
    @Environment(AppModel.self) private var model
    /// The agent on screen.
    let target: AgentTarget
    /// Where the row's copy of the capsule is, in global coordinates.
    let capsuleFrame: CGRect
    @Binding var isExpanded: Bool

    @Namespace private var glass

    /// The one identity the capsule and the card share, so they morph.
    private static let glassID = "agent.switcher"
    /// The card's corner, concentric with the rows' highlight inside it.
    private static let cardRadius: CGFloat = 22
    private static let cardInset: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if isExpanded {
                    // Any touch or drag outside the card puts it away right
                    // away, matching how system popovers dismiss on tap, scroll
                    // or swipe elsewhere rather than waiting for a clean tap.
                    Color.clear
                        .contentShape(.rect)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in collapse() },
                        )
                        .accessibilityHidden(true)
                }
                GlassEffectContainer(spacing: 0) {
                    if isExpanded {
                        card
                    } else {
                        capsule
                    }
                }
                .padding(.leading, capsuleFrame.minX - origin.x)
                .padding(.top, capsuleFrame.minY - origin.y)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    // MARK: - Capsule

    private var capsule: some View {
        let online = model.isAgentAvailable(target)
        return Button {
            withMizarAnimation(.mizarMorphIn) { isExpanded = true }
        } label: {
            ClassicAgentCapsuleLabel(target: target, online: online)
        }
        .buttonStyle(.pressable(scale: 0.96))
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(Self.glassID, in: glass)
        .accessibilityLabel(Text(target.shortTitle))
        .accessibilityValue(
            Text("\(target.experimentalTitle), \(online ? String(localized: "Online") : String(localized: "Offline"))"),
        )
        .accessibilityIdentifier("sessions.agent")
    }

    // MARK: - Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.agentChoices) { choice in
                row(choice)
            }
        }
        .padding(Self.cardInset)
        .frame(minWidth: 210)
        // As wide as the widest row, and every row that wide, so the current
        // row's highlight is one even band and every status badge lines up on
        // the trailing edge.
        .fixedSize()
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius, style: .continuous))
        .glassEffectID(Self.glassID, in: glass)
        .background {
            OutsideWindowTouchObserver { collapse() }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { _ in collapse() },
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { collapse() }
    }

    /// One agent: its mark, its name, optional experimental badge, and a
    /// trailing online/offline status capsule. Every row stays bright and
    /// selectable so the operator can always switch into an offline agent to
    /// inspect its locally cached sessions.
    private func row(_ choice: AgentTarget) -> some View {
        let isCurrent = choice == target
        let online = model.isAgentAvailable(choice)
        return Button {
            collapse()
            model.beginAgentSwitch(choice)
        } label: {
            HStack(spacing: 8) {
                AgentMark(engine: choice.engine, size: 18)
                Text(choice.title)
                    .font(.subheadline.weight(isCurrent ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if choice.isExperimental {
                    ClassicExperimentalBadge()
                }
                Spacer(minLength: 12)
                AgentStatusBadge(online: online)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: Self.cardRadius - Self.cardInset, style: .continuous)
                        .fill(.fill.tertiary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .accessibilityLabel(Text(choice.experimentalTitle))
        .accessibilityIdentifier("agent.switch.\(choice.id)")
        .accessibilityValue(Text(online ? String(localized: "Online") : String(localized: "Offline")))
        // VoiceOver reads the highlight as part of the row rather than as a shape.
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    private func collapse() {
        guard isExpanded else { return }
        withMizarAnimation(.mizarMorphOut) { isExpanded = false }
    }
}

/// "Experimental", as a small accent-filled capsule beside a target's name.

private struct ClassicExperimentalBadge: View {
    var body: some View {
        Text("Experimental")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(Color.accentColor, in: Capsule())
            .fixedSize()
    }
}
