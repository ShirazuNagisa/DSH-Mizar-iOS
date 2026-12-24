//
//  AppModel.swift
//  DSH-Mizar
//
//  The app's whole mutable state.
//
//  Deliberately one object rather than several: there is exactly one
//  connection, one pairing and one selected session at a time, and splitting
//  that across stores would only create questions about which one owns a
//  reconnect.
//

import Foundation
import Observation
import UserNotifications
import MizarKit
#if canImport(UIKit)
import UIKit
#endif

/// Serializes session-directory writes without spinning the main actor.
private actor SessionDirectoryWriteGate {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard locked else {
            locked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        guard !waiters.isEmpty else {
            locked = false
            return
        }
        waiters.removeFirst().resume()
    }
}

@MainActor
@Observable
final class AppModel {
    /// The one model this process has.
    ///
    /// `DSHMizarApp` used to construct it, which is one model per App value and
    /// therefore one model per launch -- the same thing, until a background
    /// launch. A `BGAppRefreshTask` can arrive before any view has appeared (and
    /// therefore before `RootView`'s `.task` has read the pairing), so the
    /// refresh needs a model that exists without a screen. See
    /// ``BackgroundRefresh``.
    static let shared = AppModel()

    /// Where the app is in its life: unpaired, connecting, or usable.
    enum Phase: Equatable {
        case launching
        case unpaired
        case connecting
        case ready
        case failed(String)
    }

    /// The exact authorization boundary a session-catalog answer belongs to.
    ///
    /// A host id alone is not enough: the same computer id can appear under two
    /// accounts or servers, and one socket can serve more than one selected
    /// agent over the life of the app. The connection epoch makes two replies
    /// on the same host comparable, while the server, account and agent fields
    /// keep a cached directory from being applied outside the scope that
    /// persisted it.
    fileprivate struct SessionDirectoryIdentity: Hashable, Sendable {
        let hostId: String
        let engine: String?
        let serverMode: RemoteServerMode
        let origin: String
        let accountId: String?
        let selectionGeneration: UInt64
        let directoryGeneration: UInt64

        /// The durable stash-overlay scope for these rows.
        ///
        /// The same server, account, host and agent fields as the directory
        /// identity, without the two generations: a reconnect advances those
        /// legitimately and does not move whose overlay rows these are. Each
        /// component is length-prefixed so an origin, account or agent that
        /// contains the separator still yields exactly one key.
        var stashOverlayScopeKey: String {
            [serverMode.rawValue, origin, accountId ?? "", hostId, engine ?? ""]
                .map { "\($0.utf8.count):\($0)" }
                .joined(separator: "|")
        }
    }

    private struct SessionCatalogScope: Hashable, Sendable {
        let directory: SessionDirectoryIdentity
        let epoch: Int

        var hostId: String { directory.hostId }
        var engine: String? { directory.engine }
    }

    /// A session-catalog request's place in the current scope.
    private struct SessionCatalogRequest: Equatable, Sendable {
        let scope: SessionCatalogScope
        let sequence: UInt64
        let baselineCursor: String?
    }

    private enum SessionCatalogApplyOutcome: Sendable {
        case applied(complete: Bool)
        case ignored
    }

    private(set) var phase: Phase = .launching
    /// A destination a Live Activity tap once queued for a page of its own.
    ///
    /// Nothing presents it any more: the activity shows at most one
    /// conversation at a time, so a tap opens that conversation and
    /// ``openLiveActivity(_:)`` always clears this. It stays as the one place
    /// a queued destination could be recorded, and keeps a stale `.overview`
    /// from an older widget from ever bringing the drawer back.
    var liveActivityDestination: LiveActivityDestination?

    /// Land a Live Activity tap where the card pointed.
    ///
    /// There is no Live Activity page of its own any more. A session or
    /// approval card names its conversation; selecting it hands the tap to the
    /// normal shell, so the drawer, the transcript and the composer behave
    /// exactly as they do after picking the row by hand.
    ///
    /// `.overview` is still sent by a widget from an older build, and by a
    /// payload with no routable session. With the activity showing at most one
    /// conversation there is nothing to choose: open the only row when the app
    /// knows exactly one, otherwise leave the current screen alone.
    func openLiveActivity(_ destination: LiveActivityDestination) {
        liveActivityDestination = nil
        switch destination {
        case .overview:
            if let only = Self.soleSessionId(in: sessions) {
                selectedSessionId = only
            }
        case let .session(_, sessionId), let .approval(_, sessionId, _):
            selectedSessionId = sessionId
        }
    }

    /// The conversation a destination that names none should open.
    ///
    /// Only an unambiguous list answers: one row is the session the activity
    /// must have been showing, while two rows are a choice the operator did not
    /// make by tapping a card.
    static func soleSessionId(in sessions: [SessionRow]) -> String? {
        sessions.count == 1 ? sessions.first?.sessionId : nil
    }

    var liveActivityRelayHeaders: [String: String] {
        guard !isSelfHosted else { return pairingHeaders }
        var headers = pairingHeaders
        headers.merge(account.identity.sessionHeaders) { _, new in new }
        return headers
    }
    /// The host this device is paired with, once known.
    private(set) var host: PairedHost? {
        didSet {
            if host?.hostId != oldValue?.hostId {
                historySyncInvalidation &+= 1
                reconnectInvalidation &+= 1
            }
            guard host?.hostId != oldValue?.hostId else { return }
            // The skills belong to the machine, and the palette switches with
            // it. Read here rather than after the socket opens: a launch that
            // cannot connect still has the last list this machine sent, and a
            // switch never draws the previous machine's list for a moment.
            if let hostId = host?.hostId {
                loadCachedAgentSkills(for: hostId)
            } else {
                clearAgentSkills()
            }
            // The drawer's read-only stats belong to one (host, session) pair.
            // A different computer is a different pair even when the id is the
            // same, so the projection is re-aimed here rather than left to show
            // the previous machine's figures under this one's title.
            focusSessionInfo()
        }
    }
    /// Every machine this phone is paired with, oldest pairing first.
    ///
    /// A list rather than one, because "one phone, one computer" was an assumption
    /// the first version made and it is the wrong one: somebody with a laptop
    /// and a desktop should not have to unpair one to reach the other.
    private(set) var hosts: [PairedHost] = []

    /// Which kind of host the one connection is to.
    ///
    /// The local agent is not a `PairedHost`: it has no token, no address to
    /// dial, nothing to forget and nothing to rename. What it does have is a
    /// `hostId` for the host-scoped caches, a session list and a connection --
    /// which is why it is a mode rather than a row in ``hosts``.
    enum HostMode: Equatable {
        case remote
        case local
    }

    private(set) var mode: HostMode = .remote

    /// Whether the connected computer can answer `skill.catalog`.
    ///
    /// A separate axis from "did the read succeed": an old computer and a
    /// network that is down both leave the phone with no fresh skills, but only
    /// the first is a reason to stop asking until the next connection. The
    /// palette draws a different sentence for each, and for the on-device agent,
    /// which has no skill directories at all.
    enum AgentSkillSupport: Equatable {
        /// Nothing has been read on this connection yet.
        case unknown
        /// `host.info` advertises `agent.skills.v1`.
        case supported
        /// The computer is older than the method, or answered `NOT_IMPLEMENTED`.
        case unsupported
        /// The on-device agent; it has no agents' skill directories to read.
        case localMode
    }

    /// What one read of a session's working-tree figures said.
    ///
    /// Three answers, not an optional: "this directory is not a repository" is
    /// an answer that should take the capsule away, while "the read failed" and
    /// "this computer is older than the method" must not blank figures that are
    /// already on screen. The first is a value, the other two are reasons to
    /// keep drawing what the phone has.
    enum WorkspaceGitRead: Sendable, Equatable {
        /// The host answered. `nil` means the directory is not in a repository.
        case status(WorkspaceGitStatus?)
        /// An older computer answered `NOT_IMPLEMENTED`; stop asking.
        case unsupported
        /// No connection, a timeout, or a refused read. Try again later.
        case failed
    }

    /// What one read of a session's detailed Git change list said.
    enum WorkspaceGitDetailRead: Sendable, Equatable {
        /// The host answered. `nil` means the directory is not in a repository.
        case detail(WorkspaceGitDetail?)
        /// This plan or connection does not include Git detail (free relay).
        case locked
        /// An older computer answered `NOT_IMPLEMENTED`.
        case unsupported
        /// No connection, a timeout, or a refused read.
        case failed
    }

    /// What one read of a file's unified diff said.
    enum WorkspaceGitDiffRead: Sendable, Equatable {
        /// The host answered. `nil` means the file has no diff.
        case diff(WorkspaceGitFileDiff?)
        /// This plan or connection does not include the diff viewer (free relay).
        case locked
        /// An older computer answered `NOT_IMPLEMENTED`.
        case unsupported
        /// No connection, a timeout, or a refused read.
        case failed
    }

    /// The on-device agent, and the kernel behind it.
    ///
    /// Present from launch so the host list can ask it whether a model is
    /// configured; the kernel itself is not booted until it is picked (`start`
    /// is what boots it).
    let localAgent = LocalAgentController()

    /// Whether this connection is to the on-device agent.
    var isLocalAgentMode: Bool { mode == .local }

    /// The optional account: who is signed in, and what they have paid for.
    ///
    /// Optional in the product sense, not the Swift sense: every free feature
    /// works without it, and nothing here is consulted to decide whether the app
    /// may connect, sync or send. It exists for the relay's traffic identity and
    /// for the two screens that show it.
    let account: AccountController
    /// The Apple subscription, and the plan it changes on the server.
    let subscription: SubscriptionController
    /// The GitHub contributors shown in Settings, cached for a day.
    let credits = CreditsController()
    /// The operator's banners, and the socket they arrive on.
    ///
    /// Owned here rather than by the shell because the socket's lifetime is the
    /// account's, not a screen's: it opens when a session exists and the app is
    /// in the foreground, and closes when either stops being true.
    let announcements = AnnouncementCenter()

    /// A settings page something outside the settings sheet asked to open.
    ///
    /// The sidebar consumes it, opens the sheet and pushes the page. One value
    /// with an id rather than a boolean, so asking for the same page twice in a
    /// row is still two requests.
    struct SettingsRequest: Identifiable, Equatable {
        let id = UUID()
        /// The shelf to push; `nil` opens the directory itself.
        let topic: SettingsTopic?
    }
    private(set) var settingsRequest: SettingsRequest?

    /// The on-device workspace sheet.
    ///
    /// Presented by the window root, not by the sidebar button that asks for
    /// it. That button lives in the drawer's hosting controller, and a sheet
    /// attached there does not come up: the tap sets this, and the root is
    /// what actually presents the name field.
    var localWorkspacePresented = false

    /// The machine whose pairing just completed and has not been named yet.
    ///
    /// Naming is offered once, right after pairing, when the operator knows
    /// which machine they just scanned. Asking later means asking about a row
    /// they can no longer identify.
    var pendingNameHostId: String?
    /// The host's own identity report, once connected.
    private(set) var welcome: WelcomeFrame?
    /// Which route the live connection is using, for the UI to show.
    ///
    /// Worth surfacing because the two behave differently under load: a relayed
    /// connection carries a round trip through another machine, and an operator
    /// wondering why everything feels slow deserves to see why.
    private(set) var activeEndpoint: PairedHost.Endpoint?

    /// Whether the live route reaches the computer on the operator's own
    /// network.
    ///
    /// True when the app is dialled directly at a non-loopback address: the
    /// operator's Wi-Fi, a tailnet, an mDNS name. Not true through the relay,
    /// and not true on loopback -- on a phone loopback never occurs, while on
    /// the simulator it is the fixture running on the same Mac, which is the
    /// one case where "local" would be an accident of the test rig rather than
    /// a fact about the operator's network.
    ///
    /// ### Why this is a product fact rather than a networking detail
    ///
    /// The relay is metered and the LAN is not, and the paid plan is three
    /// things the relay's bandwidth pays for: attachments, the running turn's
    /// full process detail, and the high-bandwidth relay server. On a LAN link
    /// the first two cost the project nothing, so they are unlocked for every
    /// account; see ``advancedFeaturesUnlocked``.
    var isLocalCommunication: Bool {
        #if DEBUG
        // A UI test drives the fixture over 127.0.0.1, which the rule above
        // deliberately excludes. The flag is how the LAN-unlocked UI stays
        // reachable from a test, and it exists only in Debug builds.
        if Self.launchForcesLocalNetwork { return true }
        #endif
        // The on-device agent moves no bytes across the relay at all -- it does
        // not even open a socket -- so the rule that unlocks the LAN features
        // unlocks them here by its own reason.
        if isLocalAgentMode { return true }
        return activeEndpoint?.isLocalNetwork ?? false
    }

    /// Which relay this phone is configured for, read from settings at launch.
    ///
    /// Assignment writes the three settings fields and points ``RelayTier`` at
    /// the self-hosted origin, or back at the official relay. The guide assigns
    /// it while the operator walks the server page; the settings page goes
    /// through ``updateServerSelection(_:)``, which also deals with a switch
    /// made while a connection is open.
    var serverSelection: ServerSelection = .official {
        didSet {
            guard serverSelection != oldValue else { return }
            settings.values.serverMode = serverSelection.mode
            settings.values.selfHostedOrigin = serverSelection.origin
            settings.values.selfHostedPin = serverSelection.pin
            Self.applyCustomOrigin(serverSelection)
        }
    }

    /// Whether this phone is on a self-hosted relay.
    ///
    /// The one question every official-only path asks: accounts, plans, push,
    /// announcements and the relay tier all answer "not for a self-hosted
    /// server" through this.
    var isSelfHosted: Bool { serverSelection.isSelfHosted }

    /// The origin a self-hosted relay is dialled at, when this phone is on one.
    var selfHostedOrigin: String? {
        guard serverSelection.isSelfHosted else { return nil }
        return serverSelection.normalizedOrigin
    }

    /// A server switch the settings page has just made, for it to show.
    ///
    /// A switch keeps the account and the pairings, and still needs the
    /// computer to be paired again: the old pairing's room exists on the old
    /// server only. Cleared when the page says it.
    private(set) var serverChangeNotice: String?

    /// Point the relay tier at the selection's origin, or clear the override.
    /// - Parameter selection: the selection to apply.
    private static func applyCustomOrigin(_ selection: ServerSelection) {
        RelayTier.setCustomOrigin(selection.isSelfHosted ? selection.normalizedOrigin : nil)
    }

    /// Whether the paid feature set is available: a paid account, a link the
    /// relay is not carrying, or a self-hosted relay the operator pays for
    /// themselves.
    ///
    /// Gates exactly the two features unlocked on a LAN link -- composer
    /// attachments and the running turn's full process detail. Everything else
    /// the app does was already free.
    var advancedFeaturesUnlocked: Bool {
        account.isPaid || isLocalCommunication || isSelfHosted
    }

    /// Git file list and diff viewer are available on paid relay plans, LAN
    /// links, and self-hosted relays — never on the free official relay.
    var workspaceGitDetailUnlocked: Bool {
        !isLocalAgentMode && advancedFeaturesUnlocked
    }

    /// Whether the file preview may run.
    ///
    /// The preview is a paid-plan feature for the same reason attachments are:
    /// it moves the computer's bytes, and on a relay those bytes are the
    /// project's bandwidth. So it follows ``advancedFeaturesUnlocked`` exactly
    /// -- paid, or a LAN link where the relay carries nothing, or a
    /// self-hosted relay where the operator's own server carries it.
    ///
    /// The punched path is then excluded on top of that, for paid accounts too.
    /// A P2P direct link is not the operator's own network and not the
    /// metered relay either: it is the experimental route, and file transfer is
    /// deliberately not riding it yet. The switch in Settings says experimental;
    /// this is one of the places that means something. A self-hosted relay is
    /// exempt from the exclusion: there is no plan to protect, and the operator
    /// has already paid for the server.
    var previewUnlocked: Bool {
        if isSelfHosted { return true }
        // The rule is shared with the pictures inside answers, and written down
        // once in `MizarKit.InlinePictureAccess`: the on-device agent has no
        // `file.stat`/`file.read` to serve a file from, the direct path carries
        // no files for anybody, and otherwise it is paid-or-local.
        return InlinePictureAccess.isEntitled(
            isPaid: account.isPaid,
            isLocalNetwork: isLocalCommunication,
            isDirectPath: activeEndpoint?.isDirectPath == true,
            isLocalAgent: isLocalAgentMode,
        )
    }
    /// Whether a picture *inside an answer* may be read off the computer.
    ///
    /// The same capability as the preview page, because it is the same bytes:
    /// the picture is a file on the computer, and on a relay link those bytes
    /// are the project's bandwidth. So the rule is the preview's rule -- paid,
    /// or a local-network link -- and a picture free of charge on a relay would
    /// be a hole in the plan rather than a feature.
    ///
    /// Kept as its own name even though it is an alias today: what the view asks
    /// is "may I draw this?", and that question is allowed to grow a case the
    /// preview page never has.
    var inlinePicturesUnlocked: Bool { previewUnlocked }

    // MARK: - Server choice

    /// Save a new server choice, and deal with the consequences of a switch.
    ///
    /// The account and the pairings are kept, as the contract says. What a
    /// switch does change is where a tunnel is dialled: the pairings already
    /// stored belong to the server that was configured when they were made, so
    /// a live connection is closed and the operator is told that the computer
    /// has to be paired again. A same-mode edit of the origin is the same fact
    /// -- the old room does not exist on the new server.
    ///
    /// - Parameter selection: the choice to save. A self-hosted choice without
    ///   a usable origin is refused rather than written.
    /// - Returns: whether the choice was saved.
    @discardableResult
    func updateServerSelection(_ selection: ServerSelection) -> Bool {
        guard !selection.isSelfHosted || selection.normalizedOrigin != nil else { return false }
        var next = selection
        if let normalized = selection.normalizedOrigin { next.origin = normalized }
        next.pin = selection.pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next != serverSelection else { return true }

        let previous = serverSelection
        serverSelection = next
        // The announcement socket is an account feature whose lifetime is the
        // session's. A switch to self-hosted has to close it, and a switch
        // back has to reopen it once there is a token.
        syncAnnouncements()

        let needsRepair = previous.mode != next.mode
            || (next.isSelfHosted && previous.normalizedOrigin != next.normalizedOrigin)
        if needsRepair {
            if connection != nil { disconnectCurrent() }
            serverChangeNotice = String(
                localized: "Server changed. Pair your computer again for this server; the account and the existing pairings are kept.",
            )
        }
        log.add(
            .settings,
            "server: " + (next.isSelfHosted ? "self-hosted \(next.normalizedOrigin ?? "?")" : "official"),
        )
        return true
    }

    /// Say that a server switch has been read.
    func clearServerChangeNotice() {
        serverChangeNotice = nil
    }

    /// The pairings that belong to the configured server.
    ///
    /// Official includes its relayed and direct pairings. A self-hosted server
    /// requires the pairing's relay origin to equal the selected normalized
    /// origin exactly. A direct pairing has no origin to prove and therefore
    /// stays off the self-hosted onboarding roster.
    ///
    /// The developer relay counts as "the configured server" while it is on.
    /// A pairing made against it records the experimental origin, and the move
    /// onto the online relay (`rememberRelayBaseURL`) deliberately refuses to
    /// run in developer mode -- so without this exception the phone would
    /// decline to open, on its next launch, the pairing it had just made.
    var hostsOnCurrentServer: [PairedHost] {
        if isSelfHosted {
            guard let origin = selfHostedOrigin else { return [] }
            return hosts.filter { host in
                guard let baseURL = host.baseURL else { return false }
                return RelayTier.canonicalOrigin(baseURL) == origin
            }
        }
        return hosts.filter { host in
            guard let baseURL = host.baseURL else { return true }
            return RelayTier.isPublicRelay(baseURL)
                || DeveloperRelay.isDeveloperRelay(baseURL)
        }
    }

    /// The current server and directory readers for the onboarding coordinator
    /// and its view.
    func onboardingBootstrapEnvironment() -> OnboardingBootstrapEnvironment? {
        OnboardingBootstrapEnvironment(model: self)
    }

    /// The computers that are online on the configured self-hosted relay.
    ///
    /// - Returns: the list, or the reason it could not be read.
    func selfHostedDesktops() async -> Result<[SelfHostedDesktop], SelfHostedDirectoryError> {
        guard let origin = selfHostedOrigin else { return .failure(.invalidOrigin) }
        return await SelfHostedDirectoryClient(origin: origin, pin: serverSelection.pin).list()
    }

    /// Why a self-hosted pairing did not complete.
    enum SelfHostedPairFailure: Error, Equatable {
        /// No self-hosted server is configured.
        case notConfigured
        /// The code is not the six-to-twelve character form the computer shows.
        case invalidCode
        /// The computer answered, and the answer is in the message.
        case pairingFailed(String)
    }

    /// Pair with a computer found on the self-hosted relay.
    ///
    /// The relay's directory only discovers; the code the computer shows is
    /// still what authorises the pairing. This builds the same target a QR
    /// would carry (``PairingURI/selfHosted(origin:room:code:name:)``) and
    /// hands it to the ordinary ``pair(with:deviceName:)`` path, so a
    /// discovered computer and a scanned one take one code path.
    ///
    /// - Parameters:
    ///   - desktop: the computer, as the directory listed it.
    ///   - code: the code shown on that computer.
    /// - Returns: the stored pairing, or the reason it failed.
    func pairSelfHosted(
        desktop: SelfHostedDesktop,
        code: String,
    ) async -> Result<PairedHost, SelfHostedPairFailure> {
        guard let origin = selfHostedOrigin else { return .failure(.notConfigured) }
        let code = Self.normalizedPairingCode(code)
        guard Self.isPlausiblePairingCode(code) else { return .failure(.invalidCode) }
        guard let target = PairingURI.selfHosted(
            origin: origin,
            room: desktop.room,
            code: code,
            name: desktop.name,
        ) else {
            return .failure(.invalidCode)
        }
        guard let paired = await pair(with: target, deviceName: Self.deviceName) else {
            let message: String
            if case .failed(let reason) = phase, !reason.isEmpty {
                message = reason
            } else {
                message = String(localized: "The computer could not be paired. Check the code and try again.")
            }
            return .failure(.pairingFailed(message))
        }
        log.add(.connection, "paired with \(desktop.name) on the self-hosted relay")
        return .success(paired)
    }

    /// A pairing code as the computer means it: uppercase, and without the
    /// dashes and spaces the display form carries.
    /// - Parameter code: what was typed.
    /// - Returns: the canonical form.
    static func normalizedPairingCode(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Whether a normalised code is long enough to be worth sending.
    ///
    /// The contract and the guide call it a six-digit code. The desktop's own
    /// generator (`PairingCode` in AGI Mizar) emits eight Crockford
    /// characters today, so the accepted window covers both rather than
    /// rejecting a code a newer desktop shows.
    /// - Parameter code: the normalised code.
    /// - Returns: whether it is plausible.
    static func isPlausiblePairingCode(_ code: String) -> Bool {
        (6...12).contains(code.count)
    }

    /// Start the account for this launch.
    ///
    /// Official: the ordinary start, which refreshes a stored session. Self-
    /// hosted: the stored profile is read but nothing is sent, because a
    /// self-hosted server has no account service to ask -- and the account
    /// itself is kept for the day the operator switches back.
    func startAccount() async {
        if isSelfHosted {
            account.startOffline()
            announcements.update(token: nil, active: false)
        } else {
            await account.start()
        }
    }

    /// Refresh the account when the app returns to the foreground, unless this
    /// phone is on a server that has no account service.
    func refreshAccountOnForeground() async {
        guard !isSelfHosted else { return }
        await account.refreshOnForeground()
    }

    /// Which agent this phone opened on the computer, when it chose one.
    ///
    /// A computer runs three agents and they share nothing, so "the Mac's
    /// sessions" is not a thing: it is DSH's sessions, or Claude Code's, or
    /// Codex's. This is the choice, and everything the computer sends back is
    /// filtered by it -- the session list, the workspace list, and the picker
    /// that starts work.
    ///
    /// Read from two places, in this order of authority: the choice is stored on
    /// the pairing (so it survives a relaunch, which is the bug that made the
    /// list look random), and `host.info.engine` overwrites it, because a token
    /// the relay minted is scoped on the computer's side and that is what the
    /// arriving rows were actually filtered by. `nil` is "all agents" -- an older
    /// host, or a pairing nobody has chosen for yet.
    private(set) var engineScope: AgentEngine?

    /// Which surface of ``engineScope`` the list is showing.
    ///
    /// The host scopes a connection by engine, because that is what its token
    /// and session index are keyed by. The UI's GUI/CLI rows need one more
    /// bit: GUI transcripts (`source` is `claude_desktop` / `codex_desktop`)
    /// and CLI conversations are different destinations under one engine.
    /// DSH, OpenCode, Grok and Antigravity have no split, so their value is always `nil`.
    private(set) var surfaceScope: AgentSurface?

    /// What the computer last said about each agent's bridge.
    ///
    /// The lamp reads `engaged` from here, never from "is a turn running". The
    /// dictionary is runtime state: a disconnected computer has no bridge, so
    /// it is cleared with the socket rather than persisted into the pairing.
    private(set) var enginePresence: [AgentEngine: HostEngine] = [:]
    /// Snapshot/event ordering and raw rows for this connection.
    @ObservationIgnored private var enginePresenceState = HostEnginePresenceState()

    /// The picker's selection, or `nil` for "all agents".
    var agentTarget: AgentTarget? {
        guard let engineScope else { return nil }
        return AgentTarget(engine: engineScope, surface: surfaceScope)
    }

    /// The destination covered by the full-screen Agent switch, when one is
    /// running or failed.
    private(set) var agentSwitchTarget: AgentTarget?

    /// Why the full-screen Agent switch stopped short of its destination.
    var agentSwitchError: String?

    private struct ConfirmedAgentScope {
        let tag: HostTag
        let reportedEngine: String?
    }

    @ObservationIgnored private let agentSwitchCoordinator = AgentSwitchCoordinator()
    @ObservationIgnored private var agentSwitchTask: Task<Void, Never>?
    @ObservationIgnored private var agentSwitchOriginalTarget: AgentTarget?
    @ObservationIgnored private var agentSwitchOriginalHostId: String?
    @ObservationIgnored private var agentSwitchOriginalHost: PairedHost?
    @ObservationIgnored private var agentSwitchOriginalPhase: Phase?
    @ObservationIgnored private var agentSwitchOriginalWasConnected = false
    @ObservationIgnored private var agentSwitchForcesReload = false
    @ObservationIgnored private var confirmedAgentScope: ConfirmedAgentScope?

    /// The sessions the host lists, newest activity first.
    private(set) var sessions: [SessionRow] = [] {
        didSet {
            // Every read of the list goes through here -- the first download,
            // a manual refresh, the poll itself, the empty list a disconnect
            // leaves -- so this is the one place the running poll learns
            // whether it is still wanted. Starting it from a view instead is
            // how there ends up being one poll per screen.
            updateRunningPoll()
            // The same read is the one thing that says a held prompt's turn has
            // ended. A prompt is only ever held while a turn runs, so a row that
            // says it no longer does is the moment to hand it over.
            deliverHeldPromptsIfDue()
        }
    }

    /// Whether `sessions` is a list somebody actually gave.
    ///
    /// The difference between "the computer says nothing is running" and "this app has
    /// not asked yet", which is invisible in the array itself and decides whether
    /// the Live Activity may take a check down or start one. True once a stored
    /// index has been loaded or a `session.list` has come back, and false again
    /// when the machine is disconnected, because then the list is nobody's
    /// answer.
    private(set) var sessionsAreKnown = false

    /// The last thing that went wrong without being fatal.
    ///
    /// Separate from `phase`, and that separation is the fix for a real bug: a
    /// failed refresh used to set the whole app to `.failed`, so one dropped
    /// request looked exactly like the connection dying. Worse, the screen it
    /// landed on offered "Pair again", which forgot the pairing -- which is why
    /// a transient error could cost the operator their setup entirely.
    private(set) var lastError: String?

    /// Why the connection itself is down, when it is.
    ///
    /// One slot was not enough. A reconnect that fails writes the reason here,
    /// and the request that failed *because* the socket is gone then writes its
    /// own, smaller reason into ``lastError`` -- so the banner explained the
    /// computer by way of one dropped read. The connection's own sentence wins
    /// while the connection is down, because it is the one that is about the
    /// thing the operator is trying to fix.
    ///
    /// Cleared the moment a socket opens, so it cannot outlive its cause.
    private(set) var connectionError: String?

    /// The same failure as ``connectionError``, shaped for the sidebar's link
    /// bar: which devices to draw and which segment carries the cross.
    ///
    /// A second slot rather than parsing the sentence back: the sentence is
    /// written for a person and its wording is free to change, while the cross
    /// has to stay on the hop that actually failed. Both are written from the
    /// same ranked route, at the same moment, so they cannot disagree.
    private(set) var linkFailure: LinkStatus?

    /// Whether the relay said this account has spent its daily traffic.
    ///
    /// Set from the socket's close reason, because that is where the relay puts
    /// it: `1008 traffic allowance spent`. The alert is dismissible and stays
    /// down until the next close, so a reconnect loop cannot stack popups.
    var trafficNotice = false

    /// Whether `start()` has run. The login gate defers the first connect until
    /// somebody is signed in, and the view that does it may appear more than once.
    private var hasStarted = false

    /// Whether this process has finished its one-time `-mizarFreshStart` wipe.
    ///
    /// Root waits for this before it reads the account or decides the guide.
    /// The wipe used to live inside ``start()``, which only runs after the
    /// guide is marked done, so the same flag deleted a completion it had
    /// already let the operator finish.
    private(set) var launchResetFinished = true

    /// The one debug wipe for this process. `nil` when the launch is not a
    /// fresh start. ``start()`` waits for it and does not run it again.
    private var launchResetTask: Task<Void, Never>?

    /// The one first-connect task.
    ///
    /// Unstructured on purpose: a `.task` in a view is cancelled when that view
    /// goes away, and a pairing cancelled halfway lands on "Cannot reach the
    /// computer" with an empty reason -- which is exactly what a launch looked
    /// like whenever the root view re-laid out during the handshake. This task
    /// belongs to the model, not to a screen.
    private var startTask: Task<Void, Never>?

    /// Whether a reconnect is in flight, so the UI can say so.
    var reconnecting: Bool { reconnectCoordinator.isRunning }

    /// DSH's own title for a session, by id.
    ///
    /// Not in `session.list` -- the host assigns a title once a model has read
    /// the conversation, and it arrives with `session.stats`. Without it every
    /// row in a workspace showed the same string, because the workspace *is* the
    /// working directory: five sessions all reading "DSH-Mizar" tells you
    /// nothing about which is which.
    private(set) var titles: [String: String] = [:]

    /// The workspaces DSH has, as it last reported them.
    ///
    /// Kept because the session list cannot answer this on its own: a session
    /// outlives the workspace it was created in, so grouping sessions by their
    /// working directory draws a row for a workspace the operator deleted. From
    /// the machine this was reported from, DSH had 4 workspaces and the phone
    /// showed 10 — and every one of the ten was offered as a place to start a
    /// new session, which is the version of it that was reported twice.
    ///
    /// `nil` means the host has not said, and the screen falls back to grouping
    /// sessions on their working directory. An empty array means it said it has
    /// none, which is an answer and draws nothing. A failure here must never
    /// remove a workspace somebody is using, which is why the distinction is
    /// carried this far rather than collapsed into "no rows".
    private(set) var workspaces: [WorkspaceRow]?

    /// The session list, as sections.
    var workspaceGroups: [WorkspaceGroup] {
        WorkspaceCatalog.groups(
            sessions: sessions,
            workspaces: visibleWorkspaces,
            selectedSessionId: selectedSessionId,
        )
    }

    /// Where a new session can be started.
    ///
    /// The host's workspaces, not the directories its sessions have happened to
    /// use: a deleted workspace leaves its session log behind, so the two are not
    /// the same list and the difference is exactly the report this answers.
    var workspaceChoices: [WorkspaceChoice] {
        WorkspaceCatalog.choices(sessions: sessions, workspaces: visibleWorkspaces)
    }

    /// Workspaces with no session on the chosen surface are not destinations
    /// for it. A workspace that does not name its session ids is left alone:
    /// "unknown" is not "empty".
    private var visibleWorkspaces: [WorkspaceRow]? {
        guard surfaceScope != nil, let workspaces else { return workspaces }
        let ids = Set(sessions.map(\.sessionId))
        return workspaces.filter { row in
            guard let sessionIds = row.sessionIds else { return true }
            return sessionIds.contains(where: ids.contains)
        }
    }

    /// How many workspaces this phone is showing, in one line.
    ///
    /// In the refresh sheet, under the progress, because that is the number the
    /// operator can check against their computer without leaving the screen they are
    /// already on. The two cases are said differently on purpose: "the computer has
    /// not said" is not "zero", and the whole bug this answers came from those
    /// two being treated as the same thing.
    ///
    /// The conversations the host has no workspace for are counted on the same
    /// line, because they are a heading on the list above it: an operator
    /// comparing figures would otherwise find one section more than the number
    /// they were given, and conclude the count was wrong.
    var workspaceCountLine: String {
        guard let workspaces else { return String(localized: "Workspaces: the computer has not said") }
        let named = String(format: String(localized: "Workspaces: %lld"), workspaces.count)
        let unclaimed = workspaces.isEmpty
            ? 0
            : (workspaceGroups.first(where: \.isUnclaimed)?.sessions.count ?? 0)
        guard unclaimed > 0 else { return named }
        return named + String(format: String(localized: " · %lld not in a workspace"), unclaimed)
    }

    /// Take the titles a session list already carries.
    ///
    /// The rows used to carry none, so every name on the phone came from a
    /// `session.stats` call -- one round trip per row, paid by both the sidebar
    /// and the whole history sync. A host new enough to send `title` makes the
    /// read unnecessary; an older one sends nothing and the fallback in
    /// ``loadTitles(for:)`` still asks.
    ///
    /// - Parameter rows: the list that was just read.
    private func adoptTitles(from rows: [SessionRow]) {
        // Built as one value and assigned once: `titles` is observed, and a
        // dictionary written key by key notifies the sidebar once per row -- on
        // a 342-session machine that is 342 reasons to redraw the list that was
        // just read, which is the class of cost this whole change is about.
        var merged = titles
        for row in rows {
            guard let title = row.title, !title.isEmpty else { continue }
            merged[row.sessionId] = title
        }
        if merged != titles {
            titles = merged
        }
    }

    /// Fetch titles for sessions that do not have one yet.
    ///
    /// Concurrently, and only for the sessions actually on screen, because this
    /// is one request per session and a workspace can hold dozens.
    ///
    /// - Parameter sessionIds: the sessions to look up.
    func loadTitles(for sessionIds: [String]) async {
        let missing = sessionIds.filter { sessionId in
            guard !isHistoricalSession(sessionId) else { return false }
            guard titles[sessionId] == nil else { return false }
            // A session with no title and no activity yet has nothing to fetch:
            // `session.stats` would answer with the same `null` the row already
            // said, at the cost of a round trip. This is not "blank means no
            // title forever" -- the row stops being blank the moment the host
            // records a turn, and the next read asks then.
            if sessions.first(where: { $0.sessionId == sessionId })?.blank == true {
                return false
            }
            return true
        }
        guard !missing.isEmpty, connection != nil else { return }
        // One at a time. A task group across the actor trips Swift 6's
        // region-based isolation checker, and the caller only ever asks for the
        // rows it is about to draw -- ten of them.
        var learned = false
        for sessionId in missing {
            guard let frame = await stats(for: sessionId) else { continue }
            if let title = frame.title, !title.isEmpty {
                titles[sessionId] = title
                learned = true
            }
        }
        // Titles are one request per session over a link that may not answer;
        // a title that has been learned once is kept, so the second visit to a
        // workspace is not a second round of requests that can fail.
        if learned { await persistIndex() }
    }

    /// What a sync is doing, or `nil` when none is.
    ///
    /// A refresh used to be a spinner with no end and no idea how far along it
    /// was, over a link that can be a phone on cellular. Saying which session of
    /// how many is the difference between waiting and wondering.
    private let conversationSyncCoordinator = ConversationSyncCoordinator()
    var syncProgress: SyncProgress? { conversationSyncCoordinator.progress }

    typealias SyncProgress = ConversationSyncCoordinator.Progress

    /// Whether a sync is running.
    var isSyncing: Bool { syncProgress != nil }

    /// How far the running sync has got, for the button that started it.
    ///
    /// `nil` until the pass knows how many sessions it has: a ring filled to a
    /// made-up fraction is a ring that lies about where it is, and the glyph
    /// draws an unknown fraction as a turning arc instead.
    var syncFraction: Double? {
        guard let progress = syncProgress, progress.total > 0 else { return nil }
        return progress.fraction
    }

    /// How many automatic passes are on the socket.
    ///
    /// A counter, not a flag: a launch's first read can contain a reconnect,
    /// which runs a pass of its own, and the inner one finishing must not take
    /// the outer one's state with it.
    private var automaticRefreshes = 0

    /// Whether a pass nobody tapped is running -- a launch's first read, or the
    /// return to the foreground.
    ///
    /// The sidebar's refresh button reads this. Those passes are the app getting
    /// current by itself, and before this they were invisible: the button looked
    /// idle while a full read ran behind it, so a tap that the socket could not
    /// answer looked like a button that did nothing at all.
    var autoRefreshing: Bool { automaticRefreshes > 0 }

    /// Why the last sync produced nothing to report, when it did.
    ///
    /// The window that reports a refresh has a branch for "there is nothing
    /// running right now", and before this that branch said "Up to date. Every
    /// conversation on this computer is stored on this phone." -- which is a claim
    /// about the operator's data, made out of a request that was never sent.
    /// Tapping refresh with the computer unreachable said it.
    var syncProblem: String? { conversationSyncCoordinator.problem }

    /// Whether there is a stored session list for the current machine.
    ///
    /// This is what decides whether an unreachable computer is a dead end or a
    /// banner over data that is still here. The phone is opened on trains, in
    /// lifts and on the far side of a relay having a bad day, and a screen that
    /// replaces a conversation the operator already has with "cannot reach the
    /// computer" is a screen that threw away the answer to the question they opened
    /// it with.
    /// Whether a stored index has been read for this pairing.
    private(set) var hasStoredIndex = false
    /// Kept true after the operator explicitly switches agents on the open
    /// computer while offline, so an agent with no cached sessions yet stays
    /// inside the shell instead of bouncing out to ``UnreachableView``.
    private(set) var browsingOfflineAgent = false

    /// The thing that is currently wrong, if anything.
    ///
    /// One accessor for two sources -- a failure of the connection itself and a
    /// request that did not land. It no longer has a banner of its own: the
    /// sidebar draws the connection as a picture (``linkStatus``) and lets
    /// request failures go to the log, so this is read where a sentence is still
    /// the right shape -- the failure screen, and a picker that has nothing else
    /// to say.
    var problem: String? {
        if let connectionError { return connectionError }
        if case .failed(let message) = phase { return lastError ?? message }
        return lastError
    }

    /// The sidebar's link bar, or `nil` when there is nothing to draw.
    ///
    /// Three facts, in this order: a dial that failed says which segment broke
    /// and which devices to draw; a live socket says which route it is on and
    /// that it is breathing; anything else is a dial in progress, drawn in the
    /// shape the pairing is most likely to land in.
    ///
    /// `nil` for the on-device agent (the frames never leave the process, so
    /// there is no link to draw) and for an unpaired phone (no devices at all).
    var linkStatus: LinkStatus? {
        guard !isLocalAgentMode, host != nil else { return nil }
        if let linkFailure { return linkFailure }
        let topology = activeEndpoint.map(Self.topology(of:))
            ?? LinkStatus.plannedTopology(for: host)
        if isConnected {
            return LinkStatus(
                topology: topology,
                connected: true,
                broken: nil,
                label: topology == .relay ? .connectedRelay : .connectedDirect,
            )
        }
        return LinkStatus(topology: topology, connected: false, broken: nil, label: .connecting)
    }

    /// Whether this pairing's first download is running.
    ///
    /// A flag rather than a second set of numbers: the full-screen view draws
    /// the same progress the sheet does, and two trackers would be two things to
    /// keep in step for no gain. `nil`-ing `syncProgress` between the phases of
    /// a sync is why this cannot simply be `syncProgress != nil`.
    private(set) var firstLoad = false
    /// Changes even when navigation leaves and later returns to the same id.
    private var selectionGeneration: UInt64 = 0
    /// The session the conversation screen is showing.
    var selectedSessionId: String? {
        didSet {
            guard selectedSessionId != oldValue else { return }
            stopSessionQueuePump()
            selectionGeneration &+= 1
            // The window is part of what a launch should restore: iOS can end
            // a suspended app while it is in the background, and coming back
            // must not be indistinguishable from a fresh install. An explicit
            // back to the home page writes the empty string, which is just as
            // much a remembered choice.
            UserDefaults.standard.set(
                selectedSessionId ?? "",
                forKey: "lastSession." + (host?.hostId ?? "local"),
            )
            // Dropped rather than kept: the cards on screen belong to the session
            // being left, and the read below is what puts this one's up.
            pendingState.clear()
            // The turn evidence belongs to the conversation that was open. The
            // list still says what it says, but a poll that was only up because
            // of the page the operator just left has nothing left to watch.
            openConversationTurnIsRunning = false
            updateRunningPoll()
            Task { await refreshInteractions() }
            // The drawer's projection belongs to the conversation being left.
            // Aimed here as well as from `host`'s observer, because the two
            // changes are independent: a switch of conversation on the same
            // computer is the common one.
            focusSessionInfo()
        }
    }
    /// Everything waiting on the operator right now.
    ///
    /// The host pushes `interactions.changed` the moment its pending set moves,
    /// so this is normally current within a round trip. The timer below is the
    /// safety net for a notification lost to a dropped socket, not the mechanism.
    ///
    /// Scoped to the machine it came from, and that is not bookkeeping: a
    /// question read on one computer and drawn under another is an approval card over
    /// a session that is not on this machine at all. It is the same defect the
    /// session screen had, one level up.
    private var pendingState = HostScoped<PendingInteractions>()

    /// See ``pendingState``.
    var pending: PendingInteractions? { pendingState.value(for: currentTag) }
    /// What each session was last told to use, so the picker can show it.
    ///
    /// Not persisted: it is a display of what this app asked for, and after a
    /// relaunch the plugin's own config is the truth. Showing a stale tick would
    /// be worse than showing none.
    private(set) var modelChoice: [String: ModelChoice] = [:]

    /// Background tasks last read for each session.
    ///
    /// An older host, or a dropped socket, leaves the list already on screen.
    /// Emptiness is an answer the host actually gave, not a failed read.
    private(set) var backgroundTasksBySession: [String: [SessionBackgroundTask]] = [:]

    /// Model and effort switches this phone applied, before the host echoes them.
    ///
    /// The stream draws these as rules. ``ConversationNoticeFold/supplemental``
    /// drops one once the host's own notice says the same thing.
    private(set) var localSessionNotices: [String: [ConversationItem]] = [:]

    /// A provider, model and reasoning effort as chosen on this device.
    struct ModelChoice: Sendable, Equatable {
        let provider: String
        let model: String
        let effort: String?
    }

    /// The model the next session started from the home screen will use.
    ///
    /// The home pane is where a session is aimed before it exists, and the host's
    /// `session.create` takes no model -- so the choice is held here and applied
    /// between the create and the first prompt. See ``startSession(cwd:prompt:)``.
    ///
    /// Not persisted, for the same reason ``modelChoice`` is not: after a
    /// relaunch the plugin's own config is the truth. It does survive from one
    /// session to the next, because choosing a model is a preference about the
    /// work rather than about one conversation.
    private(set) var newSessionModel: ModelChoice?

    /// Choose the model for the next session.
    ///
    /// Nothing is sent. There is no session to send it to yet, and a call that
    /// pretended otherwise would be a switch reported as taken before it could
    /// be.
    ///
    /// - Parameters:
    ///   - provider: the provider id.
    ///   - model: the model id.
    ///   - effort: the reasoning level, or `nil` for the provider default.
    func chooseNewSessionModel(provider: String, model: String, effort: String?) {
        newSessionModel = ModelChoice(provider: provider, model: model, effort: effort)
    }

    /// The route this phone last had the host accept, in the kit's own shape.
    ///
    /// The composer bar and the model picker both name the route through this,
    /// so the button behind the sheet and the sheet itself cannot disagree.
    ///
    /// - Parameter sessionId: the session, or `nil` for the session the home
    ///   screen is about to start.
    /// - Returns: the accepted route, or `nil` when this phone has chosen nothing.
    func chosenModelSelection(for sessionId: String?) -> ModelSelection? {
        if let sessionId,
           let scope = sessionSettingsScope(for: sessionId),
           sessionSettings.scope == scope,
           let pending = sessionSettings.pendingConfiguration?.model {
            return pending
        }
        let choice: ModelChoice?
        if let sessionId {
            choice = modelChoice[sessionId]
        } else {
            choice = newSessionModel
        }
        guard let choice else { return nil }
        return ModelSelection(
            provider: choice.provider,
            model: choice.model,
            reasoningEffort: choice.effort,
        )
    }

    /// Background tasks for one session, running first.
    func backgroundTasks(for sessionId: String) -> [SessionBackgroundTask] {
        SessionBackgroundTask.ordered(backgroundTasksBySession[sessionId] ?? [])
    }

    /// In-memory model and effort rules that the host has not echoed yet.
    func supplementalNotices(for sessionId: String) -> [ConversationItem] {
        localSessionNotices[sessionId] ?? []
    }

    /// The models this host offers, and which host said so.
    ///
    /// Read once per connection and kept, so the machine it was read from is
    /// part of the value: switching computers used to draw the first computer's models in
    /// the second computer's picker, and the picker never asks again.
    /// The scoped model/permission cache and durable pending settings for the
    /// selected conversation.
    @ObservationIgnored let sessionSettings = SessionSettingsController()
    @ObservationIgnored private lazy var sessionQueueRunner = SessionQueueRunner(
        controller: sessionSettings,
    )
    @ObservationIgnored private lazy var sessionCreateRecoveryRunner = SessionCreateRecoveryRunner(
        controller: sessionSettings,
    )
    @ObservationIgnored private var sessionQueuePumpTask: Task<Void, Never>?
    private var modelCatalogState = HostScoped<ModelCatalog>()
    /// See ``modelCatalogState``.
    var modelCatalog: ModelCatalog? {
        sessionSettings.modelCatalog ?? modelCatalogState.value(for: currentTag)
    }
    /// Why the last model-catalogue read failed, if it did.
    ///
    /// `loadCatalogs()` is called from several surfaces, so the failure lives
    /// beside the catalogue instead of in each view: the picker must stop
    /// pretending to load and say what went wrong, not silently retry the same
    /// request on every tap.
    private(set) var modelCatalogError: String?
    /// The permission presets this host offers, and which host said so.
    private var permissionCatalogState = HostScoped<PermissionCatalog>()
    /// See ``permissionCatalogState``.
    var permissionCatalog: PermissionCatalog? {
        sessionSettings.permissionCatalog ?? permissionCatalogState.value(for: currentTag)
    }

    /// The current local settings intent, if the computer has not confirmed it.
    var pendingSessionSettings: SessionTurnConfiguration? {
        sessionSettings.pendingConfiguration
    }

    /// The last configuration confirmed by an authoritative settings response.
    var confirmedSessionSettings: SessionTurnConfiguration? {
        sessionSettings.confirmedConfiguration
    }

    /// The selected conversation's durable send operations.
    var queuedComposerOperations: [SessionQueuedOperation] {
        sessionSettings.queuedOperations
    }

    /// Stable turn ids proven by a completed queue receipt.
    ///
    /// A running or accepted response is absent here. Views call
    /// ``consumeProvenTurnReceipt(for:)`` after applying one exactly once.
    private(set) var provenTurnReceipts: [SessionOperationID: String] = [:]

    func consumeProvenTurnReceipt(
        for operationID: SessionOperationID,
    ) -> String? {
        provenTurnReceipts.removeValue(forKey: operationID)
    }

    /// The shared pending/confirmed/query state for the selected conversation.
    var sessionSettingsPhase: SessionSettingsAuthorityPhase {
        sessionSettings.phase
    }

    /// The cached host/agent capability for the selected session.
    var sessionSettingsCapability: RemoteFeatureCapability {
        sessionSettings.settingsCapability
    }

    /// The cached durable-queue capability for the selected session.
    var sessionQueueCapability: RemoteFeatureCapability {
        sessionSettings.queueCapability
    }

    /// Project `host.info` capability names into the selected scoped cache.
    func updateSessionFeatureCapabilities(
        settings: RemoteFeatureCapability,
        queue: RemoteFeatureCapability,
    ) async {
        guard let sessionId = selectedSessionId,
              let scope = sessionSettingsScope(for: sessionId) else {
            return
        }
        await sessionSettings.updateCapabilities(
            scope: scope,
            capabilities: SessionFeatureCapabilities(
                settings: settings,
                queue: queue,
            ),
        )
    }

    /// Enqueue a remote composer send without transmitting it.
    ///
    /// Bytes are copied from the transient composer draft into an app-owned
    /// durable file before the operation is written. Hypatia's composer should
    /// treat a non-`nil` result as locally queued, not as a proven handoff.
    func enqueueComposerMessage(
        text: String,
        attachments drafts: [AttachmentDraft],
        sessionId: String,
        mode: PromptMode = .queue,
    ) async -> SessionQueuedMessage? {
        guard !isHistoricalSession(sessionId),
              !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId) else {
            return nil
        }
        switch sessionQueueCapability {
        case .hostMissing:
            lastError = String(localized: "Update AGI Mizar on the computer to use the durable send queue.")
            return nil
        case .agentUnsupported:
            lastError = String(localized: "This agent does not support the durable send queue.")
            return nil
        case .supported, .unknown:
            break
        }
        guard let configuration = sessionSettings.enqueueConfiguration,
              let revision = sessionSettings.enqueueExpectedRevision else {
            lastError = String(localized: "The computer has not provided the settings needed to queue this message.")
            return nil
        }
        guard !text.isEmpty || !drafts.isEmpty else { return nil }

        var storedURLs: [URL] = []
        do {
            let attachments = try drafts.map { draft in
                let attachment = try persistQueuedAttachment(draft)
                storedURLs.append(URL(fileURLWithPath: attachment.localReference))
                return attachment
            }
            let message = try await sessionSettings.enqueueMessage(
                scope: scope,
                text: text,
                expectedRevision: revision,
                expectedTurnConfig: configuration,
                attachments: attachments,
                mode: mode,
            )
            startSessionQueuePump()
            if !drafts.isEmpty {
                let promptText = AttachmentDraft.promptText(text, drafts: drafts)
                SentMediaStore.shared.record(
                    drafts: drafts,
                    promptText: promptText,
                    rawUserText: text,
                    sessionId: sessionId,
                )
                DeliveredAttachments.record(
                    drafts.map { DeliveredAttachment(isImage: $0.isImage, name: $0.name) },
                    for: promptText,
                )
            }
            return message
        } catch {
            for url in storedURLs {
                try? FileManager.default.removeItem(at: url)
            }
            lastError = String(localized: "The message could not be queued durably.")
            log.add(.request, "composer enqueue failed: \(String(describing: error))")
            return nil
        }
    }

    /// Cancel a locally queued send and keep its editable draft.
    func cancelQueuedComposerMessage(
        _ operationID: SessionOperationID,
        sessionId: String,
    ) async -> Bool {
        guard !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId) else {
            return false
        }
        do {
            _ = try await sessionSettings.cancelQueuedMessage(
                scope: scope,
                operationID: operationID,
            )
            return true
        } catch {
            lastError = String(localized: "The queued message could not be cancelled.")
            return false
        }
    }

    /// Resume a queue item that is waiting only for explicit confirmation.
    func resumeQueuedComposerMessage(
        _ operationID: SessionOperationID,
        sessionId: String,
    ) async -> Bool {
        guard !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId) else {
            return false
        }
        do {
            _ = try await sessionSettings.resumeQueuedMessage(
                scope: scope,
                operationID: operationID,
            )
            return true
        } catch {
            lastError = String(localized: "The queued message is waiting for another decision.")
            return false
        }
    }

    /// Read the current settings authority for a conflict without changing the
    /// queued operation. Hypatia presents this value before asking for a choice.
    func revalidateSessionPermission(
        operationID: SessionOperationID,
        sessionId: String,
    ) async -> SessionObservedSettings? {
        guard !isLocalAgentMode,
              let connection,
              let scope = sessionSettingsScope(for: sessionId) else {
            return nil
        }
        let rpc = SessionSettingsRPC { method, payload in
            try await connection.request(method, payload: payload)
        }
        return await sessionSettings.observePendingPermission(
            scope: scope,
            operationID: operationID,
            rpc: rpc,
        )?.observed
    }

    /// Build the explicit permission review shown by Hypatia's UI.
    func reviewQueuedPermission(
        operationID: SessionOperationID,
        sessionId: String,
    ) async -> SessionPermissionReviewProjection? {
        guard let scope = sessionSettingsScope(for: sessionId),
              let operation = await sessionSettings.operation(
                  scope: scope,
                  operationID: operationID,
              ),
              let observed = await revalidateSessionPermission(
                  operationID: operationID,
                  sessionId: sessionId,
              ) else {
            return nil
        }

        let localConfiguration: SessionTurnConfiguration
        let canRetryLocal: Bool
        switch operation.kind {
        case .updateSettings(let configuration, _):
            localConfiguration = configuration
            if case .paused(.permissionVerificationRequired) = operation.state {
                canRetryLocal = true
            } else {
                canRetryLocal = false
            }
        case .sendMessage(_, let snapshot, _, _, _, _):
            localConfiguration = snapshot
            canRetryLocal = false
        case .createSession, .stopRun:
            return nil
        }

        switch operation.state {
        case .paused(.permissionVerificationRequired), .conflict:
            break
        case .paused:
            // A downgrade is not a revalidation conflict. The UI must offer
            // "send under current permission" or "cancel" explicitly.
            break
        default:
            return nil
        }
        return SessionPermissionReviewProjection(
            operationID: operationID,
            localConfiguration: localConfiguration,
            observed: observed,
            canAdoptObserved: true,
            canRetryLocalAtObservedRevision: canRetryLocal,
            canCancel: true,
        )
    }

    /// Apply the person's explicit permission decision and restart the pump.
    func resolveSessionPermission(
        operationID: SessionOperationID,
        sessionId: String,
        action: SessionPermissionResolutionAction,
    ) async -> Bool {
        guard !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId) else {
            return false
        }
        let rpc: SessionSettingsRPC?
        if case .cancel = action {
            rpc = nil
        } else {
            guard let connection else { return false }
            rpc = SessionSettingsRPC { method, payload in
                try await connection.request(method, payload: payload)
            }
        }
        do {
            _ = try await sessionSettings.resolvePermissionAction(
                scope: scope,
                operationID: operationID,
                action: action,
                rpc: rpc,
            )
            startSessionQueuePump()
            return true
        } catch {
            lastError = String(localized: "The permission decision could not be saved.")
            return false
        }
    }

    /// Upload one attachment and persist the host's verified reference.
    ///
    /// This does not dispatch the prompt. The queue remains unsubmittable until
    /// every attachment has an uploaded state.
    func uploadQueuedAttachment(
        operationID: SessionOperationID,
        attachmentID: String,
        sessionId: String,
        progress: (@Sendable (Double) -> Void)? = nil,
    ) async -> Bool {
        guard !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId),
              let operation = queuedComposerOperations.first(where: {
                  $0.id == operationID && $0.scope == scope
              }),
              case .sendMessage(_, _, _, _, let attachments, _) = operation.kind,
              let attachment = attachments.first(where: {
                  $0.id == attachmentID
              }) else {
            return false
        }
        guard let fileURL = queuedAttachmentURL(attachment),
              let data = try? Data(contentsOf: fileURL) else {
            lastError = String(localized: "That queued attachment is no longer available.")
            return false
        }
        do {
            try await sessionSettings.markQueuedAttachmentUploading(
                scope: scope,
                operationID: operationID,
                attachmentID: attachmentID,
            )
            let ref = try await uploadAttachment(
                data: data,
                kind: attachment.kind,
                name: attachment.name,
                mediaType: attachment.mediaType,
                sessionId: sessionId,
                progress: progress,
            )
            try await sessionSettings.recordQueuedAttachmentUploaded(
                scope: scope,
                operationID: operationID,
                attachmentID: attachmentID,
                ref: ref,
            )
            return true
        } catch {
            let code = (error as? MizarError)?.code ?? "UPLOAD_FAILED"
            try? await sessionSettings.recordQueuedAttachmentUploadFailure(
                scope: scope,
                operationID: operationID,
                attachmentID: attachmentID,
                code: code,
            )
            lastError = String(localized: "That attachment could not be uploaded.")
            return false
        }
    }

    /// Write `submitting` before the queue worker invokes the host.
    ///
    /// The caller must not call `session.prompt` or enqueue a second attempt if
    /// this returns `nil`.
    func prepareQueuedComposerMessage(
        _ operationID: SessionOperationID,
        sessionId: String,
    ) async -> SessionQueuedOperation? {
        guard !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId) else {
            return nil
        }
        do {
            return try await sessionSettings.prepareQueuedMessage(
                scope: scope,
                operationID: operationID,
            )
        } catch {
            lastError = String(localized: "The queued message is waiting for another decision.")
            return nil
        }
    }

    /// Persist the host receipt after the queue worker gets an authoritative
    /// accepted, query-only or rejected result.
    func recordQueuedComposerResult(
        _ result: SessionHostResult,
        operationID: SessionOperationID,
        sessionId: String,
    ) async -> Bool {
        guard !isLocalAgentMode,
              let scope = sessionSettingsScope(for: sessionId) else {
            return false
        }
        do {
            try await sessionSettings.recordQueuedMessageResult(
                scope: scope,
                operationID: operationID,
                result: result,
            )
            return true
        } catch {
            lastError = String(localized: "The queued message result could not be saved.")
            return false
        }
    }

    /// Build the exact pre-session/post-session operation-status payload.
    ///
    /// A self-host-auth request without a session must name the authenticated
    /// engine. The caller uses the engine identity, never the surface-qualified
    /// cache agent id.
    func sessionOperationStatusPayload(
        operationID: SessionOperationID,
        sessionId: String?,
    ) -> JSONValue? {
        SessionSettingsController.operationStatusPayload(
            operationID: operationID,
            sessionId: sessionId,
            engineId: engineScope?.rawValue ?? host?.engine,
        )
    }

    /// Advance the selected conversation's durable queue by one serial step.
    func runSessionQueuePump() async -> SessionQueueRunOutcome {
        guard !isLocalAgentMode else { return .noWork }
        // A cold launch can select the restored conversation before the account
        // session or host.info exists. Stopping here drops a message that was
        // saved offline. Wait and try again once those facts arrive.
        guard let connection,
              let sessionId = selectedSessionId,
              let scope = sessionSettingsScope(for: sessionId) else {
            return .deferred
        }
        if sessionQueueCapability == .unknown {
            _ = await loadSessionFeatureCapabilities()
        }
        if sessionQueueCapability == .unknown {
            return .deferred
        }
        let outcome = await sessionQueueRunner.run(
            scope: scope,
            rpc: MizarConnectionSessionQueueRPC(connection: connection),
            settingsCapability: sessionSettingsCapability,
            queueCapability: sessionQueueCapability,
        )
        if case .accepted(let operationID, let turnID?) = outcome {
            provenTurnReceipts[operationID] = turnID
        }
        return outcome
    }

    /// Resume a create submitted by an earlier process and bind its draft once.
    @discardableResult
    func recoverSubmittedSessionCreates() async -> Bool {
        guard !isLocalAgentMode,
              let connection,
              let agent = sessionSettingsScope(for: "__new__")?.agent,
              let engineId = engineScope?.rawValue ?? host?.engine else {
            return false
        }
        let outcome = await sessionCreateRecoveryRunner.run(
            agent: agent,
            engineId: engineId,
            rpc: MizarConnectionSessionQueueRPC(connection: connection),
        )
        guard case .recovered(let draft, let target) = outcome else {
            return false
        }
        await sessionSettings.focus(scope: target)
        if sessionSettings.queuedOperations.isEmpty {
            let settingsRPC = SessionSettingsRPC { method, payload in
                try await connection.request(method, payload: payload)
            }
            _ = await sessionSettings.refreshFromAuthority(
                scope: target,
                rpc: settingsRPC,
                supportsSettingsV1: sessionSettingsCapability != .hostMissing
                    && sessionSettingsCapability != .agentUnsupported,
            )
            if let revision = sessionSettings.confirmedRevision,
               let expected = sessionSettings.confirmedConfiguration
                ?? sessionSettings.pendingConfiguration {
                _ = try? await sessionSettings.enqueueMessage(
                    scope: target,
                    text: draft.text,
                    expectedRevision: revision,
                    expectedTurnConfig: expected,
                )
            }
        }
        let cwd = draft.workspacePath
            ?? sessions.first(where: { $0.sessionId == target.sessionId })?.cwd
            ?? ""
        adoptCreatedSession(
            target.sessionId,
            cwd: cwd,
            keeping: hostSessions,
            workspaces: workspaces,
        )
        pendingFirstPrompt[target.sessionId] = draft.text
        selectedSessionId = target.sessionId
        startSessionQueuePump()
        return true
    }

    /// Keep one serial pump alive while the selected conversation has work.
    func startSessionQueuePump() {
        guard sessionQueuePumpTask == nil else { return }
        sessionQueuePumpTask = Task { [weak self] in
            guard let self else { return }
            defer { sessionQueuePumpTask = nil }
            while !Task.isCancelled {
                let outcome = await runSessionQueuePump()
                switch outcome {
                case .noWork, .unsupported, .rejected:
                    return
                case .accepted:
                    continue
                case .waiting, .queryOnly, .deferred:
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                }
            }
        }
    }

    func stopSessionQueuePump() {
        sessionQueuePumpTask?.cancel()
        sessionQueuePumpTask = nil
    }

    /// Decode one operation receipt. Only a completed receipt exposes a
    /// confirmed turn id.
    nonisolated static func decodeSessionOperationReceipt(
        _ value: JSONValue,
    ) -> SessionOperationReceipt? {
        try? value.decoded(as: SessionOperationReceipt.self)
    }

    private func persistQueuedAttachment(
        _ draft: AttachmentDraft,
    ) throws -> SessionQueuedAttachment {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent(
            "MizarQueuedAttachments",
            isDirectory: true,
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
        )
        let id = UUID().uuidString.lowercased()
        let file = directory.appendingPathComponent(id)
        try draft.data.write(to: file, options: .atomic)
        return SessionQueuedAttachment(
            id: id,
            localReference: file.path,
            kind: draft.kind,
            name: draft.name,
            mediaType: draft.mediaType,
        )
    }

    private func queuedAttachmentURL(
        _ attachment: SessionQueuedAttachment,
    ) -> URL? {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent(
            "MizarQueuedAttachments",
            isDirectory: true,
        ).standardizedFileURL
        let target = URL(
            fileURLWithPath: attachment.localReference,
        ).standardizedFileURL
        guard target.path.hasPrefix(directory.path + "/") else { return nil }
        return target
    }

    // MARK: - Skills the computer's agents have

    /// Every skill the connected computer's agents offer, deduplicated by the host.
    ///
    /// Kept as the plain array the palette draws rather than as a
    /// ``AgentSkillCatalog``: the host id and scan time are separate facts (see
    /// below), and a view has no use for either.
    private(set) var agentSkills: [AgentSkill] = []
    /// When the host last scanned its skill directories, for the palette's footer.
    private(set) var agentSkillsScannedAt: Date?
    /// Whether this connection can answer `skill.catalog`; see ``syncAgentSkills(force:)``.
    private(set) var agentSkillSupport: AgentSkillSupport = .unknown
    /// The machine ``agentSkills`` belong to.
    ///
    /// Held so a cache read for the computer that was open a moment ago can
    /// never be published as the new one's list. Cleared and set again by
    /// ``loadCachedAgentSkills(for:)``; nothing else writes it.
    private var agentSkillHostId: String?
    /// `host.info`'s plugin report, read at most once per connection.
    ///
    /// The capability question is about the *host*, not the request, so a
    /// supported computer is not asked again on every refresh and an old one is
    /// not asked again at all until the socket is replaced.
    private var agentSkillPlugin: HostPlugin?
    /// The connection ``agentSkillPlugin`` was read over.
    ///
    /// A reconnect to the same machine is a new conversation with it, and the
    /// desktop may have been updated in between; the tag is what makes the
    /// cached answer expire.
    private var agentSkillPluginTag: HostTag?
    /// When the last catalog read was started, for the twenty-second throttle.
    ///
    /// Stamped before the network call rather than after it: a call that times
    /// out must not be repeated by the next screen that appears.
    private var agentSkillSyncStartedAt: Date?
    /// Whether what is in memory is also on disk.
    ///
    /// The merge's `changed` answer is "the fingerprints differed"; an answer
    /// that differs in nothing but its scan time is not a reason to rewrite the
    /// file. This is what distinguishes "the host said the same thing" from
    /// "nothing has ever been written".
    private var agentSkillsAreStored = false
    /// The per-machine cache: `Application Support/MizarSkills/<hostId>.json`.
    private let agentSkillStore = FileAgentSkillStore()
    /// How often an automatic skill read may run.
    ///
    /// Twenty seconds, because the triggers are screen-local -- a return to the
    /// foreground, the sidebar's refresh, the palette opening -- and several of
    /// them can fire inside one second. A manual refresh passes `force: true`
    /// and is not throttled.
    static let agentSkillSyncInterval: TimeInterval = 20

    /// The poll that watches for pending interactions.
    private var interactionPoll: Task<Void, Never>?
    /// Whether the app is on screen, as far as the poll is concerned.
    ///
    /// False until the root view says otherwise, so a background launch -- a
    /// `BGAppRefreshTask` arrives before any scene -- does not start a poll that
    /// can only be suspended. Set from the `scenePhase` the app already watches.
    private var appIsActive = false
    /// Whether the conversation on screen holds a turn that has not ended.
    ///
    /// The second source the poll is allowed to start from, and the reason it
    /// needs one: after a send the app refreshes the *conversation* and never
    /// re-reads the session list, so the list can go on saying the session is
    /// not running while the operator is looking at the turn. This is what the
    /// screen is drawing, reported by the screen (see
    /// ``noteConversationTurns(_:for:)``); the list cannot overrule it until a
    /// read of the page says the turn has ended.
    private var openConversationTurnIsRunning = false
    // MARK: - Prompts held for the end of a turn

    /// Prompts the phone is keeping back, one per session.
    ///
    /// A send into a running turn with guided send off lands here instead of on
    /// the wire: the operator can still take it back, and the host's queue cannot
    /// be emptied once it has it. ``deliverHeldPromptsIfDue()`` is what hands it
    /// over once the turn ends, and the private methods below are the only
    /// writers -- so the bar, the delivery and the bytes on the socket cannot
    /// disagree about what is held.
    private(set) var pendingPrompts: [String: PendingPrompt] = [:]

    /// The last held prompt accepted by the host, per session.
    ///
    /// Consumed by the conversation screen (``acknowledgeDeliveredPrompt(_:)``)
    /// so it can draw the sent message and follow it down before the read-back
    /// has caught up. A delivery is a moment, not a state, which is why the
    /// screen takes it rather than reading a bool.
    private(set) var deliveredPrompts: [String: DeliveredPrompt] = [:]

    /// The automatic hand-over going on for a session, if one is.
    ///
    /// One task per session, kept so it can be cancelled when the operator takes
    /// the prompt back or throws it away, and so a sleeping retry cannot be
    /// joined by a second one.
    private var heldDeliveries: [String: HeldDelivery] = [:]

    /// Sessions with a hand-over in flight right now.
    ///
    /// The bar's send button and the automatic delivery both end up in
    /// ``deliverHeldPrompt(sessionId:as:)``; this is what keeps a tap during the
    /// automatic one from sending the same text twice. A duplicate prompt would
    /// not be a duplicate request to the host -- every send carries a fresh
    /// `requestId` -- it would be two real messages.
    private var deliveringHeldPrompts: Set<String> = []

    /// How many times an automatic hand-over retries before leaving the prompt
    /// in the bar for the operator.
    ///
    /// A failure here is usually the connection, and one retry is what covers
    /// the blip. Past that the bar is the honest answer: the text is still
    /// there, and the send button is one tap away.
    private static let heldDeliveryAttempts = 3

    /// A running automatic hand-over: the task and the token that owns the
    /// dictionary entry.
    private struct HeldDelivery {
        let token: UUID
        let task: Task<Void, Never>
    }

    /// The task consuming host-pushed events.
    private var eventListener: Task<Void, Never>?
    /// The socket whose event stream `eventListener` consumes.
    @ObservationIgnored private var eventListenerConnection: MizarConnection?
    /// Guards a second caller while `events()` is registering its subscription.
    @ObservationIgnored private var eventListenerStartingFor: MizarConnection?
    /// One coalesced session-catalog refresh for a burst of `session.changed`.
    private var sessionChangedRefresh: Task<Void, Never>?
    /// A `session.changed` arrived while the catalog refresh was cooling down.
    /// The cooldown used to return and drop it. This asks for one more refresh
    /// when the cooldown ends.
    private(set) var sessionChangedPending = false
    /// How many times the coalesced refresh task actually called `refreshSessions`.
    /// Tests wait on the task and read this; a wall-clock deadline is not a signal.
    private(set) var sessionChangedRefreshCount = 0
    /// How long a burst of catalog events waits before one `refreshSessions`.
    /// Tests shorten it. The screen waits 200 ms.
    var sessionChangedCoalesceDelay: Duration = .milliseconds(200)
    /// How long the catalog slot stays taken after a refresh, so a host that
    /// emits one event per session cannot restart the read every 200 ms.
    /// A live session signal does not wait on this. Tests shorten it.
    var sessionChangedCooldown: Duration = .seconds(2)
    /// Bumped when the open conversation should pull messages now.
    ///
    /// Reassigned as a whole so `@Observable` sees the write. A subscript
    /// mutation of the stored dictionary does not.
    private(set) var sessionLiveRefreshVersion: [String: Int] = [:]
    /// The resident task that asks the local network whether the computer is on
    /// it. See ``lanWatchTick()``.
    ///
    /// Alive only while the app is on screen: iOS suspends the process in the
    /// background, so a timer there would wake to find itself frozen rather than
    /// useful. Nothing here touches the screen -- the switch it makes is the same
    /// one a manual refresh makes, and its record is the log.
    private var lanWatch: Task<Void, Never>?

    /// Host events that mean the pending set moved.
    ///
    /// `interactions.changed` covers every case on its own, and the four
    /// specific names are listed because they predate it: a host built before
    /// the summary frame existed sends only those, and a client that ignored
    /// them would fall back to the slow timer for no reason.
    private static let interactionEvents: Set<String> = [
        "interactions.changed",
        "approval.request",
        "approval.resolved",
        "question.request",
        "question.resolved",
    ]

    /// How often to re-read pending interactions when nothing has been pushed.
    ///
    /// Deliberately slow. The host announces interactions, and session.changed
    /// covers the catalog; this is the fallback for a notification lost to a
    /// reconnect. It also reads the session list, so a new desktop session appears
    /// even when that event was missed.
    private static let interactionPollSeconds: Duration = .seconds(20)

    private let credentials: any CredentialStore
    /// Conversations kept on the phone, so history survives a lost network.
    let conversations: any ConversationCache
    /// The session list, its titles and the workspaces, kept on the phone.
    ///
    /// Separate from `conversations` because it answers a different question.
    /// The two are written at different moments and fail differently: a
    /// conversation that will not load is a screen with no messages, an index
    /// that will not load is a list with no rows.
    private let indexStore: any SessionIndexStore

    /// The process text of turns the relay delivered while the computer was
    /// offline.
    ///
    /// A bundle is fetched at cold launch, before any screen exists, and is
    /// acknowledged straight away, so the narration has to go somewhere
    /// durable -- otherwise it would live only in whichever object happened to
    /// be alive when the pull landed.
    let stashReplays: StashReplayStore
    /// Session list rows inferred from stash, not written into ``SessionIndex``.
    let stashOverlay: StashSessionOverlayStore

    /// The host's own session list, before stash overlay rows are merged in.
    private var hostSessions: [SessionRow] = []
    /// Sessions this exact scope can still open from its local body cache, but
    /// which the host no longer lists as active.
    private var historicalHostSessions: [SessionRow] = []
    /// The last catalog position successfully committed with the directory.
    @ObservationIgnored private var sessionCatalogCursor: String?
    /// The timestamp carried by the last directory projected from disk or a
    /// checked write. Reusing it lets `saveChecked` answer `.unchanged` during a
    /// ten-second poll that learned nothing.
    @ObservationIgnored private var sessionDirectoryUpdatedAt: Date?
    /// Scopes that proved `session.catalog` is unavailable on this connection.
    @ObservationIgnored private var sessionCatalogLegacyScopes: Set<SessionCatalogScope> = []
    /// Monotonic request order for one connection's catalog reads.
    @ObservationIgnored private var nextSessionCatalogSequence: UInt64 = 0
    /// Changes when the exact server/account/host/agent directory below the
    /// socket changes, including an A → B → A round trip on one connection.
    @ObservationIgnored private var sessionDirectoryGeneration: UInt64 = 0
    /// When this session last went looking for a newest turn the host says has
    /// stopped while the cache still draws it running. One timestamp per
    /// session so a failed confirmation is not retried on every poll.
    @ObservationIgnored private var newestRunRecoveryAttemptedAt: [String: Date] = [:]
    /// The newest request whose answer has been allowed to publish.
    @ObservationIgnored private var appliedSessionCatalogSequence: [SessionCatalogScope: UInt64] = [:]
    /// One checked write at a time. There is no main-actor polling loop while a
    /// disk store is suspended.
    @ObservationIgnored private let sessionDirectoryWriteGate = SessionDirectoryWriteGate()
    /// Overlay rows for the open host, kept in memory with the store on disk.
    private var stashOverlayEntries: [StashSessionOverlayEntry] = []

    /// Read-only entries retained for this agent. The sidebar owns their
    /// presentation, but the model owns scope isolation and the exact cached
    /// session identity.
    var historicalSessions: [SessionRow] {
        Self.surfaced(
            Self.scoped(historicalHostSessions, to: engineScope),
            to: surfaceScope,
        )
    }

    /// Whether this exact scope has retained the session for read-only offline
    /// access. Active composition, prompting and runtime evidence deliberately
    /// never consult this set.
    func isHistoricalSession(_ sessionId: String) -> Bool {
        // A live catalog row on an open socket is the session itself. The
        // readonly set only wins once that socket is gone, or the id was
        // never in the live list: an archived hop must stay readable, and a
        // later live row must not stay stuck read-only.
        if hostSessions.contains(where: { $0.sessionId == sessionId }), isConnected {
            return false
        }
        if delegationReadonlySessionIds.contains(sessionId) { return true }
        return historicalHostSessions.contains { $0.sessionId == sessionId }
    }

    /// When each computer's last stash pull started, for the throttle.
    ///
    /// A launch that lands on the relay asks once; a reconnect, or a second
    /// `start()` after a scene became active again, does not ask again within
    /// the minute. The letters are deleted on ACK, so a second pull inside the
    /// window would only be a 404 anyway -- but it would still be a request,
    /// and this is a feature that must cost nothing when it has nothing to do.
    ///
    /// Keyed by computer, because one mailbox is not another: switching to a
    /// second computer four seconds after the launch pulled the first one used
    /// to be throttled by a request it never made, and the operator saw an
    /// empty mailbox on a machine that had letters waiting.
    private var lastStashPullAt: [String: Date] = [:]

    /// What the operator has switched on, and where it is written.
    ///
    /// The same object the notification delegate reads (`AppSettings.shared`) and
    /// the Live Activity is meant to read, which is what makes a switch on the
    /// settings screen change behaviour rather than only a picture of it.
    let settings: AppSettings

    /// The activity log the export button hands over.
    let log: ActivityLog

    /// The Live Activity: what the island shows, and when it comes down.
    ///
    /// Owned here rather than created by whichever screen happens to be open,
    /// because the moments that change its answer have nothing to do with the
    /// screens: a session list arriving, a conversation being folded into the
    /// cache, the app coming back to the foreground, and a switch moving on the
    /// settings tab.
    let liveActivity: LiveActivityController

    /// The observer that turns a new Live Activity push token into a registration.
    ///
    /// The activity's token is issued *after* the request that starts it, so the
    /// `push.register` sent when the socket opened usually predates it. This is
    /// what sends a second registration carrying it -- and the same call clears it
    /// on the host when the card comes down, because that registration omits the
    /// field.
    ///
    /// Registered here rather than from a view's `.onReceive`, unlike the device
    /// token: a background launch (a `BGAppRefreshTask` before any scene has
    /// appeared) can start an activity and obtain its token with no `RootView` in
    /// existence, and a token that waits for the next time somebody opens the app
    /// is a card that cannot be ended remotely until then.
    @ObservationIgnored private var liveActivityTokenObserver: (any NSObjectProtocol)?
    /// Ends the card when the phone's own link is still gone after the grace.
    @ObservationIgnored private var liveActivityDisconnectTask: Task<Void, Never>?
    @ObservationIgnored private let multiHostLiveActivity = MultiHostLiveActivityMonitor()
    @ObservationIgnored private var multiHostLiveActivityTask: Task<Void, Never>?
    @ObservationIgnored private var aggregateLiveActivityState: LiveActivityState?
    /// Process rows the phone is drawing, keyed by session.
    ///
    /// The open conversation reads this. Pushes and the snapshot write it.
    /// A cache file is the copy that survives a relaunch; this is the live one.
    var narrativeStates: [String: NarrativeState] = [:]
    /// One generation per session so a slow cache write cannot replace a newer row.
    @ObservationIgnored private var narrativePersistGeneration: [String: UInt64] = [:]
    /// The focus last handed to the Live Activity. An unchanged sentence does not refresh the card.
    @ObservationIgnored private var narrativeFocusPublished: [String: String] = [:]
    /// Sessions a delegation hop opened that are not a live catalog row.
    /// Membership is by session id. A connected `hostSessions` row still wins.
    var delegationReadonlySessionIds: Set<String> = []
    /// A light line when a hop stayed here, or opened a saved copy.
    var delegationNotice: String?
    @ObservationIgnored private var isUnpairing = false
    @ObservationIgnored private var liveActivityAuthorizationRevision: UInt64 = 0
    @ObservationIgnored private var liveActivityUnpairRevision: UInt64 = 0
    @ObservationIgnored private var forgottenLiveActivityHosts: Set<String> = []
    @ObservationIgnored private var liveActivityHostAuthorizationRevisions: [String: UInt64] = [:]
    @ObservationIgnored private var directPushRegistrations: [String: Int] = [:]
    @ObservationIgnored private var pushRegistrationDrainWaiters: [(
        hostIds: Set<String>?,
        continuation: CheckedContinuation<Void, Never>
    )] = []

    private func revokeLiveActivityAuthorization(for hostIds: [String]) {
        liveActivityAuthorizationRevision &+= 1
        for hostId in hostIds {
            forgottenLiveActivityHosts.insert(hostId)
            liveActivityHostAuthorizationRevisions[hostId] = liveActivityAuthorizationRevision
        }
    }

    private func authorizeLiveActivityHost(_ hostId: String) {
        liveActivityAuthorizationRevision &+= 1
        forgottenLiveActivityHosts.remove(hostId)
        liveActivityHostAuthorizationRevisions[hostId] = liveActivityAuthorizationRevision
    }

    private func liveActivityHostsAuthorized(_ candidates: [PairedHost]) -> [PairedHost] {
        candidates.filter { !forgottenLiveActivityHosts.contains($0.hostId) }
    }

    private func pairingStillAuthorized(
        hostId: String,
        authorizationAtStart: UInt64,
        unpairAtStart: UInt64,
    ) -> Bool {
        guard !isUnpairing, liveActivityUnpairRevision == unpairAtStart else { return false }
        return (liveActivityHostAuthorizationRevisions[hostId] ?? 0) <= authorizationAtStart
    }

    private func waitForDirectPushRegistrations(hostIds: Set<String>? = nil) async {
        let hasPending = directPushRegistrations.contains { hostId, count in
            count > 0 && (hostIds.map { $0.contains(hostId) } ?? true)
        }
        guard hasPending else { return }
        await withCheckedContinuation { continuation in
            pushRegistrationDrainWaiters.append((hostIds, continuation))
        }
    }

    private func finishDirectPushRegistration(hostId: String) {
        if let count = directPushRegistrations[hostId], count > 1 {
            directPushRegistrations[hostId] = count - 1
        } else {
            directPushRegistrations.removeValue(forKey: hostId)
        }
        var waiting: [(hostIds: Set<String>?, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in pushRegistrationDrainWaiters {
            let stillPending = directPushRegistrations.contains { hostId, count in
                count > 0 && (waiter.hostIds.map { $0.contains(hostId) } ?? true)
            }
            if stillPending {
                waiting.append(waiter)
            } else {
                waiter.continuation.resume()
            }
        }
        pushRegistrationDrainWaiters = waiting
    }

    private func updateMultiHostLiveActivityPoll() {
        guard appIsActive, !isUnpairing else {
            multiHostLiveActivityTask?.cancel()
            multiHostLiveActivityTask = nil
            return
        }
        guard multiHostLiveActivityTask == nil else { return }
        multiHostLiveActivityTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshMultiHostLiveActivity()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func refreshMultiHostLiveActivity() async {
        guard !isUnpairing else { return }
        #if DEBUG
        if DebugLiveActivityValidation.enabled {
            await liveActivity.refresh(state: DebugLiveActivityValidation.state(hosts: hosts))
            return
        }
        #endif
        let authorizationAtStart = liveActivityAuthorizationRevision
        let authorizedHosts = liveActivityHostsAuthorized(hosts)
        guard !authorizedHosts.isEmpty else {
            if phase != .launching {
                aggregateLiveActivityState = .init()
                await liveActivity.refresh(state: .init())
            }
            return
        }
        guard settings.values.liveActivitiesEnabled else {
            await liveActivity.refresh(state: .init())
            return
        }
        if let state = await multiHostLiveActivity.refresh(
            hosts: authorizedHosts, relayHeaders: liveActivityRelayHeaders,
            accountId: isSelfHosted ? nil : account.session?.profile.id,
            routeSettings: .init(
                localNetworkFirst: settings.localNetworkFirst,
                directConnection: settings.directConnection,
            ),
        ), !Task.isCancelled, !isUnpairing,
           authorizationAtStart == liveActivityAuthorizationRevision {
            let focused = applyingNarrativeFocus(state)
            aggregateLiveActivityState = focused
            await liveActivity.refresh(state: focused)
        }
    }

    /// The observer on the push-to-start token.
    ///
    /// Registered beside the one above and for the same reason: the token is
    /// issued by the system on its own schedule, and the registration has to
    /// follow it whenever it appears.
    @ObservationIgnored private var liveActivityStartTokenObserver: (any NSObjectProtocol)?

    /// The archive the last successful export produced.
    ///
    /// Kept so the screen can keep saying that it happened, with the file's name
    /// and size: a share sheet that has been dismissed leaves no other trace, and
    /// "did that work?" is not a question the operator should have to answer by
    /// trying again.
    private(set) var lastLogExport: LogArchive?

    /// The host events that have arrived, newest first.
    ///
    /// Bounded, and it holds names rather than payloads: this exists for the log
    /// export, and what it has to answer is "did the host tell us anything, and
    /// when" -- not what it said.
    private var recentHostEventState = HostScoped<[HostSummary.Event]>()
    /// See ``recentHostEventState``.
    var recentHostEvents: [HostSummary.Event] { recentHostEventState.value(for: currentTag) ?? [] }

    /// The same events for the log export.
    ///
    /// Read through ``HostScoped/held`` rather than through the current tag,
    /// because the archive is built after the socket may already be gone: it
    /// describes what this phone holds, and reading it for a subject that no
    /// longer exists would report an empty history for a phone that has one.
    /// This is the accessor ``HostScoped`` has a `held` for.
    private var recentHostEventsForArchive: [HostSummary.Event] { recentHostEventState.held ?? [] }

    /// Official DSH wallets are distinct from the Mizar relay subscription account.
    let deepSeekBalance = DeepSeekBalanceController()
    var balanceConnectionTag: HostTag? {
        // A wallet belongs to the computer's DeepSeek account. The on-device
        // agent has no computer and no DSH install behind it, so there is no
        // wallet to read rather than a wallet reading zero.
        guard !isLocalAgentMode else { return nil }
        return phase == .ready ? currentTag : nil
    }

    func refreshDeepSeekBalance() async {
        guard let connection, let tag = balanceConnectionTag else {
            deepSeekBalance.configure(tag: nil)
            return
        }
        if deepSeekBalance.connectionTag != tag {
            deepSeekBalance.configure(
                tag: tag,
                readHost: { try await connection.call("host.info", as: HostInfo.self) },
                readBalance: {
                    try await connection.call(
                        "account.balance",
                        payload: .object(["client": .object([
                            "version": .string(Self.appVersion),
                            "locale": .string(Locale.current.identifier),
                            "timezoneOffsetSeconds": .number(Double(TimeZone.current.secondsFromGMT())),
                        ])]),
                        as: DeepSeekBalanceResponse.self,
                    )
                },
            )
        }
        await deepSeekBalance.refresh()
    }

    /// What the host says one session is doing, if it says anything.
    ///
    /// Reads through to the connection's state channel: `nil` when the host
    /// predates it or has the channel switched off, which the UI draws as
    /// nothing at all rather than as an unknown state.
    func liveState(for sessionId: String) async -> (state: SessionState?, stale: Bool, text: String)? {
        guard let connection else { return nil }
        let state = await connection.sessionState(sessionId)
        guard state != nil else { return nil }
        let stale = await connection.isStateStale(sessionId)
        let text = await connection.streamedText(sessionId)
        return (state, stale, text)
    }

    /// Take the state frames that arrived for one session since the last read.
    ///
    /// The stream view drains these rather than sampling ``liveState(for:)``:
    /// three state changes inside one second are three lines on screen, and the
    /// sampled channel can only ever report the last of them.
    func drainStateFrames(for sessionId: String) async -> [StateFrame] {
        guard let connection else { return [] }
        return await connection.drainStateFrames(sessionId)
    }

    /// The host's journal for a turn already in flight, when it keeps one.
    ///
    /// `nil` on an older host, on a session that has never run, and on any
    /// failure: the screen then falls back to what it can draw from the frames
    /// it saw, exactly as it did before this method existed. A replay is an
    /// improvement, never a requirement.
    func streamReplay(for sessionId: String) async -> StreamReplay? {
        guard let connection else { return nil }
        do {
            return try await connection.call(
                "session.stream",
                payload: .object(["sessionId": .string(sessionId)]),
                as: StreamReplay.self,
            )
        } catch {
            return nil
        }
    }

    /// Which socket the app is talking over, as a number that changes on every
    /// reconnect.
    ///
    /// A screen that kept a live stream across a reconnect must know that the
    /// frames it is about to read belong to a new socket; the journal replay is
    /// keyed on this.
    var connectionGeneration: Int { connectionCoordinator.generation }

    @ObservationIgnored private let connectionCoordinator = ConnectionCoordinator()
    @ObservationIgnored private let reconnectCoordinator = ReconnectCoordinator()
    @ObservationIgnored private let linkWatchdogCoordinator = LinkWatchdogCoordinator()
    @ObservationIgnored private let runningPollCoordinator = RunningPollCoordinator()

    private var connection: MizarConnection? { connectionCoordinator.activeConnection }

    private func installConnection(_ next: MizarConnection) {
        let old = connection
        connectionCoordinator.install(next)
        guard old !== next else { return }
        deepSeekBalance.configure(tag: nil)
        connectedSince = Date()
        lastHostContactAt = Date()
        connectionLostAt = nil
        refreshHostLiveness()
        startLivenessWatch()
        latencySamples = []
        forgetAgentSkillConnection()
    }

    private func clearConnection() {
        let old = connection
        connectionCoordinator.clear()
        if old != nil { deepSeekBalance.configure(tag: nil) }
        resetConnectionScopedState()
    }

    @discardableResult
    private func clearConnection(ifMatching closed: any LinkWatchdogCoordinator.Connection) -> Bool {
        guard connectionCoordinator.clear(ifMatching: closed) else { return false }
        deepSeekBalance.configure(tag: nil)
        resetConnectionScopedState()
        return true
    }

    private func resetConnectionScopedState() {
        connectedSince = nil
        lastHostContactAt = nil
        connectionLostAt = Date()
        refreshHostLiveness()
        startLivenessWatch()
        eventListener?.cancel()
        eventListener = nil
        eventListenerConnection = nil
        eventListenerStartingFor = nil
        enginePresenceState.reset()
        enginePresence = [:]
        confirmedAgentScope = nil
        forgetAgentSkillConnection()
    }

    /// 0 until the first install; the latest value is retained while detached.
    ///
    /// Detaching keeps the last generation so views can distinguish a reconnect
    /// from the still-open socket that preceded it.
    private var connectionEpoch: Int { connectionCoordinator.generation }

    /// A host selection supersedes every reconnect run that started before it.
    private var reconnectInvalidation: UInt64 = 0

    private var currentReconnectIdentity: ReconnectCoordinator.RunIdentity? {
        guard !isLocalAgentMode, let host else { return nil }
        return ReconnectCoordinator.RunIdentity(
            hostId: host.hostId,
            invalidation: reconnectInvalidation,
        )
    }

    /// Explicit selection changes expire history work even if the operator
    /// later returns to the same host id during that pass.
    private var historySyncInvalidation: UInt64 = 0

    private var currentHistorySyncIdentity: ConversationSyncCoordinator.RunIdentity? {
        let hostId = isLocalAgentMode ? Self.localHostId : host?.hostId
        guard let hostId else { return nil }
        return ConversationSyncCoordinator.RunIdentity(hostId: hostId, invalidation: historySyncInvalidation)
    }

    private func historySyncIsCurrent(_ identity: ConversationSyncCoordinator.RunIdentity) -> Bool {
        !Task.isCancelled && currentHistorySyncIdentity == identity
    }

    /// The subject every host-scoped value is read and written for.
    ///
    /// `nil` when nothing is connected, which is deliberate: with no connection
    /// there is no subject, so nothing scoped can be read and nothing scoped can
    /// be written. Every one of these values is an answer from a host, and a host
    /// that is not connected has not answered.
    private var currentTag: HostTag? {
        guard connection != nil else { return nil }
        // The on-device agent has no pairing to read a host id from. Its id is
        // the mode itself: one stable name on this phone, for the life of the
        // install, in the same namespace the paired machines use.
        if isLocalAgentMode { return HostTag(hostId: Self.localHostId, epoch: connectionEpoch) }
        guard let hostId = host?.hostId else { return nil }
        return HostTag(hostId: hostId, epoch: connectionEpoch)
    }

    /// The exact directory scope for a network reply. `nil` until a socket has
    /// completed its handshake, because a stored directory is read through the
    /// host's own store and is not subject to connection ordering.
    private var sessionCatalogScope: SessionCatalogScope? {
        guard let tag = currentTag else { return nil }
        return sessionCatalogScope(hostId: tag.hostId, epoch: tag.epoch)
    }

    /// The same authorization boundary for a disk read, which may happen before
    /// the first handshake.
    private func sessionCatalogScope(hostId: String, epoch: Int) -> SessionCatalogScope? {
        guard let directory = sessionDirectoryIdentity(for: hostId) else { return nil }
        return SessionCatalogScope(directory: directory, epoch: epoch)
    }

    /// The durable directory identity. A reconnect changes the socket epoch,
    /// but it does not change whose persisted rows these are.
    private func sessionDirectoryIdentity(for hostId: String) -> SessionDirectoryIdentity? {
        let serverMode: RemoteServerMode
        let origin: String
        let accountId: String?
        if isLocalAgentMode {
            serverMode = .local
            origin = RemoteServerScope.localOrigin
            accountId = nil
        } else {
            switch serverSelection.mode {
            case .official:
                serverMode = .official
                origin = RemoteServerScope.officialOrigin
                accountId = account.session?.profile.id
            case .selfHosted:
                guard let selectedOrigin = selfHostedOrigin else { return nil }
                serverMode = .selfHosted
                origin = selectedOrigin
                accountId = nil
            }
        }
        return SessionDirectoryIdentity(
            hostId: hostId,
            engine: engineScope?.rawValue,
            serverMode: serverMode,
            origin: origin,
            accountId: accountId,
            selectionGeneration: reconnectInvalidation,
            directoryGeneration: sessionDirectoryGeneration,
        )
    }

    /// The complete identity required by durable session settings.
    ///
    /// This deliberately remains available while the socket is down: a local
    /// choice made offline must still be filed under the machine, account,
    /// server and agent to which it belongs.
    private func sessionSettingsScope(
        for sessionId: String,
    ) -> RemoteSessionScope? {
        let cleanSession = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSession.isEmpty else { return nil }

        let serverMode: RemoteServerMode
        let canonicalOrigin: String
        let accountId: String?
        if isLocalAgentMode {
            serverMode = .local
            canonicalOrigin = RemoteServerScope.localOrigin
            accountId = nil
        } else {
            switch serverSelection.mode {
            case .official:
                serverMode = .official
                canonicalOrigin = RemoteServerScope.officialOrigin
                guard let id = account.session?.profile.id else { return nil }
                accountId = id
            case .selfHosted:
                serverMode = .selfHosted
                guard let origin = selfHostedOrigin else { return nil }
                canonicalOrigin = origin
                accountId = nil
            }
        }

        let welcomeHostId = welcome?.hostId
        let pairedHostId = host?.hostId
        var canonicalPairedHostId = serverMode == .official ? nil : pairedHostId
        if serverMode == .official,
           let directoryDeviceId = host?.deviceId,
           let accountId {
            let binding = OnboardingCanonicalHostMap.canonicalHostId(
                accountId: accountId,
                directoryDeviceId: directoryDeviceId,
            ) ?? host.flatMap {
                LiveActivityHostIdentityStore.shared.binding(for: $0)?.canonicalHostId
            }
            if let welcomeHostId, let binding, welcomeHostId != binding {
                return nil
            }
            if let binding { canonicalPairedHostId = binding }
        }
        if let welcomeHostId,
           let canonicalPairedHostId,
           welcomeHostId != canonicalPairedHostId {
            return nil
        }
        guard let hostId = welcomeHostId ?? canonicalPairedHostId
                ?? (isLocalAgentMode ? Self.localHostId : nil) else {
            return nil
        }
        let sessionRow = hostSessions.first(where: { $0.sessionId == cleanSession })
            ?? historicalHostSessions.first(where: { $0.sessionId == cleanSession })
            ?? sessions.first(where: { $0.sessionId == cleanSession })
        // A session id with no agent prefix belongs to a host that fronts one
        // agent. This app's single-agent computers, including the older plugin
        // and the UI fixture, are DSH. A prefixed id (`codex:…`, `claude:…`)
        // still names its own agent and is not rewritten here.
        let fallbackEngine = isConnected
            ? host?.engine ?? engineScope?.rawValue
            : engineScope?.rawValue ?? host?.engine
        let agentId = sessionRow?.namedEngine
            ?? fallbackEngine
            ?? AgentEngine.dsh.rawValue
        guard let agent = RemoteAgentScope(
            serverMode: serverMode,
            canonicalOrigin: canonicalOrigin,
            accountId: accountId,
            hostId: hostId,
            agentId: agentId,
        ) else {
            return nil
        }
        return RemoteSessionScope(agent: agent, sessionId: cleanSession)
    }

    private func conversationCache(
        for sessionId: String,
    ) -> (any ConversationCache)? {
        if let agent = sessionSettingsScope(for: sessionId)?.agent,
           let server = agent.serverScope,
           let scope = RemoteStorageScope(
               server: server,
               hostId: agent.hostId,
               agentId: agent.agentId,
           ) {
            return ScopedConversationCache(
                base: conversations,
                scope: scope,
                legacyIndexStore: isLocalAgentMode ? nil : indexStore,
                legacyBindings: isLocalAgentMode ? [] : legacyHostBindingsForStorage(),
                currentHostEngine: agent.agentId,
            )
        }
        // A direct pairing has a computer and no account. Its history is this
        // phone's own copy, filed by session id. A signed-in account uses the
        // scoped store above and does not reach this fallback.
        guard directPairingStoresUnscoped else { return nil }
        return conversations
    }

    private func conversationCacheForCurrentAgent() -> (any ConversationCache)? {
        if let agent = sessionSettingsScope(for: "__scope__")?.agent,
           let server = agent.serverScope,
           let scope = RemoteStorageScope(
               server: server,
               hostId: agent.hostId,
               agentId: agent.agentId,
           ) {
            return ScopedConversationCache(
                base: conversations,
                scope: scope,
                legacyIndexStore: isLocalAgentMode ? nil : indexStore,
                legacyBindings: isLocalAgentMode ? [] : legacyHostBindingsForStorage(),
                currentHostEngine: agent.agentId,
            )
        }
        guard directPairingStoresUnscoped else { return nil }
        return conversations
    }

    /// Whether this paired computer has no remote storage scope to use.
    ///
    /// A verified official computer and a self-hosted origin both build a scope
    /// before this is asked. A pairing code does not: the phone has the computer
    /// and nowhere else to keep its history. A canonical id that disagrees with
    /// the computer is a refusal, so this does not open another computer's files.
    private var directPairingStoresUnscoped: Bool {
        guard !isLocalAgentMode,
              serverSelection.mode == .official,
              let host
        else { return false }
        guard let accountId = account.session?.profile.id else { return true }
        let bound = [host.hostId, host.deviceId].contains { directoryId in
            OnboardingCanonicalHostMap.canonicalHostId(
                accountId: accountId,
                directoryDeviceId: directoryId,
            ) != nil
        }
        return !bound
    }

    /// Every known pairing, read as evidence for unscoped-cache migration.
    ///
    /// Official aliases come only from the exact signed-in account's verified
    /// map. Passing another account's map, or guessing an origin from a direct
    /// address, would make the proof weaker rather than stronger.
    private func legacyHostBindingsForStorage() -> [LegacyHostBinding] {
        let accountId = account.session?.profile.id
        var canonicalHostIds: [String: String] = [:]
        if let accountId {
            for paired in hosts {
                for directoryId in [paired.hostId, paired.deviceId] {
                    guard let canonical = OnboardingCanonicalHostMap.canonicalHostId(
                        accountId: accountId,
                        directoryDeviceId: directoryId,
                    ) else { continue }
                    canonicalHostIds[directoryId] = canonical
                }
            }
        }
        return ScopedRemoteLegacyEvidence.hostBindings(
            pairedHosts: hosts,
            officialAccountId: accountId,
            officialCanonicalHostIds: canonicalHostIds,
        )
    }

    /// The stored last-opened id, only when it names exactly one host on the
    /// exact current server.
    ///
    /// An ambiguous or absent value is left exactly as stored: overwriting it
    /// with the fallback machine would turn "I cannot tell which one this was"
    /// into a false memory.
    private func uniquelyScopedLastOpenedHostId() -> String? {
        guard let stored = LastOpenedHostStore.stored() else { return nil }
        let accountId = isSelfHosted ? nil : account.session?.profile.id
        let matches = hostsOnCurrentServer.filter { paired in
            if paired.hostId == stored { return true }
            guard let accountId else { return false }
            return OnboardingCanonicalHostMap.canonicalHostId(
                accountId: accountId,
                directoryDeviceId: paired.deviceId,
            ) == stored
        }
        return matches.count == 1 ? matches[0].hostId : nil
    }

    private func sessionIndexStore(
        for hostId: String,
    ) -> (any SessionIndexStore)? {
        let server: RemoteServerScope?
        if isLocalAgentMode {
            server = RemoteServerScope(
                serverMode: .local,
                canonicalOrigin: RemoteServerScope.localOrigin,
            )
        } else {
            switch serverSelection.mode {
            case .official:
                if let accountId = account.session?.profile.id {
                    server = RemoteServerScope(
                        serverMode: .official,
                        canonicalOrigin: RemoteServerScope.officialOrigin,
                        accountId: accountId,
                    )
                } else {
                    server = nil
                }
            case .selfHosted:
                server = selfHostedOrigin.flatMap {
                    RemoteServerScope(
                        serverMode: .selfHosted,
                        canonicalOrigin: $0,
                    )
                }
            }
        }
        if let server,
           let agentId = engineScope?.rawValue ?? host?.engine,
           let scope = RemoteStorageScope(
               server: server,
               hostId: hostId,
               agentId: agentId,
           ) {
            return ScopedSessionIndexStore(
                base: indexStore,
                scope: scope,
                provenLegacyHostId: isLocalAgentMode ? Self.localHostId : nil,
                legacyBindings: isLocalAgentMode ? [] : legacyHostBindingsForStorage(),
            )
        }
        // Same direct pairing as the conversation fallback. The index is still
        // filed under the computer's own id, which is what a relaunch reads.
        guard directPairingStoresUnscoped, host?.hostId == hostId else { return nil }
        return indexStore
    }

    private func loadScopedConversation(
        _ sessionId: String,
    ) async -> CachedConversation? {
        guard let cache = conversationCache(for: sessionId) else { return nil }
        return await cache.load(sessionId: sessionId)
    }

    private func updateScopedConversation(
        _ sessionId: String,
        _ transform: @Sendable (CachedConversation?) -> CachedConversation,
    ) async -> CachedConversation {
        guard let cache = conversationCache(for: sessionId) else {
            return transform(nil)
        }
        return await cache.update(sessionId: sessionId, transform)
    }

    /// Bind the account directory row to the canonical host id after this
    /// directory-minted token has completed a handshake.
    private func rememberVerifiedCanonicalHost(
        _ host: PairedHost,
        welcome: WelcomeFrame,
    ) {
        guard !isLocalAgentMode,
              serverSelection.mode == .official,
              let accountId = account.session?.profile.id,
              account.desktops.contains(where: {
                  $0.deviceId == host.deviceId
              }) else {
            return
        }
        guard OnboardingCanonicalHostMap.remember(
            accountId: accountId,
            directoryDeviceId: host.deviceId,
            canonicalHostId: welcome.hostId,
        ) else {
            log.add(
                .connection,
                "canonical host binding conflicts for \(host.deviceId)",
            )
            return
        }
        focusSessionInfo()
    }

    /// The id host-scoped caches are filed under while the on-device agent is
    /// connected. Never sent anywhere; it only has to be stable and not collide
    /// with a pairing.
    static let localHostId = "local-kernel"

    init(
        credentials: any CredentialStore = KeychainCredentialStore(),
        conversations: any ConversationCache = FileConversationCache(),
        index: any SessionIndexStore = FileSessionIndexStore(),
        stashReplays: StashReplayStore = StashReplayStore(),
        stashOverlay: StashSessionOverlayStore = StashSessionOverlayStore(),
        settings: AppSettings = .shared,
        log: ActivityLog = .shared,
        accountStore: any AccountStoring = KeychainAccountStore(),
        accountClient: AccountClient? = nil,
        subscriptionStore: (any SubscriptionStore)? = nil,
    ) {
        self.credentials = credentials
        self.conversations = conversations
        self.indexStore = index
        self.stashReplays = stashReplays
        self.stashOverlay = stashOverlay
        self.settings = settings
        self.log = log
        let account = AccountController(store: accountStore, client: accountClient)
        let subscription = SubscriptionController(store: subscriptionStore)
        self.account = account
        self.subscription = subscription
        #if DEBUG
        // Before the Live Activity controller. A system relaunch has no
        // arguments, and it only keeps this process's login skip if the flag
        // is already on disk when that process starts.
        RootView.flushDebugLaunchFlags()
        #endif
        self.liveActivity = LiveActivityController(settings: settings, log: log)
        // The Live Activity's token, as the controller obtains and forgets it.
        // `queue: .main` is the delivery this observer needs -- the notification is
        // posted from the main actor's own ActivityKit path -- and the `Task` is
        // what lets the registration itself be the async call it is.
        liveActivityTokenObserver = NotificationCenter.default.addObserver(
            forName: LiveActivityPushTokenStore.changed,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A push-to-start wake can create the activity with no live
                // socket: this process was launched in the background, not
                // opened. Connect once so the new end address can be published
                // before the session finishes.
                await self.registerPushInBackground()
            }
        }
        // The other token the registration carries, and the one that arrives
        // earliest: the push-to-start token is issued after a launch, possibly
        // before any card exists, so the registration that was made on connect
        // is nearly always the one that has to be repeated.
        liveActivityStartTokenObserver = NotificationCenter.default.addObserver(
            forName: LiveActivityStartTokenStore.changed,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            Task { await self?.registerPushInBackground() }
        }
        // The account owns nothing about the connection, and the connection owns
        // nothing about the account -- these two closures are the whole contract
        // between them. Signing in or out changes the relay identity headers,
        // and a header cannot be changed on a live socket, so that is a redial.
        // A successful sign-in also asks the App Store what it already holds, so
        // a subscription bought on another phone lands on this one.
        subscription.attach(to: account)
        account.onIdentityChange = { [weak self] in
            self?.accountIdentityChanged()
        }
        account.onAuthenticated = { [weak self] in
            await self?.subscription.syncEntitlements()
            await self?.subscription.load()
        }
        // The plan decides which relay the host's tunnel should use. A change
        // in either direction asks the host to move; the phone then updates the
        // base URL it stores and, if it is on the relay now, redials.
        account.onPlanChange = { [weak self] in
            self?.accountPlanChanged()
        }
        // The notification switches, carried to the host under the names it
        // knows them by (see `NotificationPreferences.mutedKinds`). A push that
        // arrives in the background is drawn by iOS without ever asking this
        // app, so a switch that stays on the phone is a switch the host keeps
        // ignoring -- and one that waits for the next reconnect looks broken
        // for exactly as long as the socket happens to stay up.
        //
        // Deliberately the *same* `syncPushRegistration` a connection or a
        // fresh token runs: there is one registration in this app, and a second
        // entry point would be a second set of guards to keep in step with the
        // first. A switch moved with no socket up is not lost either -- the
        // payload reads the settings at the moment of sending, so the next
        // registration, whenever it comes, carries this answer.
        settings.onNotificationKindsChanged = { [weak self] in
            // Called from inside the settings' own write, which is already on
            // the main actor; the registration is async and belongs after that
            // write settles, which is what the task is for. Weak on both: the
            // settings object is the app-wide singleton and outlives this
            // model, so the hook must not give it a reason to keep the model
            // alive.
            Task { [weak self] in
                await self?.syncPushRegistration()
            }
        }
        // The server choice was loaded with the rest of the settings. Applied
        // here, before any screen can dial, so a self-hosted build never opens
        // a socket to an official relay first.
        serverSelection = settings.values.serverSelection
        Self.applyCustomOrigin(settings.values.serverSelection)
        if Self.launchResetsCache {
            // Synchronous defaults first: Root's `@AppStorage` reads them as
            // the view appears, which is after this initializer returns and
            // before the guide can write a new completion. The durable queue
            // is removed here too, before its actor restores the journal.
            launchResetFinished = false
            Self.clearLaunchResetDefaults()
            Self.clearDurableSessionJournal()
            serverSelection = .official
            launchResetTask = Task { [conversations, indexStore, credentials] in
                await conversations.clear()
                await indexStore.clear()
                // Pairings are stored data too. A fresh start that left the
                // keychain in place would reopen the previous run's computer
                // beside the one this launch pairs, and the list would draw
                // the same host id twice.
                try? await credentials.clear()
                self.launchResetFinished = true
                self.log.add(
                    .cache,
                    "starting from nothing: stored conversations and index cleared",
                )
            }
        }
    }

    /// Wait until the one-time debug wipe has finished, if this launch has one.
    func waitForLaunchReset() async {
        await launchResetTask?.value
    }

    /// Drop the stored guide, drafts and server choice once per fresh start.
    ///
    /// The conversation stores are cleared by the task started in `init`. This
    /// method is the part that has to be true before Root decides whether the
    /// guide is already complete.
    private static func clearLaunchResetDefaults() {
        for key in UserDefaults.standard.dictionaryRepresentation().keys
        where key.hasPrefix("lastSession.")
            || key.hasPrefix("mizar.draft.")
            || key.hasPrefix("mizar.onboarding.canonicalHost.") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        for key in [
            "mizar.onboarding.done",
            "mizar.onboarding.started",
            "mizar.onboarding.version",
            "mizar.onboarding.location",
            "mizar.permissionsAsked",
        ] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Drop the durable send journal before any screen can restore it.
    ///
    /// A fresh start already throws away conversations. A queued message for
    /// one of those conversations is the same store: leaving it makes the next
    /// launch offer a send the operator no longer has a conversation for.
    private static func clearDurableSessionJournal() {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first else { return }
        var paths = [
            base.appendingPathComponent("MizarSessionOutbox", isDirectory: true),
            base.appendingPathComponent("MizarQueuedAttachments", isDirectory: true),
        ]
        // The on-device agent's folders live in Documents, outside the defaults
        // wipe. A fresh start that left them would reopen a workspace named in
        // whatever language created it, and the next launch would treat that
        // folder as the operator's work.
        if let documents = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask,
        ).first {
            paths.append(documents.appendingPathComponent("LocalAgent", isDirectory: true))
        }
        for url in paths {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Read what this phone already knows and make the island match it.
    ///
    /// The single entry point to the Live Activity, called from the four moments
    /// that can change its answer. It decides nothing itself: the decision layer
    /// in `MizarKit` says what to show, and ``LiveActivityController`` puts that
    /// on screen -- including the case where the operator has switched the whole
    /// feature off, which is read at the moment of acting rather than remembered
    /// from when an activity started.
    /// Take every Live Activity down because the computer is unreachable.
    ///
    /// The card is a window onto a turn on a computer; once the link is gone it
    /// is a clock nobody can stop and rows the computer cannot end. The grace
    /// period is the screen's, not this method's: it calls here only once the
    /// disconnect has outlived a network handover.
    func endLiveActivitiesForDisconnect() async {
        cancelLiveActivityDisconnectSweep()
        await refreshLiveActivity()
    }

    /// The link is gone; give a handover three seconds, then take the card down.
    ///
    /// A Live Activity is a window onto a computer. Once the phone has no link
    /// it can neither confirm the turn nor receive its end, so a card left up is
    /// a clock nobody can stop. The grace covers the lift/handover reconnect;
    /// a real disconnect has outlived it.
    private func scheduleLiveActivityDisconnectSweep() {
        guard !isLocalAgentMode else { return }
        liveActivityDisconnectTask?.cancel()
        liveActivityDisconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            guard !self.isConnected else { return }
            await self.refreshLiveActivity()
        }
    }

    private func cancelLiveActivityDisconnectSweep() {
        liveActivityDisconnectTask?.cancel()
        liveActivityDisconnectTask = nil
    }

    func refreshLiveActivity() async {
        if !settings.values.liveActivitiesEnabled {
            await liveActivity.refresh(state: .init())
        } else if let state = aggregateLiveActivityState {
            await liveActivity.refresh(state: state)
        }
        updateMultiHostLiveActivityPoll()
    }

    // MARK: - Off screen

    /// When the background refresh now running runs out of time, if one is.
    ///
    /// Set by ``backgroundRefresh(expiresAt:reason:)`` and read by the repair a
    /// sync may start after its page. That repair issues extra requests, and the
    /// background contract is that **every** request is preceded by a
    /// ``BackgroundSync/mayStartRequest(now:expiresAt:)`` check. A foreground
    /// sync leaves this `nil` and asks no such question.
    ///
    /// The scope is the whole app rather than the one call: a foreground repair
    /// that happens to interleave with the tail of a background refresh is
    /// checked against that refresh's deadline too. That is conservative -- it
    /// can settle a turn instead of fetching it, and never overruns the
    /// assertion -- and the overlap is one request wide at most.
    private var backgroundDeadline: Date?

    /// One short refresh, run while the app is not on screen.
    ///
    /// Called from the two things iOS lends an app for this: the assertion taken
    /// when the app is backgrounded, and a `BGAppRefreshTask` (see
    /// ``BackgroundRefresh``). It exists for the island and for nothing else.
    ///
    /// What a refresh buys is a **change**, not the clock. The running turn's
    /// figure is seeded from the instant the host said the turn began, so a row
    /// already on the card tells the right time without being asked again; what
    /// goes stale is which sessions are running, what the operator last asked
    /// them, and whether the turn still is. So the sync reads the session list,
    /// then re-reads the page of each session that is running -- the same two
    /// sources ``LiveActivityController`` derives its rows from -- and lets the
    /// controller decide and send.
    ///
    /// Every request is preceded by ``BackgroundSync/mayStartRequest(now:expiresAt:)``,
    /// and there is no retry of anything that fails: an assertion spent retrying
    /// a computer that is asleep is an assertion that did not refresh what was
    /// running. Whatever arrived is applied; whatever did not is left for the
    /// next foreground, which is the retry the controller already documents.
    ///
    /// **What this cannot do.** It cannot make an activity appear on a phone
    /// whose app has not been opened since the session started. Apple's contract
    /// is that an activity is started from the foreground; the controller still
    /// attempts the start when it finds nothing on screen, because "does a
    /// background start work" is a question only a measurement answers, and the
    /// attempt is logged with the app state it was made in. The supported way is
    /// push-to-start, which this app does not have -- see
    /// ``BackgroundRefresh``'s header.
    ///
    /// - Parameters:
    ///   - expiresAt: when the app's background time runs out. Read before each
    ///     request, so the sync stops starting work with
    ///     ``BackgroundSync/requestReserve`` to spare.
    ///   - reason: what woke it, for the log: "entering the background" or "a
    ///     background refresh".
    /// - Returns: one line for the log: what was refreshed, and how long it took.
    @discardableResult
    func backgroundRefresh(expiresAt: Date, reason: String) async -> String {
        let started = Date()
        // Every request this refresh causes has to pass the budget check, and a
        // repair inside `syncConversation` is a request too -- see
        // ``repairStaleRunningTurns(for:)``.
        backgroundDeadline = expiresAt
        defer { backgroundDeadline = nil }
        guard host != nil else {
            return "background sync (\(reason)): nothing to do, this phone is not paired"
        }
        guard settings.values.liveActivitiesEnabled else {
            return "background sync (\(reason)): skipped, the Live Activity is switched off"
        }
        var refreshed = 0
        if connection != nil, BackgroundSync.mayStartRequest(now: started, expiresAt: expiresAt) {
            await refreshSessions(reconnectingIfNeeded: false)
        } else if connection == nil {
            log.add(
                .sync,
                "background sync (\(reason)): not connected; the island will be drawn from what is stored",
            )
        } else {
            log.add(
                .sync,
                "background sync (\(reason)): less than \(Int(BackgroundSync.requestReserve)) s left; the session list was not read",
            )
        }
        let targets = BackgroundSync.conversationRefreshTargets(in: sessions)
        for sessionId in targets {
            guard BackgroundSync.mayStartRequest(now: Date(), expiresAt: expiresAt) else { break }
            await syncConversation(for: sessionId)
            // Counted only when the read came back: a request the expiration
            // handler cancelled is reported as "failed" by the connection, and
            // a log line that called that refresh would make the one number the
            // report has into a claim the app cannot keep.
            if !Task.isCancelled, conversationError == nil { refreshed += 1 }
        }
        guard !Task.isCancelled else {
            // A cancelled refresh has no business sending anything: the app has
            // either come back or run out of time, and both mean the state the
            // controller would send is about to be replaced.
            return "background sync (\(reason)): out of time after \(refreshed) of \(targets.count) session(s); the island was left as it was"
        }
        if expiresAt.timeIntervalSinceNow >= 20 {
            await refreshMultiHostLiveActivity()
        } else {
            await refreshLiveActivity()
        }
        let took = Date().timeIntervalSince(started)
        return String(
            format: "background sync (%@): %d of %d session(s) refreshed in %.0f ms",
            reason,
            refreshed,
            targets.count,
            took * 1000,
        )
    }

    /// 实时活动 — whether the Live Activity may run.
    ///
    /// **The single place the Live Activity consults.** Whoever builds it should
    /// read this property at the moment it starts an activity, updates one or
    /// ends one, and should not keep a copy: this is a value the operator can
    /// change while an activity is on screen, and a cached answer is a switch
    /// that takes effect at the next launch.
    ///
    /// The app decides nothing else about it. Whether an activity is *running* is
    /// a fact about the activity, not about this preference, and conflating the
    /// two is how a switch ends up unable to say "no" to something already up.
    var liveActivitiesEnabled: Bool { settings.values.liveActivitiesEnabled }

    /// Whether a connection to the host is open right now.
    var isConnected: Bool { connection != nil }

    // MARK: - Vitals

    /// When the socket in use was opened, or `nil` while there is none.
    private(set) var connectedSince: Date?

    /// Whether the computer behind the open session is still answering.
    ///
    /// Stored rather than computed from the contact clock: a request that
    /// succeeds updates the clock every few seconds, and an observed computed
    /// property would redraw the sidebar for a value that did not change.
    private(set) var hostIsLive = false

    /// The last time this host answered anything for the current connection.
    ///
    /// A socket can stay open while the computer behind it stops answering; the
    /// session list and the running poll are the evidence that it is still
    /// there. This is what lets the sidebar stop drawing a running ring when
    /// the computer has gone quiet, instead of trusting a cached `running` bit.
    @ObservationIgnored private var lastHostContactAt: Date?

    /// When the connection was lost, for the same three-second grace the Live
    /// Activity sweep uses.
    @ObservationIgnored private var connectionLostAt: Date?

    /// A five-second check that only writes `hostIsLive` when it changes.
    @ObservationIgnored private var livenessWatch: Task<Void, Never>?

    /// Whether one row's turn is running *and* the computer can confirm it.
    func sessionIsRunning(_ session: SessionRow) -> Bool {
        session.running && hostIsLive
    }

    /// Recompute the liveness flag, writing only on a real transition.
    private func refreshHostLiveness(now: Date = Date()) {
        let live: Bool
        if isConnected, let lastHostContactAt {
            live = now.timeIntervalSince(lastHostContactAt) < LiveActivityFreshness.staleAfter
        } else if let connectionLostAt {
            live = now.timeIntervalSince(connectionLostAt) < LiveActivityFreshness.disconnectGrace
        } else {
            live = false
        }
        if hostIsLive != live { hostIsLive = live }
    }

    /// Keep the liveness flag moving while a socket exists.
    ///
    /// The running poll already refreshes it on every successful read; this
    /// watch covers the quiet case where a socket stays open but nothing asks
    /// it anything, which is exactly when the stale window matters.
    private func startLivenessWatch() {
        livenessWatch?.cancel()
        livenessWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                self.refreshHostLiveness()
                if !self.isConnected && !self.hostIsLive { return }
            }
        }
    }
    /// Round trips to the host, in milliseconds, oldest first and at most
    /// ``latencyHistory`` of them -- measured with `ping` only while somebody
    /// is looking at them, so a phone in a pocket sends nothing.
    private(set) var latencySamples: [Double] = []
    /// How many round trips are kept for the connection window's trace.
    static let latencyHistory = 24

    /// The last weeks of work, as the home page charts them, or `nil` until the
    /// host has answered once.
    ///
    /// One read per opening and per refresh rather than a live subscription:
    /// this is a picture of the past, and a picture that redraws itself while
    /// somebody is looking at it is a picture they cannot finish reading.
    private(set) var usageOverview: UsageOverview?
    /// When the figures on screen were last read from a computer.
    private(set) var usageCachedAt: Date?
    /// Whether those figures are the stored copy, not an answer from this run.
    private(set) var usageFromCache = false
    /// Whether that read is on the socket.
    private(set) var usageLoading = false
    /// A read asked for while one was already in flight.
    ///
    /// A connection can land while the home screen's own read is still
    /// travelling; dropping that second request would leave the figures from
    /// before the connection on screen until the operator left and came back.
    private var usageReloadPending = false
    /// Which computer `usageOverview` belongs to.
    private var usageCacheHostId: String?

    /// Whether the launch mark has left, for this run of the app.
    ///
    /// Held here rather than in the shell because the shell is rebuilt: the
    /// drawer container replaces its roots when the first read lands, and a
    /// `@State` inside it starts over -- which is why the mark appeared a second
    /// time, as a second animation, after the app had already loaded.

    /// Read the usage history for the home page, from every computer the
    /// account knows.
    ///
    /// One read per computer rather than one per app: a phone is open on one
    /// machine at a time, but "how much did I get done" is a question about all
    /// of them, and a chart that only counts the machine the phone happens to be
    /// pointed at would be wrong every time the operator opened the app on the
    /// other one.
    ///
    /// The reads are sequential and each one is bounded by its own handshake
    /// timeout, so a computer that is asleep costs the page one attempt rather
    /// than a stalled refresh. Silent on failure: the chart keeps the last
    /// picture it had, and the connection window is where a link problem is
    /// reported.
    /// One computer's last successful figures, on this phone.
    private struct CachedUsage: Codable {
        var overview: UsageOverview
        var savedAt: Date
    }

    private static func usageCacheKey(_ hostId: String) -> String {
        "usage.overview.\(hostId)"
    }

    private func loadCachedUsage(hostId: String) {
        let key = Self.usageCacheKey(hostId)
        guard let data = UserDefaults.standard.data(forKey: key),
              let cached = try? JSONDecoder().decode(CachedUsage.self, from: data) else {
            usageOverview = nil
            usageCachedAt = nil
            usageFromCache = false
            return
        }
        usageOverview = cached.overview
        usageCachedAt = cached.savedAt
        usageFromCache = true
    }

    private func saveCachedUsage(_ overview: UsageOverview, hostId: String) {
        let cached = CachedUsage(overview: overview, savedAt: Date())
        guard let data = try? JSONEncoder().encode(cached) else { return }
        UserDefaults.standard.set(data, forKey: Self.usageCacheKey(hostId))
        usageCachedAt = cached.savedAt
        usageFromCache = false
    }

    func loadUsageOverview() async {
        // Which computer this read is about. A host switch while the request is
        // in flight must not let the old computer's numbers land under the new
        // one's cache key.
        let requestedHostId = host?.hostId
        // The stored copy is shown before the network is asked, so a cold start
        // or an unreachable computer never empties the top half of the home
        // page. A different computer is a different cache: the figures must not
        // carry over.
        if let host {
            if usageCacheHostId != host.hostId {
                usageCacheHostId = host.hostId
                loadCachedUsage(hostId: host.hostId)
            }
        } else if usageCacheHostId != nil {
            usageCacheHostId = nil
            usageOverview = nil
            usageCachedAt = nil
            usageFromCache = false
        }
        guard !usageLoading else {
            usageReloadPending = true
            return
        }
        usageLoading = true
        defer {
            usageLoading = false
            if usageReloadPending {
                usageReloadPending = false
                Task { await loadUsageOverview() }
            }
        }

        var readings: [UsageOverview] = []

        // The computer this phone is already open on, over the socket it has.
        if let connection,
           let overview = try? await connection.call("usage.overview", as: UsageOverview.self) {
            readings.append(overview)
        }

        // Every other computer the account knows, one at a time. A phone has
        // one socket's worth of attention, and holding three open to read a
        // chart is a cost the chart cannot justify.
        for desktop in account.desktops
        where desktop.online && desktop.deviceId != host?.deviceId {
            if let overview = await usageOverview(of: desktop) {
                readings.append(overview)
            }
        }

        guard !readings.isEmpty else { return }
        guard host?.hostId == requestedHostId else { return }
        let merged = UsageOverview.merged(readings)
        usageOverview = merged
        if let host { saveCachedUsage(merged, hostId: host.hostId) }
    }

    /// One computer's usage, over a socket of its own that is closed again.
    ///
    /// - Parameter desktop: the computer, as the account lists it.
    /// - Returns: what it answered, or `nil` when it did not.
    private func usageOverview(of desktop: AccountDesktop) async -> UsageOverview? {
        // A usage read of an account desktop is an account-relay call. A
        // self-hosted server has neither account computers nor this endpoint.
        guard !isSelfHosted else { return nil }
        guard let relay = URL(string: RelayTier.paidBaseURL),
              let granted = try? await account.connect(to: desktop, engine: nil)
        else { return nil }
        let baseURL = relay
            .appendingPathComponent("r")
            .appendingPathComponent(granted.room)
            .absoluteString
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let temporary = PairedHost(
            hostId: desktop.deviceId,
            hostName: desktop.name,
            authority: nil,
            deviceId: desktop.deviceId,
            deviceToken: granted.token,
            baseURL: baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL,
        )
        let connection = makeConnection(host: temporary, endpoint: .relay(baseURL: temporary.baseURL ?? baseURL))
        defer { Task { await connection.disconnect() } }
        do {
            _ = try await connection.connect()
            return try await connection.call("usage.overview", as: UsageOverview.self)
        } catch {
            return nil
        }
    }

    /// Whether the poll that follows a running turn is up.
    var runningPollIsActive: Bool { runningPollCoordinator.isActive }
    /// Bumped after every running-poll tick.
    ///
    /// Views observe this number and re-read their cached page under their own
    /// single-flight lock. An integer rather than a callback keeps the model
    /// from holding a view.
    var runningPollTicks: Int { runningPollCoordinator.ticks }
    /// When the running poll last read the session list.
    var lastPollTickAt: Date? { runningPollCoordinator.lastTickAt }
    /// How often it asks.
    ///
    /// Ten seconds on a relayed link -- the interval exists because of the
    /// relay's bandwidth -- and three on the operator's own network, where the
    /// cost is nothing and a turn ending should be seen while the operator is
    /// still watching. See ``RunningPoll/localInterval``.
    ///
    /// While a prompt is held for the end of the turn it is three either way:
    /// that tick is the delay between the answer finishing and the operator's
    /// message going, and ten seconds of it reads as a send that did not happen.
    /// See ``RunningPoll/heldPromptInterval``.
    var runningPollInterval: Duration {
        if !pendingPrompts.isEmpty { return RunningPoll.heldPromptInterval }
        return isLocalCommunication ? RunningPoll.localInterval : RunningPoll.interval
    }
    /// Consecutive connection-shaped read failures; two earn a reconnect attempt.
    var runningPollFailures: Int { runningPollCoordinator.failures }
    /// Whether the host's pushed events are being listened to.
    var listensForHostEvents: Bool { eventListener != nil }
    /// How often pending requests are re-read when nothing has been pushed.
    var interactionFallbackInterval: Duration { Self.interactionPollSeconds }

    /// Measure one round trip to the host.
    ///
    /// `ping` is the cheapest frame the host answers -- it is answered before
    /// any method lookup -- so what is measured is the link, not the host's
    /// work. Not written to the activity log: it is asked every couple of
    /// seconds while the connection window is open, and a log of pings would
    /// bury the requests worth reading.
    ///
    /// - Returns: the round trip in milliseconds, or `nil` when there is no
    ///   socket or it did not answer.
    @discardableResult
    func measureLatency() async -> Double? {
        guard let connection else { return nil }
        let started = ContinuousClock.now
        do {
            _ = try await connection.call("ping", as: PingResult.self)
        } catch let error as MizarError where error.code == "EMPTY_RESULT" {
            // An answer with nothing in it is still an answer: the round trip
            // happened, which is all this measures.
        } catch {
            return nil
        }
        guard connection === self.connection else { return nil }
        let taken = ContinuousClock.now - started
        let milliseconds = Double(taken.components.seconds) * 1000
            + Double(taken.components.attoseconds) / 1e15
        latencySamples.append(milliseconds)
        if latencySamples.count > Self.latencyHistory {
            latencySamples.removeFirst(latencySamples.count - Self.latencyHistory)
        }
        return milliseconds
    }

    /// The host's answer to `ping`: its own clock, which is not needed here.
    fileprivate struct PingResult: Decodable, Sendable {
        let time: Double?
    }

    /// Put what this phone already knows on screen, before asking anybody.
    ///
    /// The point of the stored index. Every one of these three used to be the
    /// result of a request made while the screen was opening, so a phone on a
    /// slow link showed an empty list and unnamed sessions until the round trip
    /// came back -- and showed them forever if it never did.
    ///
    /// Reading it is a disk trip, and the machine can change during one: a
    /// slower read of the first computer's list landing after the operator switched
    /// draws that computer's sessions under this one. The machine is recorded before
    /// the read and checked after it, which is the same rule the network reads
    /// follow. The socket is deliberately not part of it: this runs before the
    /// handshake, and a stored list belongs to the machine rather than to the
    /// connection that happens to be opening.
    ///
    /// - Parameter hostId: the machine to read for.
    private func loadIndex(for hostId: String) async {
        // The *machine* being opened, not the current connection: this read runs
        // before the handshake, and `currentTag` is deliberately nil until there
        // is a socket. Asking for the tag here abandoned every stored index on
        // launch -- the list was empty until the network answered, and stayed
        // empty when it did not, which is the one case the cache exists for.
        guard host?.hostId == hostId else {
            log.add(.cache, "index: read for \(hostId) abandoned, that machine is no longer open")
            return
        }
        guard let indexes = sessionIndexStore(for: hostId) else {
            hasStoredIndex = false
            log.add(.cache, "index: no exact server scope for \(hostId)")
            return
        }
        guard let storedIdentity = sessionDirectoryIdentity(for: hostId) else {
            hasStoredIndex = false
            log.add(.cache, "index: authorization scope for \(hostId) is incomplete")
            return
        }
        let stored = await indexes.load(hostId: hostId)
        // After the await: what the phone holds is the first computer's list, and the
        // second computer is the one on screen.
        guard host?.hostId == hostId,
              sessionDirectoryIdentity(for: hostId) == storedIdentity else {
            log.add(.cache, "index: read for \(hostId) abandoned, its exact scope changed")
            return
        }
        let mergedForRecovery: SessionIndex?
        if let stored {
            // The file is the old half of the same directory. A live list may
            // already be in memory after a reconnect, so merge it as the newer
            // legacy answer instead of letting a disk read roll the screen back.
            let current = currentSessionIndex(hostId: hostId)
            let merged = SessionDirectory.mergingLegacy(
                current.sessions,
                into: stored,
                agentId: engineScope?.rawValue,
            )
            mergedForRecovery = merged
            // Publish the reliable directory before any body-cache recovery. A
            // large confirmed-body pass must never hold the saved session list
            // off screen.
            adoptSessionDirectory(merged)
            log.add(
                .cache,
                "index: read \(merged.sessions.count) sessions, "
                    + "\(merged.historicalSessions?.count ?? 0) historical, "
                    + "\(merged.titles.count) titles"
                    + (merged.workspaces.map { ", \($0.count) workspaces" } ?? ", no workspace list"),
            )
        } else {
            mergedForRecovery = nil
            log.add(.cache, "index: nothing stored for this machine yet")
        }

        let overlay = await confirmedStashOverlay(
            hostId: hostId,
            identity: storedIdentity,
        )
        guard host?.hostId == hostId,
              sessionDirectoryIdentity(for: hostId) == storedIdentity else {
            log.add(.cache, "index: overlay for \(hostId) abandoned, its exact scope changed")
            return
        }

        // The overlay is a row store of its own: a session the host never listed
        // can still have a stash body. Publish it whether or not an index exists.
        // The no-index path invents no index, cursor, title or membership.
        stashOverlayEntries = overlay
        publishMergedSessions()
        // The session index and the stash overlay are separate durable records.
        // A scoped overlay row with a readable body is enough for the failed
        // connection screen to keep the shell instead of hiding that body.
        hasStoredIndex = hasStoredIndex || !sessions.isEmpty
        sessionsAreKnown = sessionsAreKnown || !overlay.isEmpty

        guard let merged = mergedForRecovery else { return }
        Task { [weak self] in
            guard let self else { return }
            let recovered = await self.recoveringConfirmedOrphans(in: merged, identity: storedIdentity)
            guard !recovered.isEmpty,
                  self.host?.hostId == hostId,
                  self.sessionDirectoryIdentity(for: hostId) == storedIdentity
            else { return }
            var current = self.currentSessionIndex(hostId: hostId)
            let activeIds = Set(current.sessions.map(\.sessionId))
            let historicalIds = Set(current.historicalSessions?.map(\.sessionId) ?? [])
            let additions = recovered.filter {
                !activeIds.contains($0.sessionId) && !historicalIds.contains($0.sessionId)
            }
            guard !additions.isEmpty else { return }
            current.historicalSessions = ((current.historicalSessions ?? []) + additions)
                .sorted {
                    if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                    return $0.sessionId < $1.sessionId
                }
            _ = await self.commitStoredSessionDirectory(current, identity: storedIdentity)
        }
    }

    /// Keep only stash rows whose body is readable through this exact directory
    /// scope.
    ///
    /// The current scoped overlay is trusted metadata. The legacy host-only
    /// file contributes candidate ids only: each one is adopted solely after its
    /// body is readable in this exact scope, and its title/time are rebuilt from
    /// that body rather than copied across scopes.
    private func confirmedStashOverlay(
        hostId: String,
        identity: SessionDirectoryIdentity,
    ) async -> [StashSessionOverlayEntry] {
        let scoped = await stashOverlay.load(
            hostId: hostId,
            scopeKey: identity.stashOverlayScopeKey,
        )
        let legacy = await stashOverlay.loadLegacy(hostId: hostId)
        var scopedByID: [String: StashSessionOverlayEntry] = [:]
        for entry in scoped {
            scopedByID[entry.sessionId] = entry
        }
        let startingDirectory = currentSessionIndex(hostId: hostId)
        var knownDirectoryIDs = Set(startingDirectory.sessions.map(\.sessionId))
        knownDirectoryIDs.formUnion(startingDirectory.historicalSessions?.map(\.sessionId) ?? [])
        let legacyIDs = Set(legacy.map(\.sessionId))
            .subtracting(scopedByID.keys)
            .subtracting(knownDirectoryIDs)
        let candidateIDs = Set(scopedByID.keys)
            .union(legacyIDs)
            .subtracting(knownDirectoryIDs)
        var confirmed: [StashSessionOverlayEntry] = []
        var migrated: [StashSessionOverlayEntry] = []
        let ordered = candidateIDs.sorted {
            let left = scopedByID[$0]?.updatedAt ?? 0
            let right = scopedByID[$1]?.updatedAt ?? 0
            return left == right ? $0 < $1 : left > right
        }
        for (offset, sessionId) in ordered.enumerated() {
            if offset > 0, offset.isMultiple(of: 32) {
                await Task.yield()
            }
            guard !Task.isCancelled,
                  host?.hostId == hostId,
                  sessionDirectoryIdentity(for: hostId) == identity
            else { return [] }
            let currentDirectory = currentSessionIndex(hostId: hostId)
            if currentDirectory.sessions.contains(where: { $0.sessionId == sessionId })
                || currentDirectory.historicalSessions?.contains(where: {
                    $0.sessionId == sessionId
                }) == true {
                continue
            }
            guard let cache = conversationCache(for: sessionId) else {
                continue
            }
            let cached = await cache.load(sessionId: sessionId)
            guard !Task.isCancelled,
                  host?.hostId == hostId,
                  sessionDirectoryIdentity(for: hostId) == identity
            else { return [] }
            guard let cached,
                  cached.sessionId == sessionId,
                  !cached.items.isEmpty || cached.throughSeq != nil
            else { continue }
            if let entry = scopedByID[sessionId] {
                confirmed.append(entry)
            } else if let derived = stashOverlayEntry(from: cached, sessionId: sessionId) {
                confirmed.append(derived)
                migrated.append(derived)
            }
        }
        guard !migrated.isEmpty else { return confirmed }
        guard host?.hostId == hostId,
              sessionDirectoryIdentity(for: hostId) == identity
        else { return [] }
        _ = await stashOverlay.upsert(
            hostId: hostId,
            scopeKey: identity.stashOverlayScopeKey,
            newEntries: migrated,
        )
        guard host?.hostId == hostId,
              sessionDirectoryIdentity(for: hostId) == identity
        else {
            return []
        }
        return confirmed
    }

    /// Rebuild overlay metadata from a body proved through the current scope.
    private func stashOverlayEntry(
        from cached: CachedConversation,
        sessionId: String,
    ) -> StashSessionOverlayEntry? {
        for item in cached.items.reversed() {
            guard case .message(_, .assistant, let text, let at) = item else {
                continue
            }
            let title = StashSessionOverlay.title(fromAnswerBody: text)
            guard !title.isEmpty else { continue }
            return StashSessionOverlayEntry(
                sessionId: sessionId,
                updatedAt: cached.syncedUpdatedAt
                    ?? at.timeIntervalSince1970 * 1000,
                title: title,
            )
        }
        return nil
    }

    /// The directory currently visible in this exact agent scope.
    private func currentSessionIndex(hostId: String) -> SessionIndex {
        let overlayIds = Set(stashOverlayEntries.map(\.sessionId))
        var index = SessionIndex(
            hostId: hostId,
            sessions: hostSessions,
            titles: titles.filter { !overlayIds.contains($0.key) },
            workspaces: workspaces,
            updatedAt: sessionDirectoryUpdatedAt ?? Date(),
        )
        index.historicalSessions = historicalHostSessions.isEmpty
            ? nil
            : historicalHostSessions
        index.catalogCursor = sessionCatalogCursor
        return index
    }

    /// Project one checked directory into the model. The caller owns scope and
    /// persistence checks; this is the one publication point for catalog data.
    private func adoptSessionDirectory(_ index: SessionIndex) {
        hostSessions = Self.scoped(index.sessions, to: engineScope)
        historicalHostSessions = Self.scoped(index.historicalSessions ?? [], to: engineScope)
        sessionCatalogCursor = index.catalogCursor
        sessionDirectoryUpdatedAt = index.updatedAt
        adoptTitles(from: hostSessions + historicalHostSessions)
        if !index.titles.isEmpty {
            var next = titles
            next.merge(index.titles) { _, stored in stored }
            if next != titles { titles = next }
        }
        if let storedWorkspaces = index.workspaces {
            workspaces = Self.scoped(storedWorkspaces, to: engineScope)
        }
        hasStoredIndex = !hostSessions.isEmpty
            || !historicalHostSessions.isEmpty
            || !(workspaces ?? []).isEmpty
        sessionsAreKnown = true
        publishMergedSessions()
    }

    /// Restore rows proven by this exact scope's persisted workspace membership
    /// or title index, but only when the corresponding body cache exists.
    ///
    /// IDs are never inferred from file names or guessed across agents. The
    /// recovered rows remain historical: a workspace membership or title entry
    /// says this identity and body were once known here, not that the host has
    /// it active now.
    private func recoveringConfirmedOrphans(
        in index: SessionIndex,
        identity: SessionDirectoryIdentity,
    ) async -> [SessionRow] {
        var known = Set(index.sessions.map(\.sessionId))
        known.formUnion(index.historicalSessions?.map(\.sessionId) ?? [])
        var workspacePath: [String: String] = [:]
        for workspace in index.workspaces ?? [] {
            for sessionId in workspace.sessionIds ?? [] where workspacePath[sessionId] == nil {
                workspacePath[sessionId] = workspace.path
            }
        }
        let candidates = Set(workspacePath.keys)
            .union(index.titles.keys)
            .subtracting(known)
        guard !candidates.isEmpty else { return [] }

        var recovered: [SessionRow] = []
        let ordered = candidates.sorted()
        for (offset, sessionId) in ordered.enumerated() {
            if offset > 0, offset.isMultiple(of: 32) {
                await Task.yield()
            }
            guard !Task.isCancelled,
                  sessionDirectoryIdentity(for: identity.hostId) == identity
            else { break }
            guard let cache = conversationCache(for: sessionId),
                  let cached = await cache.load(sessionId: sessionId),
                  cached.sessionId == sessionId,
                  !cached.items.isEmpty || cached.throughSeq != nil
            else { continue }
            guard !Task.isCancelled,
                  sessionDirectoryIdentity(for: identity.hostId) == identity
            else { break }
            let updatedAt = cached.syncedUpdatedAt
                ?? cached.syncedAt.timeIntervalSince1970 * 1000
            recovered.append(
                SessionRow(
                    sessionId: sessionId,
                    updatedAt: updatedAt,
                    running: false,
                    blank: cached.items.isEmpty,
                    agentAvailable: true,
                    cwd: workspacePath[sessionId],
                    title: index.titles[sessionId],
                ),
            )
            log.add(.cache, "index: recovered confirmed historical session \(sessionId)")
        }
        return recovered
    }

    /// Commit a directory improvement that does not come from a live socket,
    /// such as confirmed orphan recovery. It participates in the same write
    /// serialization as catalog answers and may never advance the cursor.
    private func commitStoredSessionDirectory(
        _ proposed: SessionIndex,
        identity: SessionDirectoryIdentity,
    ) async -> Bool {
        await withSessionDirectoryWrite { () -> Bool in
            guard sessionDirectoryIdentity(for: identity.hostId) == identity,
                  let indexes = sessionIndexStore(for: identity.hostId)
            else { return false }
            var next = proposed
            next.hostId = identity.hostId
            switch await indexes.saveChecked(next) {
            case .persisted, .unchanged:
                guard sessionDirectoryIdentity(for: identity.hostId) == identity else {
                    return false
                }
                adoptSessionDirectory(next)
                return true
            case .failed, .unverified:
                return false
            }
        }
    }

    /// Write down what is on screen, so a later launch starts from it.
    ///
    /// Called after every successful update rather than on a timer: the stored
    /// index is then always the last thing the host actually said, and never a
    /// mixture of that and something this app inferred.
    @discardableResult
    private func persistIndex() async -> Bool {
        await withSessionDirectoryWrite { () -> Bool in
            guard let hostId = host?.hostId,
                  let indexes = sessionIndexStore(for: hostId)
            else { return false }
            // Overlay titles are inferred from a letter. They stay on screen,
            // and they stay out of the index: the next launch must not treat
            // them as something the host said.
            let overlayIds = Set(stashOverlayEntries.map(\.sessionId))
            let hostTitles = titles.filter { !overlayIds.contains($0.key) }
            log.add(
                .cache,
                "index: wrote \(hostSessions.count) sessions, \(hostTitles.count) titles"
                    + (workspaces.map { ", \($0.count) workspaces" } ?? ", no workspace list"),
            )
            var index = currentSessionIndex(hostId: hostId)
            index.titles = hostTitles
            switch await indexes.saveChecked(index) {
            case .persisted, .unchanged:
                sessionDirectoryUpdatedAt = index.updatedAt
                return true
            case .failed:
                log.add(.cache, "index: checked write failed; keeping the previous directory")
                return false
            case .unverified:
                log.add(.cache, "index: checked write was unverified; cursor not advanced")
                return false
            }
        }
    }

    /// Start the first connect once, from a task the view lifecycle cannot cancel.
    ///
    /// Safe to call from every appearance: the second call is a no-op.
    func scheduleStart() {
        guard startTask == nil else { return }
        startTask = Task { [weak self] in
            await self?.start()
        }
    }

    /// What is stored about this phone's pairing, read without a screen.
    ///
    /// `host` is set by ``start()``, which a background launch never runs: a
    /// `BGAppRefreshTask` wake arrives before any view, and the root view's
    /// `.task` is what calls ``scheduleStart()``. A wake that decided from
    /// `host` alone would write "no computer is paired" about a phone that has
    /// one -- true of a model nobody loaded, false of the phone, and the log is
    /// the only evidence a wake leaves behind.
    ///
    /// So the store is asked directly. It is a keychain read of a handful of
    /// items, and the fast path is the foreground one, where `host` already says
    /// the answer.
    ///
    /// - Returns: what the credentials store says. `.unknown` when it cannot be
    ///   read -- the keychain does not answer before the first unlock after a
    ///   restart -- which is a third answer, not "no computer".
    func storedPairing() async -> BackgroundSync.Pairing {
        if host != nil { return .paired }
        do {
            return try await credentials.loadAll().isEmpty ? .unpaired : .paired
        } catch {
            return .unknown
        }
    }

    /// The manual pairing entrance is gone from the product; it survives for
    /// UI tests and local development only, behind the launch argument that
    /// already creates the pairing.
    static var showsManualPairing: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-mizarPairURI")
        #else
        false
        #endif
    }

    /// Remove legacy QR pairings, except those the account still lists.
    ///
    /// The account is now the only way in. A pairing whose host id is one of
    /// the account's computers is the same machine and stays (hidden from the
    /// list, used for a launch connection). An absent pairing loses its
    /// credential and ephemeral remembered selection, while its scoped session
    /// directory remains on disk for an explicit cleanup action.
    private func reconcileLegacyHosts() async {
        // The reconcile rule is an account rule: a pairing whose computer is
        // not on this account is a legacy QR. A self-hosted server has no
        // account roster to reconcile against, and deleting its pairings
        // because the roster is empty is the one thing a switch must not do.
        guard !isSelfHosted,
              !Self.showsManualPairing,
              account.desktopsError == nil,
              !account.desktops.isEmpty else { return }
        let known = Set(account.desktops.map(\.deviceId))
        // A pairing records the *host's* Mizar id, while `/desktops` lists the
        // *account* device id. They are different namespaces, and a QR pairing
        // made against the current host therefore never matches `known` --
        // reconciling on the id alone deleted the one pairing that had just
        // worked (and left older records whose tokens the host had rotated).
        // The display name is what both sides agree on for the same machine;
        // ids still win when they are present.
        let knownNames = Set(account.desktops.map { $0.name.lowercased() })
        var kept: [PairedHost] = []
        for host in hosts {
            // A pairing on a relay that is not a public one was made while a
            // self-hosted server was configured. It is not a legacy QR and it
            // is not on this account's roster: it is kept for the switch back.
            if let baseURL = host.baseURL, !RelayTier.isPublicRelay(baseURL) {
                kept.append(host)
                continue
            }
            if known.contains(host.hostId) || knownNames.contains(host.hostName.lowercased()) {
                kept.append(host)
                continue
            }
            try? await credentials.remove(host)
            agentSkillStore.delete(hostId: host.hostId)
            UserDefaults.standard.removeObject(forKey: "lastSession.\(host.hostId)")
            UserDefaults.standard.removeObject(forKey: Self.usageCacheKey(host.hostId))
        }
        if kept.count != hosts.count {
            log.add(.app, "account-only: removed \(hosts.count - kept.count) legacy pairing(s)")
            hosts = kept
        }
    }

    /// Load any stored pairing and, if there is one, connect.
    ///
    /// A pairing URI passed on the command line takes precedence, which is what
    /// makes the app drivable from `simctl launch` and from a UI test without
    /// typing into fields or tapping through an alert. It is the same payload
    /// the QR carries, so the path exercised is the real one.
    /// One background launch's attempt to register the activity the system just
    /// started, without pretending that a scene has appeared.
    ///
    /// The push-to-start push wakes the process only for a short window. If the
    /// app had been suspended, no connection exists yet, so the token observer
    /// alone cannot send the new activity token to the host. This opens the
    /// already-stored pairing and registers once; the next foreground launch
    /// still runs the ordinary `start()` and replaces this connection.
    private var backgroundRegistrationStarted = false

    /// A token arrived while one registration was in flight.
    ///
    /// `push.register` is built from the token store at the start of the read.
    /// A token ActivityKit issues a moment later would otherwise be dropped by
    /// the "one at a time" guard and wait for the next 60-second host replay,
    /// which carries the host's older cached body. One follow-up pass closes
    /// that window without turning the wake into a polling loop.
    private var backgroundRegistrationPending = false

    func registerPushInBackground() async {
        guard !isUnpairing else { return }
        guard !backgroundRegistrationStarted else {
            backgroundRegistrationPending = true
            return
        }
        let authorizationAtStart = liveActivityAuthorizationRevision
        let unpairAtStart = liveActivityUnpairRevision
        backgroundRegistrationStarted = true
        defer {
            backgroundRegistrationStarted = false
            if backgroundRegistrationPending {
                backgroundRegistrationPending = false
                Task { await registerPushInBackground() }
            }
        }
        do {
            let storedHosts = try await credentials.loadAll()
            guard !isUnpairing,
                  unpairAtStart == liveActivityUnpairRevision,
                  authorizationAtStart == liveActivityAuthorizationRevision else { return }
            let authorized = liveActivityHostsAuthorized(storedHosts)
            guard !authorized.isEmpty else { return }
            let cached = KeychainAccountStore().load()
            let identity = isSelfHosted
                ? RelayIdentity.guest(clientId: account.installId)
                : RelayIdentity(clientId: account.installId, accountToken: cached?.token)
            var headers = identity.headers
            headers.merge(identity.sessionHeaders) { _, new in new }
            if let state = await multiHostLiveActivity.refresh(
                hosts: authorized, relayHeaders: headers,
                accountId: isSelfHosted ? nil : cached?.profile.id,
                routeSettings: .init(
                    localNetworkFirst: settings.localNetworkFirst,
                    directConnection: settings.directConnection,
                ),
            ), !isUnpairing,
               unpairAtStart == liveActivityUnpairRevision,
               authorizationAtStart == liveActivityAuthorizationRevision {
                let focused = applyingNarrativeFocus(state)
                aggregateLiveActivityState = focused
                await liveActivity.refresh(state: focused)
            }
        } catch {
            log.add(.connection, "background activity registration could not load paired hosts")
        }
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        await waitForLaunchReset()
        #if DEBUG
        // A shared phone, or a reviewer account with a pairing left over from
        // somebody else's account, cannot reach Settings to unpair: the shell
        // stops on "cannot reach the computer". This launch flag is the only
        // way back to the welcome screen without erasing the whole device.
        if ProcessInfo.processInfo.arguments.contains("-mizarForgetPairings") {
            try? await credentials.clear()
            host = nil
            hosts = []
            phase = .unpaired
        }
        #endif
        // Launching is opening the app, so the Live Activity's flag starts set.
        // Only the flag: the session list has not been read yet, and "nothing is
        // running" must not be confused with "nothing is known".
        liveActivity.appOpened()
        log.add(
            .app,
            "launch \(Self.versionLine) on \(Self.deviceModel); flags: \(Self.launchFlags.joined(separator: " "))",
        )
        // What the switches were at this launch, which is the one line that
        // answers "I turned that off, why did it still arrive" from a log alone:
        // a push that was suppressed and a push that arrived because the switch
        // was never written down look identical from the notification.
        let suppressed = settings.values.notifications.suppressed
        log.add(
            .settings,
            "loaded: "
                + (suppressed.isEmpty
                    ? "every notification kind on"
                    : "off: \(suppressed.map(\.rawValue).sorted().joined(separator: ", "))")
                + "; live activity \(settings.values.liveActivitiesEnabled ? "on" : "off")",
        )
        if let adopted = host, phase == .ready {
            // The guide already projected this computer from its saved first
            // screen. A later launch preference must not replace it with the
            // most recently paired machine, and a failed dial must not take
            // the cached screen down.
            log.add(.cache, "onboarding: keeping projected first screen \(adopted.hostId)")
            if connection == nil, !adopted.deviceToken.isEmpty {
                do {
                    try await connect(using: adopted)
                } catch {
                    host = adopted
                    phase = .ready
                    log.add(
                        .connection,
                        "onboarding: dial failed; cached first screen stays \(adopted.hostId)",
                    )
                }
            }
            return
        }
        if !Self.launchPairingURIs.isEmpty {
            // Every URI, in order, not just the first. A phone that manages two
            // computers is a supported arrangement and this is the only way to reach
            // it without walking the pairing screen once per machine -- and it
            // is the arrangement in which anything scoped to one machine can be
            // seen at all. The last one paired is the one left open, which is
            // what makes the order meaningful.
            for raw in Self.launchPairingURIs {
                guard let target = PairingURI.parse(raw) else { continue }
                await pair(with: target, deviceName: Self.deviceName)
            }
            return
        }
        do {
            hosts = try await credentials.loadAll().sorted { $0.pairedAt < $1.pairedAt }
            log.add(
                .connection,
                "pairings loaded: \(hosts.count) ["
                    + hosts.map { "\($0.hostId.prefix(8)):\($0.deviceToken.count)" }.joined(separator: ",")
                    + "]",
            )
            // A usable local pairing is the authorization this launch already
            // has. Let the account directory refresh behind it, because a slow
            // or temporarily failed roster must not stand between the operator
            // and the session index already on this phone. Only a launch with
            // nothing local waits for the existing foreground discovery.
            let hasLocalHost = hostsOnCurrentServer.contains {
                !$0.deviceToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let shouldDiscoverDesktopRoster = !isSelfHosted
                && account.isLoggedIn
                && account.desktops.isEmpty
            if shouldDiscoverDesktopRoster {
                if hasLocalHost {
                    Task { [weak self] in
                        guard let self else { return }
                        await self.account.loadDesktops()
                        guard self.account.desktopsError == nil else { return }
                        await self.reconcileLegacyHosts()
                    }
                } else {
                    await account.loadDesktops()
                    if account.desktopsError == nil {
                        await reconcileLegacyHosts()
                    }
                }
            }
            // The machine the operator last opened, not the one paired last:
            // with several computers paired, "paired last" is a fact about a past
            // setup step, and opening it leaves the session list, the pending
            // approvals, the Live Activity and the push registration on a computer
            // the operator was not using. `HostSelection` also owns the fallback
            // for a fresh install and a forgotten machine.
            // Only a pairing made through the configured server may be
            // dialled. The others stay on disk for a switch back, but opening
            // one here would put this phone on a relay the operator did not
            // choose.
            let currentHosts = hostsOnCurrentServer
            let storedLastOpenedId = LastOpenedHostStore.stored()
            let migratedLastOpenedId = uniquelyScopedLastOpenedHostId()
            guard let stored = HostSelection.preferred(
                in: currentHosts,
                lastOpenedId: migratedLastOpenedId,
            ) else {
                phase = .unpaired
                return
            }
            host = stored
            // The background stash pull starts beside the dial and writes
            // host-scoped overlay rows. Settle the pairing's agent before that
            // task exists so its authorization scope cannot be captured as
            // "all agents" and then be discarded by the handshake.
            engineScope = stored.engine.flatMap(AgentEngine.init(rawValue:))
                ?? Self.defaultEngine(for: stored)
            surfaceScope = Self.storedSurface(for: stored.hostId, engine: engineScope)
            // Written back so an install from before this rule starts keeping
            // the memory from the machine it is opening now.
            if storedLastOpenedId == nil || migratedLastOpenedId != nil {
                LastOpenedHostStore.store(stored.hostId)
            }
            // The stash pull starts *beside* the dial, not after it. Waiting for
            // the connection would mean waiting for the very thing the pull is
            // there to replace: a computer that is not answering costs a leash
            // (6 s direct, 20 s relay) before a single letter is asked for, and
            // the operator would stare at an empty conversation for exactly
            // that long. Nothing here depends on the socket, and the pull is
            // skipped by itself if the socket wins the race.
            let stashPull = Task { [weak self] in
                await self?.pullStash(for: stored)
            }
            do {
                try await connect(using: stored)
            } catch {
                failConnection(error, authority: host?.authority)
            }
            // Joined rather than left running: the pull writes the conversation
            // cache, and a bundle folded in after the launch had already put a
            // conversation on screen would change it under the operator.
            await stashPull.value
            // A run that asked for another computer by name goes there now, on
            // the same path the host list takes -- a switch with no tap.
            if let requested = Self.launchSelectedHost, requested != host?.hostId {
                await open(hostId: requested)
            }
        } catch {
            failConnection(error, authority: host?.authority)
        }
    }

    /// Ask the relay for the letters written while this phone was away.
    ///
    /// The mailbox stays after the computer's tunnel comes back. It is removed
    /// when this phone acknowledges, or when the relay expires, quotas, or
    /// sweeps it. Cold launch asks beside the first dial. A return to the
    /// foreground and a switch to another computer ask only after that dial
    /// has failed, which leaves `phase` as `.failed` rather than `.ready`.
    ///
    /// Failures are silent. An old relay, a self-hosted one without the
    /// feature, a room with no letters and a refused credential all mean the
    /// same thing to the operator -- behave as before -- and none of them is a
    /// connection problem worth a banner.
    ///
    /// - Parameter host: the computer the launch is opening.
    private func pullStash(for host: PairedHost) async {
        let startedAt = Date()
        let sinceLastPull = StashPullPolicy.secondsSinceLastPull(
            lastPull: lastStashPullAt[host.hostId],
            now: startedAt,
        )
        guard StashPullPolicy.shouldPull(
            localAgentMode: isLocalAgentMode,
            connected: isConnected,
            readyPhase: phase == .ready,
            relayBaseURL: host.baseURL,
            secondsSinceLastPull: sinceLastPull,
        ) else {
            // "No letter arrived" and "the letter was never asked for" look the
            // same on screen, and the difference is three booleans.
            log.add(
                .sync,
                "stash: skipped the pull (local=\(isLocalAgentMode) "
                    + "connected=\(isConnected) ready=\(phase == .ready) "
                    + "since=\(sinceLastPull.map { Int($0) } ?? -1))"
            )
            return
        }
        guard let baseURL = host.baseURL, !baseURL.isEmpty else { return }
        lastStashPullAt[host.hostId] = startedAt
        // A closed relay answers a pull only for the account it carries, and the
        // session header is the only thing that proves which one this is. Sent on
        // exactly the hosts that are owed it -- never to an arbitrary relay.
        let stashSessionHeaders =
            !isSelfHosted && AccountClient.isAccountHost(baseURL)
            ? account.identity.sessionHeaders
            : [:]
        guard let client = StashClient(
            relayBaseURL: baseURL,
            hostId: host.hostId,
            deviceId: host.deviceId,
            deviceToken: host.deviceToken,
            sessionHeaders: stashSessionHeaders,
        ) else { return }
        do {
            switch try await client.pull() {
            case .notAvailable:
                log.add(.sync, "stash: nothing waiting")
            case .bundles(let pulled) where pulled.isEmpty:
                log.add(.sync, "stash: nothing waiting")
            case .bundles(let pulled):
                var opened: [StashBundle] = []
                for envelope in pulled {
                    if let bundle = client.open(envelope) {
                        opened.append(bundle)
                    } else {
                        // The identities the AAD was built from, not the letter:
                        // an unopenable bundle is either a different seal or a
                        // pairing this phone moved on from, and the two are told
                        // apart by exactly this line.
                        log.add(
                            .sync,
                            "stash: could not open \(envelope.bundleId) (\(client.aad(for: envelope)))"
                        )
                    }
                }
                let applied = await ingestStash(opened, for: host)
                log.add(
                    .sync,
                    "stash: \(pulled.count) pulled, \(opened.count) opened, \(applied) applied",
                )
                // Acknowledge everything that was pulled, including letters this
                // build could not open: otherwise an unreadable one is fetched
                // again on every launch until the relay expires it.
                try? await client.ack(bundleIds: pulled.map(\.bundleId))
            }
        } catch {
            // Not a connection failure: the socket is dialling at this very
            // moment, and a stash that could not be read changes nothing the
            // operator would otherwise see.
            if !Task.isCancelled {
                log.add(.sync, "stash: pull failed; nothing changed")
            }
        }
    }

    /// Fold pulled bundles into the conversation cache.
    ///
    /// - Parameters:
    ///   - bundles: the decrypted bundles, in the order the relay returned them.
    ///   - host: the computer they belong to.
    /// - Returns: how many turns were synthesized into history.
    private func ingestStash(_ bundles: [StashBundle], for host: PairedHost) async -> Int {
        guard host.hostId == self.host?.hostId else {
            log.add(.cache, "stash: \(host.hostId) is no longer the open machine; bundles not folded in")
            return 0
        }
        let identity = sessionDirectoryIdentity(for: host.hostId)
        var applied = 0
        var overlayCandidates: [StashSessionOverlayEntry] = []
        let hostSessionIds = Set(hostSessions.map(\.sessionId))
        for bundle in bundles {
            // Rechecked after every await the loop can contain: a switch during
            // a fold must not file this machine's turn under the next one.
            guard host.hostId == self.host?.hostId,
                  sessionDirectoryIdentity(for: host.hostId) == identity else {
                log.add(.cache, "stash: \(host.hostId) changed while folding bundles; the rest are dropped")
                return applied
            }
            overlayCandidates.append(
                contentsOf: StashSessionOverlay.entries(
                    from: bundle,
                    excludingHostSessionIds: hostSessionIds,
                ),
            )
            // A bundle carries one session's turn. Fold it into the cache that
            // session's normal reads use: the scoped store's physical key is a
            // digest, so writing the raw session id here would leave a body no
            // scoped read could find.
            let sessionIds = Set(bundle.turns.map(\.sessionId).filter { !$0.isEmpty })
            guard sessionIds.count == 1,
                  let sessionId = sessionIds.first,
                  let cache = conversationCache(for: sessionId)
            else {
                log.add(
                    .cache,
                    "stash: \(bundle.bundleId) has no single exact conversation scope; turns not folded in",
                )
                continue
            }
            let result = await StashIngest.apply(
                bundle: bundle,
                hostId: host.hostId,
                conversations: cache,
                process: stashReplays,
            )
            applied += result.synthesized.count
            for session in result.sessions {
                log.add(
                    .cache,
                    "stash: session \(session) gained \(result.synthesized.count) replayed turns",
                )
            }
        }
        if !overlayCandidates.isEmpty,
           let identity,
           host.hostId == self.host?.hostId,
           sessionDirectoryIdentity(for: host.hostId) == identity {
            _ = await stashOverlay.upsert(
                hostId: host.hostId,
                scopeKey: identity.stashOverlayScopeKey,
                newEntries: overlayCandidates,
            )
            guard host.hostId == self.host?.hostId,
                  sessionDirectoryIdentity(for: host.hostId) == identity
            else { return applied }
            let confirmed = await confirmedStashOverlay(
                hostId: host.hostId,
                identity: identity,
            )
            guard host.hostId == self.host?.hostId,
                  sessionDirectoryIdentity(for: host.hostId) == identity
            else { return applied }
            stashOverlayEntries = confirmed
            publishMergedSessions()
        }
        return applied
    }

    /// Read overlay rows for the open host and fold them into the list.
    private func reloadStashOverlay(for hostId: String) async {
        guard host?.hostId == hostId,
              let identity = sessionDirectoryIdentity(for: hostId)
        else { return }
        let known = Set(hostSessions.map(\.sessionId))
        _ = await stashOverlay.prune(
            hostId: hostId,
            scopeKey: identity.stashOverlayScopeKey,
            knownSessionIds: known,
        )
        let pruned = await confirmedStashOverlay(hostId: hostId, identity: identity)
        guard host?.hostId == hostId,
              sessionDirectoryIdentity(for: hostId) == identity
        else { return }
        stashOverlayEntries = pruned
        publishMergedSessions()
    }

    /// Replace the host's session list and redraw, without touching the overlay store.
    private func replaceHostSessions(_ rows: [SessionRow]) {
        hostSessions = rows
        publishMergedSessions()
    }

    /// The list on screen: scoped host rows plus overlay rows the host has not named.
    private func publishMergedSessions() {
        var visibleHost = Self.scoped(hostSessions, to: engineScope)
        visibleHost = Self.surfaced(visibleHost, to: surfaceScope)
        let hostIds = Set(visibleHost.map(\.sessionId))
            .union(historicalSessions.map(\.sessionId))
        let overlayRows = stashOverlayEntries
            .filter { !hostIds.contains($0.sessionId) }
            .map { StashSessionOverlay.sessionRow(for: $0) }
        let merged = StashSessionOverlay.mergedList(host: visibleHost, overlay: overlayRows)
        guard merged != sessions else { return }
        sessions = merged
        for row in overlayRows where titles[row.sessionId] == nil {
            if let title = row.title, !title.isEmpty {
                titles[row.sessionId] = title
            }
        }
    }

    /// The replayed process text for one session, by turn number.
    ///
    /// Read when a conversation opens, not cached in the model: the records are
    /// written by a launch-time pull for sessions nobody is looking at, and a
    /// screen that asked once would miss a pull that landed after it.
    ///
    /// - Parameter sessionId: the session on screen.
    /// - Returns: the records still inside their seven days, keyed by turn.
    func stashedProcess(for sessionId: String) async -> [Int: StashedReplay] {
        guard let hostId = host?.hostId else { return [:] }
        let records = await stashReplays.load(hostId: hostId, sessionId: sessionId)
        return Dictionary(records.map { ($0.turn, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    /// Open a different machine from the list.
    ///
    /// The whole host-scoped half of the app goes with the machine that is being
    /// left: a catalogue, a pending set, a session list and the model each
    /// session was last told to use are all facts about *that* computer, and the
    /// screen draws them for whichever machine is open.
    ///
    /// - Parameter hostId: the machine to open.
    func open(hostId: String) async {
        guard let next = hostsOnCurrentServer.first(where: {
            $0.hostId == hostId
        }) ?? hosts.first(where: { $0.hostId == hostId }) else { return }
        _ = await open(next)
    }

    /// Open one exact credential record.
    ///
    /// An account switch has already replaced a same-id record with a freshly
    /// minted token. Resolving by host id again would let another origin or
    /// credential with that id win the lookup.
    @discardableResult
    private func open(_ next: PairedHost) async -> Bool {
        // An explicit open supersedes every reconnect decided for the host
        // selection that came before it, including a switch away and back to
        // the same id while an old handshake is still suspended.
        reconnectInvalidation &+= 1
        // Leaving the on-device agent is its own act: a running local turn is
        // stopped rather than left executing behind a screen that can no longer
        // show it (the kernel would still call the model, and an approval that
        // arrived now would fail the turn anyway).
        if isLocalAgentMode { await leaveLocalAgent() }
        let leaving = host?.hostId != next.hostId
        disconnectCurrent()
        // Session ids are the host's, and two machines are two hosts: a choice
        // made on one is not a choice made on the other even when the ids agree,
        // which on a fixture they do. Kept across a reconnect to the *same*
        // machine, where it is still this session's last instruction.
        if leaving {
            modelChoice = [:]
            browsingOfflineAgent = false
        }
        host = next
        // The overlay file is filed under the pairing's exact agent. Settle that
        // choice before reading it, rather than after the handshake, so this read
        // cannot ask for an "all agents" scope that no write ever used.
        engineScope = next.engine.flatMap(AgentEngine.init(rawValue:))
            ?? Self.defaultEngine(for: next)
        surfaceScope = Self.storedSurface(for: next.hostId, engine: engineScope)
        guard let overlayIdentity = sessionDirectoryIdentity(for: next.hostId) else {
            return false
        }
        let overlay = await confirmedStashOverlay(
            hostId: next.hostId,
            identity: overlayIdentity,
        )
        guard host?.hostId == next.hostId,
              sessionDirectoryIdentity(for: next.hostId) == overlayIdentity
        else { return false }
        stashOverlayEntries = overlay
        // The next launch opens this one. Remembered here, when the operator
        // chose it, rather than when a connection happens to succeed: where they
        // chose to be is the question the next launch asks.
        LastOpenedHostStore.store(next.hostId)
        var directoryLoaded = false
        do {
            directoryLoaded = try await connect(using: next)
        } catch {
            failConnection(error, authority: next.authority ?? next.baseURL)
        }
        if connection == nil {
            await pullStash(for: next)
            await reloadStashOverlay(for: next.hostId)
        }
        return directoryLoaded
    }

    /// Switch the one connection to the on-device agent.
    ///
    /// The same connection object and the same protocol as a computer; only the
    /// transport differs (`LocalKernelTransport` in place of a socket), which is
    /// what keeps every screen, notification and poll working unmodified.
    func enterLocalAgent() async {
        guard !isLocalAgentMode || connection == nil else { return }
        browsingOfflineAgent = false
        disconnectCurrent()
        host = nil
        activeEndpoint = nil
        mode = .local
        modelChoice = [:]
        phase = .connecting
        log.add(.connection, "starting the on-device agent")
        localAgent.refreshKeyPresence()
        do {
            let started = try await localAgent.start()
            await adoptLocal(started)
        } catch {
            let message = LocalAgentController.describe(error)
            log.add(.connection, "the on-device agent did not start: \(message)")
            // A mode with no connection behind it is not a mode: leaving it set
            // would draw the computer list with the local host id and no host.
            localAgent.stop()
            mode = .remote
            phase = .failed(message)
        }
    }

    /// Stop a running local turn, drop the connection, keep the kernel.
    func leaveLocalAgent() async {
        await stopLocalTurns()
        disconnectCurrent()
        localAgent.stop()
        mode = .remote
        activeEndpoint = nil
        welcome = nil
        // "Unpaired" is a fact about what is stored, not about this moment: a
        // phone with a computer that simply is not connected is connecting, and
        // every caller here goes on to open one (or to say there is none).
        phase = hosts.isEmpty ? .unpaired : .connecting
        localAgent.refreshKeyPresence()
    }

    /// Ask the kernel to stop every local session the app believes is running.
    ///
    /// Best effort, and deliberately before the disconnect: once the socket is
    /// gone the kernel's approval broker treats the turn as unanswered and fails
    /// it, which is a worse ending than "stopped" for both the log and the
    /// operator. A turn this misses is closed the same way it would be after a
    /// crash -- by the kernel, on the next boot.
    private func stopLocalTurns() async {
        guard let connection, isLocalAgentMode else { return }
        for row in sessions where row.running {
            let payload = JSONValue.object(["sessionId": .string(row.sessionId)])
            _ = try? await loggedCall(
                "session.cancel",
                payload: payload,
                on: connection,
                as: AcceptanceResult.self,
            )
        }
    }

    /// Give a machine the name the operator chose for it, on this phone only.
    ///
    /// - Parameters:
    ///   - label: the name, or `nil` to fall back to the host's own.
    ///   - hostId: the machine to rename.
    func rename(hostId: String, to label: String?) async {
        guard let current = hostsOnCurrentServer.first(where: { $0.hostId == hostId })
                ?? hosts.first(where: { $0.hostId == hostId }),
              let index = hosts.firstIndex(where: {
                  $0.credentialStorageIdentity == current.credentialStorageIdentity
              })
        else { return }
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let renamed = hosts[index].renamed(to: (trimmed?.isEmpty ?? true) ? nil : trimmed)
        hosts[index] = renamed
        if host?.hostId == hostId { host = renamed }
        try? await credentials.save(renamed)
        pendingNameHostId = nil
    }

    /// Forget one machine, leaving the others paired.
    /// - Parameter hostId: the machine to forget.
    func forget(hostId: String) async {
        guard let forgottenHost = hostsOnCurrentServer.first(where: {
            $0.hostId == hostId
        }) ?? hosts.first(where: { $0.hostId == hostId }) else { return }
        // Captured before any pairing state is torn down: the overlay file is
        // keyed by the stable scope this selection derives, and only that exact
        // file may be removed.
        let forgottenOverlayScope = sessionDirectoryIdentity(for: hostId)?.stashOverlayScopeKey
        revokeLiveActivityAuthorization(for: [hostId])
        hosts.removeAll {
            $0.credentialStorageIdentity == forgottenHost.credentialStorageIdentity
        }
        let state = applyingNarrativeFocus(multiHostLiveActivity.forget(hostId: hostId))
        aggregateLiveActivityState = state
        try? await credentials.remove(forgottenHost)
        if !isLocalAgentMode, settings.values.liveActivitiesEnabled {
            await liveActivity.refresh(state: state)
        }
        await multiHostLiveActivity.waitForRefreshCompletion()
        await waitForDirectPushRegistrations(hostIds: [hostId])
        await MultiHostLiveActivityMonitor.unregisterPushRegistration(
            from: forgottenHost,
            relayHeaders: liveActivityRelayHeaders,
            accountId: isSelfHosted ? nil : account.session?.profile.id,
            routeSettings: .init(
                localNetworkFirst: settings.localNetworkFirst,
                directConnection: settings.directConnection,
            ),
        )
        // The machine is gone, so what this phone remembers of it is gone too.
        // Leaving it would show one computer's sessions under another's name the next
        // time somebody paired a machine that reused the id.
        await withSessionDirectoryWrite { () -> Void in
            await sessionIndexStore(for: hostId)?.remove(hostId: hostId)
        }
        agentSkillStore.delete(hostId: hostId)
        // Letters pulled for this machine describe turns of a pairing that no
        // longer exists; the next host to reuse the id must not inherit them.
        await stashReplays.remove(hostId: hostId)
        if let forgottenOverlayScope {
            await stashOverlay.remove(hostId: hostId, scopeKey: forgottenOverlayScope)
        }
        guard host?.hostId == hostId else { return }
        disconnectCurrent()
        if let next = hosts.last {
            // The same rule as opening one from the list: what this phone was
            // told to use was told to the machine that has just been forgotten.
            modelChoice = [:]
            host = next
            LastOpenedHostStore.store(next.hostId)
            _ = try? await connect(using: next)
        } else {
            modelChoice = [:]
            host = nil
            LastOpenedHostStore.store(nil)
            phase = .unpaired
        }
    }

    /// Surface a failed account connection on the banner the app already has.
    func reportAccountFailure(_ error: any Error) {
        let text: String
        if let accountError = error as? AccountError {
            text = account.message(for: accountError)
        } else {
            text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        lastError = text.isEmpty ? nil : text
    }

    /// Keep only the chosen agent's sessions.
    ///
    /// The rule itself is in MizarKit (``WorkspaceCatalog/scoped(_:to:)``), next
    /// to the workspace half and to the tests that hold both, because the two
    /// halves of one screen must not be able to disagree about whose work is on
    /// it.
    ///
    /// - Parameters:
    ///   - rows: the host's rows, or the ones stored.
    ///   - engine: the agent, or `nil` for all of them.
    /// - Returns: the rows to draw.
    static func scoped(_ rows: [SessionRow], to engine: AgentEngine?) -> [SessionRow] {
        WorkspaceCatalog.scoped(rows, to: engine?.wireName)
    }

    /// Keep only the chosen surface's sessions.
    ///
    /// `source` is the host's answer. A row from a build that predates the
    /// field has no source, which is the CLI surface — the same rule the
    /// desktop window uses in ``sessionOnSurface``.
    static func surfaced(_ rows: [SessionRow], to surface: AgentSurface?) -> [SessionRow] {
        guard let surface else { return rows }
        return rows.filter { row in
            let gui = row.namedEngine.map { "\($0)_desktop" } == row.source
            return surface == .gui ? gui : !gui
        }
    }

    /// Keep only the chosen agent's workspaces.
    ///
    /// The second half of the report: a phone scoped to DSH listed DSH's five
    /// folders and, under them, Codex's two, drawn as empty headings because the
    /// sessions in them had already been filtered out. The host no longer sends
    /// them, and this is the phone's own answer to the same question -- for an
    /// older host, for a list stored before this rule existed, and for the frame
    /// between a reconnect and the first answer.
    ///
    /// - Parameters:
    ///   - rows: the host's rows, or the ones stored.
    ///   - engine: the agent, or `nil` for all of them.
    /// - Returns: the rows to draw.
    static func scoped(_ rows: [WorkspaceRow], to engine: AgentEngine?) -> [WorkspaceRow] {
        WorkspaceCatalog.scoped(rows, to: engine?.wireName)
    }

    /// Open a computer the account found, with the token the relay brokered.
    ///
    /// The token is the same kind pairing issues, so the rest of the app only
    /// needs a `PairedHost`: the room is the address, and the account's device
    /// id is the local key. A later `host.info` may teach this record the
    /// computer's own name; the key stays this account's handle for it.
    ///
    /// - Parameters:
    ///   - desktop: the computer, as `/account/v1/desktops` listed it.
    ///   - connection: the room and token `/account/v1/connect` handed back.
    ///   - origin: the account relay's origin, without a path.
    /// A name the operator gave an account computer on this phone.
    private func accountLabelKey(_ deviceId: String) -> String {
        "mizar.hostLabel.\(deviceId)"
    }

    /// The local name for an account computer, when one was set.
    func accountLabel(for deviceId: String) -> String? {
        let value = UserDefaults.standard.string(forKey: accountLabelKey(deviceId)) ?? ""
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Rename an account computer on this phone, and keep any matching paired
    /// record in step so the conversation header and the next launch agree.
    func renameAccountComputer(deviceId: String, to name: String?) async {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: accountLabelKey(deviceId))
        } else {
            UserDefaults.standard.set(trimmed, forKey: accountLabelKey(deviceId))
        }
        if let index = hosts.firstIndex(where: {
            $0.hostId == deviceId && $0.baseURL.flatMap(RelayTier.canonicalOrigin)
                .map({ RelayTier.isPublicRelay($0) }) == true
        }) {
            let updated = hosts[index].renamed(to: trimmed.isEmpty ? nil : trimmed)
            hosts[index] = updated
            if host?.hostId == deviceId { host = updated }
            try? await credentials.save(updated)
        }
    }

    @discardableResult
    func openAccountDesktop(
        _ desktop: AccountDesktop,
        using connection: DesktopConnection,
        at origin: URL,
        engine: AgentEngine? = nil,
    ) async -> Bool {
        guard !isUnpairing else { return false }
        let authorizationAtStart = liveActivityAuthorizationRevision
        let unpairAtStart = liveActivityUnpairRevision
        // Set before the socket opens: the first list read must already be
        // filtered, or the phone shows every agent's sessions for one frame.
        engineScope = engine
        let baseURL = origin
            .appendingPathComponent("r")
            .appendingPathComponent(connection.room)
            .absoluteString
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // appendingPathComponent escapes nothing in an https URL, but trimming
        // the trailing slash keeps it equal to a paired host's baseURL.
        let paired = PairedHost(
            hostId: desktop.deviceId,
            hostName: desktop.name,
            authority: nil,
            deviceId: desktop.deviceId,
            deviceToken: connection.token,
            baseURL: baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL,
            label: accountLabel(for: desktop.deviceId),
            // The relay already minted this token for the agent, so the computer
            // will answer only that agent's rows. Storing the choice is what
            // makes the phone's own filters agree with it on the next launch.
            engine: engine?.rawValue,
        )
        try? await credentials.save(paired)
        guard pairingStillAuthorized(
            hostId: paired.hostId,
            authorizationAtStart: authorizationAtStart,
            unpairAtStart: unpairAtStart,
        ) else {
            if forgottenLiveActivityHosts.contains(paired.hostId) {
                try? await credentials.remove(paired)
            }
            return false
        }
        authorizeLiveActivityHost(paired.hostId)
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == paired.credentialStorageIdentity
        }) {
            hosts[index] = paired
        } else {
            hosts.append(paired)
        }
        return await open(paired)
    }

    /// Open the first durable onboarding snapshot without requiring a socket.
    ///
    /// The snapshot has already passed the readiness writer's capability,
    /// persistence and read-back checks. This method only projects the verified
    /// data into the existing home cache and host selection. A disconnected
    /// computer therefore still opens its first screen.
    @discardableResult
    func applyOnboardingFirstScreen(
        _ snapshot: FirstScreenSnapshot,
        host: PairedHost,
        fromVerifiedEntry: Bool = false,
    ) async -> Bool {
        let identityMatches: Bool
        switch snapshot.scope.serverMode {
        case .official:
            let accountId = snapshot.scope.accountId ?? ""
            let directoryIds = [host.hostId, host.deviceId]
            identityMatches = directoryIds.contains(snapshot.scope.hostId)
                || directoryIds.contains { directoryId in
                    OnboardingCanonicalHostMap.canonicalHostId(
                        accountId: accountId,
                        directoryDeviceId: directoryId,
                    ) == snapshot.scope.hostId
                }
        case .selfHosted:
            identityMatches = snapshot.scope.hostId == host.hostId
                || snapshot.scope.hostId == host.deviceId
        case .local:
            identityMatches = false
        }
        // The typed entry is the row the coordinator already verified. Project
        // its stored snapshot even when the writable token is empty or a later
        // read-only check cannot be repeated. An unverified caller still has
        // to match the snapshot's host.
        guard !host.hostId.isEmpty else { return false }
        guard identityMatches || fromVerifiedEntry else { return false }

        if isLocalAgentMode { await leaveLocalAgent() }
        let changedHost = self.host?.hostId != host.hostId
        if changedHost {
            disconnectCurrent(preserveSelection: true)
        }
        if let index = hosts.firstIndex(where: { $0.hostId == host.hostId }) {
            hosts[index] = host
        } else {
            hosts.append(host)
        }
        if !host.deviceToken.isEmpty {
            try? await credentials.save(host)
        }
        authorizeLiveActivityHost(host.hostId)

        self.host = host
        mode = .remote
        // The cached first screen is already the page. A later connect must not
        // cover it with the first-pairing download.
        firstLoad = false
        if changedHost || connection == nil {
            welcome = nil
            activeEndpoint = nil
        }
        engineScope = AgentEngine(rawValue: snapshot.scope.agentId)
        surfaceScope = Self.storedSurface(for: host.hostId, engine: engineScope)
        connectionError = nil
        linkFailure = nil
        phase = .ready
        LastOpenedHostStore.store(host.hostId)

        var snapshotIndex = snapshot.sessionIndex
        snapshotIndex.hostId = host.hostId
        let snapshotIdentity = sessionDirectoryIdentity(for: host.hostId)
        let store = sessionIndexStore(for: host.hostId)
        let stored = await store?.load(hostId: host.hostId)
        guard let snapshotIdentity,
              self.host?.hostId == host.hostId,
              sessionDirectoryIdentity(for: host.hostId) == snapshotIdentity
        else {
            log.add(.cache, "onboarding: cached first screen discarded; its exact scope changed")
            return false
        }
        var merged = SessionDirectory.mergingLegacy(
            snapshotIndex.sessions,
            into: stored ?? SessionIndex(hostId: host.hostId),
            agentId: snapshot.scope.agentId,
        )
        merged.titles.merge(snapshotIndex.titles) { _, snapshot in snapshot }
        // Readiness proved the workspace snapshot complete. Keep its deletion
        // semantics, but retain historical bodies and catalog position from the
        // exact store already on this phone.
        if let workspaces = snapshotIndex.workspaces {
            merged.workspaces = mergingLegacyWorkspaceMembership(
                workspaces,
                into: merged.workspaces,
                listedSessionIds: Set(snapshotIndex.sessions.map(\.sessionId)),
                retainedSessionIds: Set(merged.sessions.map(\.sessionId)),
            )
        }
        let persisted = await commitStoredSessionDirectory(
            merged,
            identity: snapshotIdentity,
        )
        guard persisted else {
            log.add(.cache, "onboarding: checked directory write failed; first screen not published")
            return false
        }
        let overlay = await confirmedStashOverlay(
            hostId: host.hostId,
            identity: snapshotIdentity,
        )
        guard self.host?.hostId == host.hostId,
              sessionDirectoryIdentity(for: host.hostId) == snapshotIdentity
        else {
            log.add(.cache, "onboarding: overlay discarded; its exact scope changed")
            return false
        }
        stashOverlayEntries = overlay
        publishMergedSessions()

        if case .supported(let overview) = snapshot.usage {
            saveCachedUsage(overview, hostId: host.hostId)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.usageCacheKey(host.hostId))
            usageOverview = nil
            usageCacheHostId = nil
            usageCachedAt = nil
        }
        log.add(
            .cache,
            "onboarding: opened \(host.hostId) from \(merged.sessions.count) cached sessions and "
                + "\(merged.historicalSessions?.count ?? 0) historical rows while "
                + (connection == nil ? "offline" : "online"),
        )
        return true
    }

    /// Tear the live connection down without touching what is stored.
    private func disconnectCurrent(preserveSelection: Bool = false) {
        stopSessionQueuePump()
        sessionDirectoryGeneration &+= 1
        if !preserveSelection { historySyncInvalidation &+= 1 }
        if connection != nil { log.add(.connection, "closing the connection") }
        // Every path that drops a connection drops the mode with it: a pairing,
        // a forget and a switch all end whatever this phone was connected to,
        // and the on-device agent keeps its kernel but not its lambda. Leaving
        // `mode` behind here is how a computer's session list would be drawn
        // under the local agent's host id.
        if isLocalAgentMode {
            localAgent.stop()
            mode = .remote
        }
        interactionPoll?.cancel()
        eventListener?.cancel()
        // Captured, not read inside the task. `Task { await connection?.disconnect() }`
        // reads `connection` when the task *runs*, which can be after the next
        // machine's socket has been assigned -- so the task closed the new
        // connection instead of the old one, and a second pairing failed to
        // connect with "Socket is not connected" before it had said hello.
        let closing = connection
        clearConnection()
        engineScope = nil
        if let closing { Task { await closing.disconnect() } }
        welcome = nil
        // The cross belonged to the link that was just closed. A redial, or a
        // different computer, is a new picture.
        linkFailure = nil
        hostSessions = []
        historicalHostSessions = []
        sessionCatalogCursor = nil
        sessionDirectoryUpdatedAt = nil
        sessionCatalogLegacyScopes.removeAll()
        appliedSessionCatalogSequence.removeAll()
        sessions = []
        stashOverlayEntries = []
        sessionsAreKnown = false
        if !preserveSelection {
            selectedSessionId = nil
        }
        scheduleLiveActivityDisconnectSweep()
        statsError = nil
        conversationError = nil
        // Per-machine facts, cleared with the machine. `workspaces` is that
        // computer's own list: leaving it in place means the next machine's sessions
        // are drawn under this one's workspace names -- and a deleted workspace
        // belonging to a computer this phone is no longer paired with comes back.
        titles = [:]
        workspaces = nil
        hasStoredIndex = false
        // The catalogues, the pending set and the host events are that computer's too,
        // and they are kept rather than re-read: leaving them is how the second
        // machine's picker offered the first machine's models. They are also
        // tagged, so they could not be *read* after a switch -- dropping them
        // here is what keeps "what this phone holds" honest as well.
        modelCatalogState.clear()
        modelCatalogError = nil
        permissionCatalogState.clear()
        pendingState.clear()
        recentHostEventState.clear()
        // Skills are that computer's too. The file stays on disk -- the next
        // launch or the next reconnect reads it back -- but this process does
        // not carry one machine's palette into another's session.
        clearAgentSkills()
        // A held prompt belongs to a session on the machine being left. It
        // cannot be sent anywhere else, and carrying it over would put a bar
        // over a conversation on the next computer with words typed about this
        // one. The log says it was dropped rather than sent, so a prompt that
        // never arrives has an answer in the export.
        if !pendingPrompts.isEmpty {
            log.add(.sync, "\(pendingPrompts.count) held prompt(s) dropped with the computer they were for")
        }
        for delivery in heldDeliveries.values { delivery.task.cancel() }
        heldDeliveries = [:]
        deliveringHeldPrompts = []
        pendingPrompts = [:]
        deliveredPrompts = [:]
        // A choice about the next session on *that* machine, and the next machine
        // may not offer the model at all.
        newSessionModel = nil
        // A preset accepted here is a fact about a session on this computer.
        appliedPermissions = [:]
        backgroundTasksBySession = [:]
        localSessionNotices = [:]
        phase = .launching
    }

    /// Every `mizar://pair` URI from the launch arguments, in the order passed.
    ///
    /// Repeated rather than single, because a phone paired with two computers is the
    /// arrangement the host list exists for and the one an automated run has to
    /// be able to reach: walking the pairing screen twice is a test of the
    /// pairing screen, not of what happens after it. The last one passed is the
    /// one the app is left on.
    private static var launchPairingURIs: [String] {
        launchArguments("-mizarPairURI")
    }

    /// A session to open on launch, from the launch arguments.
    ///
    /// `first` means the newest session. Paired with `-mizarPairURI` this is the
    /// whole automation entry point: it makes any screen reachable from
    /// `simctl launch` without a tap, which is the difference between a UI that
    /// is built and a UI that has been seen working.
    private static var launchSelectedSession: String? {
        launchArgument("-mizarSelectSession")
    }

    /// A computer to open on launch, from the launch arguments.
    ///
    /// `-mizarSelectSession` makes a screen reachable from `simctl launch`; this
    /// makes a *computer* reachable, which is the one entrance a staged run of
    /// the offline mailbox otherwise needs a tap on the host list for.
    private static var launchSelectedHost: String? {
        launchArgument("-mizarSelectHost")
    }

    /// Whether to throw the stored conversations away before anything loads.
    ///
    /// The cache is meant to be long-lived -- being able to see yesterday's
    /// conversation without a network is the point of it -- so it survives
    /// relaunches and, in the simulator, it survives reinstalls of the same
    /// bundle. That makes a UI test lie: measure a screen against a fixture and
    /// the screen may be showing a fixture from a week ago, merged with the new
    /// one, which is exactly what "the turn has 5 steps and is still running"
    /// turned out to be.
    ///
    /// A test that asserts on a fixture has to say it wants the fixture and
    /// nothing else.
    private static var launchResetsCache: Bool {
        ProcessInfo.processInfo.arguments.contains("-mizarFreshStart")
    }

    /// Whether to report a LAN link no matter what the live route is.
    ///
    /// Debug-only, and only for UI tests: the fixture is reached over loopback,
    /// which the real rule excludes, so without this flag the LAN-unlocked UI
    /// could not be driven by a test. The flag is read where the rule lives
    /// (``isLocalCommunication``) so no other code branches on it.
    private static var launchForcesLocalNetwork: Bool {
        ProcessInfo.processInfo.arguments.contains("-mizarLocalNetwork")
    }

    /// Read a `-flag value` pair from the launch arguments.
    /// - Parameter flag: the flag to look for.
    /// - Returns: the value, or `nil` when the flag is absent.
    private static func launchArgument(_ flag: String) -> String? {
        launchArguments(flag).first
    }

    /// Read every `-flag value` pair for one flag, in the order passed.
    ///
    /// - Parameter flag: the flag to look for.
    /// - Returns: the values, empty when the flag is absent.
    private static func launchArguments(_ flag: String) -> [String] {
        let arguments = ProcessInfo.processInfo.arguments
        var values: [String] = []
        for (index, argument) in arguments.enumerated() where argument == flag {
            let value = arguments.index(after: index)
            if value < arguments.endIndex { values.append(arguments[value]) }
        }
        return values
    }

    /// Tell the running poll whether the app is on screen.
    ///
    /// Called from the root view's `scenePhase` change. Leaving the screen stops
    /// the poll rather than letting it sleep: iOS suspends the process anyway,
    /// and a task that is merely asleep when the process is frozen resumes with
    /// a stale tick. Coming back starts it again, from what the last read said;
    /// if that is out of date, the tick ten seconds later is the read that
    /// corrects it.
    ///
    /// - Parameter active: whether the app is `.active`.
    func setAppActive(_ active: Bool) {
        guard active != appIsActive else { return }
        appIsActive = active
        updateMultiHostLiveActivityPoll()
        updateRunningPoll()
        updateLanWatch()
        if active {
            linkWatchdogCoordinator.start(using: linkWatchdogOperations)
        } else {
            linkWatchdogCoordinator.stop()
        }
        // A prompt held while the app was in the background is due the moment
        // the operator is back: the turn may have ended ten minutes ago and the
        // list the app came back with is the one that says so.
        if active { deliverHeldPromptsIfDue() }
        // A banner is only useful while somebody can see it, and the relay
        // broadcasts to whoever is connected. Closing the socket in the
        // background is also what keeps iOS from treating us as an app that
        // holds a socket for no reason.
        syncAnnouncements()
    }

    /// Ask the settings sheet to open on one page.
    ///
    /// Used by the banner's button and by anything else that knows the operator
    /// belongs somewhere specific. The sidebar is the owner of the sheet; this
    /// is only the request.
    ///
    /// - Parameter topic: the shelf to push.
    func openSettings(_ topic: SettingsTopic?) {
        settingsRequest = SettingsRequest(topic: topic)
    }

    /// Mark the request as handled, so the sheet does not reopen for it.
    func consumeSettingsRequest() {
        settingsRequest = nil
    }

    /// Start or stop the announcement socket to match the account and the app.
    func syncAnnouncements() {
        #if DEBUG
        // A UI test whose account server is a local mock must not reach the
        // real banner socket with a fixture token: it would either be refused
        // (noise in production logs) or, worse, deliver a real banner over the
        // screen the test is reading. The suite that wants banners passes
        // `-mizarAnnouncementURL` and gets a mock socket.
        if AnnouncementCenter.overrideURL == nil,
           ProcessInfo.processInfo.arguments.contains("-mizarAccountURL") {
            return
        }
        #endif
        // Announcements are the official relay's socket, authenticated with the
        // account session. A self-hosted server has no account and this phone
        // must not open one.
        if isSelfHosted {
            announcements.update(token: nil, active: false)
            return
        }
        announcements.update(token: account.token, active: appIsActive && account.isLoggedIn)
    }

    /// Tell the running poll what the open conversation is drawing.
    ///
    /// Called by the conversation screen whenever it puts turns on screen --
    /// from the cache before the network is asked, and from the page afterwards
    /// -- because the screen is the only place that knows what "the open
    /// conversation" is. Only the session on screen counts: a running turn in a
    /// conversation nobody is looking at is not the answer the list failed to
    /// give.
    ///
    /// The value is replaced, not latched on. A page whose running turn has
    /// ended is the evidence that the turn stopped, and with the list also
    /// saying nothing is running that is what lets the poll stand down. A failed
    /// or cancelled read never reaches here, which is deliberate: it is not
    /// evidence about the turn.
    ///
    /// - Parameters:
    ///   - turns: the turns the conversation screen is drawing.
    ///   - sessionId: the session they belong to.
    func noteConversationTurns(_ turns: [ConversationTurn], for sessionId: String) {
        guard sessionId == selectedSessionId else { return }
        let running = turns.contains(where: \.isRunning)
        guard running != openConversationTurnIsRunning else { return }
        openConversationTurnIsRunning = running
        updateRunningPoll()
    }

    /// Mark a session as running because the host accepted a prompt for it.
    ///
    /// The session list is not re-read after a send -- the conversation is -- so
    /// the list can keep saying the session is stopped for as long as nothing
    /// else asks. An accepted `session.prompt` (or an answer that continues the
    /// turn) is direct evidence that a turn is executing; the row is marked
    /// locally so the poll's existing start condition sees it at once, and the
    /// poll's own list read replaces it with the host's answer at the first
    /// tick. That is the cheapest correct thing: no extra request, no race with
    /// the host recording the turn, and nothing that can stay wrong beyond one
    /// interval.
    ///
    /// - Parameter sessionId: the session the prompt was accepted for.
    private func notePromptAccepted(for sessionId: String) {
        let marked = RunningPoll.markingSessionRunning(in: hostSessions, sessionId: sessionId)
        guard marked != hostSessions else { return }
        replaceHostSessions(marked)
    }

    /// Start or stop the running poll from what the last list and page said.
    ///
    /// The one place the decision is made, called from `sessions`'s observer --
    /// so every assignment of the list, from every read, is enough -- and from
    /// the app's active flag, a prompt being accepted, and the conversation
    /// screen reporting its turns. The state machine answers `.none` when the
    /// task is already in the right state, which is what keeps a manual refresh
    /// from restarting the tick clock.
    private func updateRunningPoll() {
        runningPollCoordinator.observe(
            anySessionRunning: RunningPoll.anySessionRunning(in: sessions),
            conversationTurnIsRunning: openConversationTurnIsRunning,
            appIsActive: appIsActive,
            using: runningPollOperations,
        )
    }

    private var runningPollOperations: RunningPollCoordinator.Operations {
        RunningPollCoordinator.Operations(
            interval: { [weak self] in self?.runningPollInterval ?? RunningPoll.interval },
            isAppActive: { [weak self] in self?.appIsActive ?? false },
            connectionMissing: { [weak self] in self?.connection == nil },
            reconnect: { [weak self] in
                guard let self else { return false }
                return await self.reconnect()
            },
            readSessionList: { [weak self] in
                guard let self else { return .ignored }
                return await self.refreshRunningSessionList()
            },
            log: { [weak self] message in self?.log.add(.sync, message) },
        )
    }

    private var linkWatchdogOperations: LinkWatchdogCoordinator.Operations {
        LinkWatchdogCoordinator.Operations(
            isAppActive: { [weak self] in self?.appIsActive ?? false },
            isReconnecting: { [weak self] in self?.reconnecting ?? false },
            currentConnection: { [weak self] in self?.connection },
            isLocalRoute: { [weak self] in self?.activeEndpoint?.isLocalNetwork == true },
            ping: { connection, timeout in
                await connection.watchdogPing(within: timeout)
            },
            dropDisconnectedSocket: { [weak self] connection in
                guard let self else { return }
                await connection.watchdogDisconnect()
                await self.noteSocketClosed(connection)
            },
            log: { [weak self] message in self?.log.add(.connection, message) },
        )
    }

    /// Read and commit one session directory from a live socket.
    ///
    /// The forward path negotiates `session.catalog`. A known
    /// `NOT_IMPLEMENTED`, including the on-device kernel's answer, pins the
    /// legacy fallback for this exact scope and connection. Every answer still
    /// passes through the checked directory commit below, so
    /// foreground refresh, reconnect, push, foreground return and the running
    /// poll share ordering, authorization and persistence rules.
    private func refreshSessionCatalog(
        on connection: MizarConnection,
        includeLegacyWorkspaces: Bool,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async throws -> SessionCatalogApplyOutcome {
        guard let request = beginSessionCatalogRequest(),
              historyValidity?() ?? true
        else { return .ignored }

        if !sessionCatalogLegacyScopes.contains(request.scope) {
            do {
                let payload: JSONValue
                if let cursor = request.baselineCursor {
                    payload = .object(["cursor": .string(cursor)])
                } else {
                    payload = .object([:])
                }
                let response = try await loggedCall(
                    "session.catalog",
                    payload: payload,
                    on: connection,
                    as: SessionCatalogResult.self,
                )
                guard historyValidity?() ?? true else { return .ignored }
                guard !response.complete || response.reset || request.baselineCursor != nil else {
                    log.add(
                        .sync,
                        "catalog: complete delta without its request baseline cursor was ignored",
                    )
                    return .ignored
                }
                let committed = await commitSessionDirectory(
                    for: request,
                    allowCursorAdvance: response.complete,
                ) { baseline in
                    var proposed = SessionDirectory.applyingCatalog(
                        response,
                        to: baseline,
                        agentId: request.scope.engine,
                    )
                    if !response.complete {
                        // An incomplete page may merge the rows it did send,
                        // but it cannot prove removals or advance beyond the
                        // unknown gap.
                        proposed.catalogCursor = baseline.catalogCursor
                    }
                    return proposed
                }
                return committed ? .applied(complete: response.complete) : .ignored
            } catch let error as MizarError where error.known == .notImplemented {
                guard request.scope == sessionCatalogScope else { return .ignored }
                sessionCatalogLegacyScopes.insert(request.scope)
                log.add(.sync, "catalog: session.catalog.v1 unavailable; using legacy merge for this connection")
            }
        }

        let result = try await loggedCall(
            "session.list",
            on: connection,
            as: SessionListResult.self,
        )
        guard historyValidity?() ?? true,
              request.scope == sessionCatalogScope else { return .ignored }
        var workspaceResult: WorkspaceListResult?
        if includeLegacyWorkspaces {
            // Workspace is optional after the session list. A failure leaves the
            // last complete registry, while a complete answer keeps the old
            // membership when an older host omits `sessionIds`.
            workspaceResult = try? await loggedCall(
                "workspace.list",
                on: connection,
                as: WorkspaceListResult.self,
            )
            guard historyValidity?() ?? true,
                  request.scope == sessionCatalogScope else { return .ignored }
        }
        let committed = await commitSessionDirectory(
            for: request,
            allowCursorAdvance: false,
        ) { baseline in
            var proposed = SessionDirectory.applyingLegacyList(
                result.items,
                to: baseline,
                agentId: request.scope.engine,
            )
            if let workspaceResult, workspaceResult.complete {
                proposed.workspaces = mergingLegacyWorkspaceMembership(
                    workspaceResult.items,
                    into: proposed.workspaces,
                    listedSessionIds: Set(result.items.map(\.sessionId)),
                    retainedSessionIds: Set(proposed.sessions.map(\.sessionId)),
                )
            }
            return proposed
        }
        return committed ? .applied(complete: true) : .ignored
    }

    /// Claim a request before its first suspension. The cursor is part of the
    /// request so a delta can only land on the directory it was computed from.
    private func beginSessionCatalogRequest() -> SessionCatalogRequest? {
        guard let scope = sessionCatalogScope else { return nil }
        nextSessionCatalogSequence &+= 1
        return SessionCatalogRequest(
            scope: scope,
            sequence: nextSessionCatalogSequence,
            baselineCursor: sessionCatalogCursor,
        )
    }

    /// Run one main-actor directory mutation and checked write while holding
    /// the cross-await store lease.
    private func withSessionDirectoryWrite<T>(
        _ operation: @MainActor () async -> T,
    ) async -> T {
        await sessionDirectoryWriteGate.acquire()
        let result = await operation()
        await sessionDirectoryWriteGate.release()
        return result
    }

    /// Publish and persist one directory transaction.
    private func commitSessionDirectory(
        for request: SessionCatalogRequest,
        allowCursorAdvance: Bool,
        transform: @MainActor (SessionIndex) -> SessionIndex,
    ) async -> Bool {
        let committed = await withSessionDirectoryWrite { () -> Bool in
            guard request.scope == sessionCatalogScope,
                  request.sequence > (appliedSessionCatalogSequence[request.scope] ?? 0),
                  request.baselineCursor == sessionCatalogCursor,
                  let indexes = sessionIndexStore(for: request.scope.hostId)
            else {
                log.add(.cache, "catalog: answer dropped before commit; its scope or cursor baseline changed")
                return false
            }

            let baseline = currentSessionIndex(hostId: request.scope.hostId)
            var next = transform(baseline)
            next.hostId = request.scope.hostId
            if !allowCursorAdvance {
                next.catalogCursor = request.baselineCursor
            }
            switch await indexes.saveChecked(next) {
            case .persisted, .unchanged:
                break
            case .failed, .unverified:
                log.add(.cache, "catalog: checked write did not persist; rows, removals and cursor stay uncommitted")
                return false
            }
            guard request.scope == sessionCatalogScope,
                  request.baselineCursor == sessionCatalogCursor
            else { return false }
            adoptSessionDirectory(next)
            appliedSessionCatalogSequence[request.scope] = request.sequence
            // The catalog is the only thing that can hand this phone a trusted
            // content revision; schedule the body re-stage from exactly what
            // was just adopted, in exactly this directory identity.
            scheduleContentRevisionSyncs(
                directory: request.scope.directory,
                activeRows: hostSessions,
            )
            return true
        }
        guard committed else { return false }

        guard request.scope == sessionCatalogScope else { return false }
        guard !stashOverlayEntries.isEmpty else { return true }
        let hostId = request.scope.hostId
        let known = Set(hostSessions.map(\.sessionId))
        guard stashOverlayEntries.contains(where: { known.contains($0.sessionId) }) else {
            return true
        }
        _ = await stashOverlay.prune(
            hostId: hostId,
            scopeKey: request.scope.directory.stashOverlayScopeKey,
            knownSessionIds: known,
        )
        let pruned = await confirmedStashOverlay(
            hostId: hostId,
            identity: request.scope.directory,
        )
        guard request.scope == sessionCatalogScope else { return false }
        stashOverlayEntries = pruned
        publishMergedSessions()
        return true
    }

    /// Complete legacy workspace answers are authoritative, with one narrow
    /// exception: an old `session.list` can be short or empty, so a workspace's
    /// empty membership cannot prove that every retained, previously known
    /// member disappeared. Preserve only those old IDs that were absent from
    /// this session list, remain in the merged active directory, and were not
    /// explicitly assigned to another fresh workspace. A workspace absent from
    /// the complete list is still a real deletion and is not restored.
    private func mergingLegacyWorkspaceMembership(
        _ fresh: [WorkspaceRow],
        into current: [WorkspaceRow]?,
        listedSessionIds: Set<String>,
        retainedSessionIds: Set<String>,
    ) -> [WorkspaceRow] {
        var previous: [String: WorkspaceRow] = [:]
        for workspace in current ?? [] {
            previous[workspace.workspaceId] = workspace
        }
        var assignedByFresh: [String: Set<String>] = [:]
        for workspace in fresh {
            for sessionId in workspace.sessionIds ?? [] {
                assignedByFresh[sessionId, default: []].insert(workspace.workspaceId)
            }
        }
        return fresh.map { row in
            guard let oldMembership = previous[row.workspaceId]?.sessionIds else {
                return row
            }
            let sessionIds: [String]
            if let explicit = row.sessionIds {
                if explicit.isEmpty {
                    sessionIds = oldMembership.filter { sessionId in
                        !listedSessionIds.contains(sessionId)
                            && retainedSessionIds.contains(sessionId)
                            && assignedByFresh[sessionId]?.contains(where: {
                                $0 != row.workspaceId
                            }) != true
                    }
                } else {
                    sessionIds = explicit
                }
            } else {
                sessionIds = oldMembership.filter { sessionId in
                    assignedByFresh[sessionId]?.contains(where: {
                        $0 != row.workspaceId
                    }) != true
                }
            }
            return WorkspaceRow(
                workspaceId: row.workspaceId,
                path: row.path,
                title: row.title,
                sessionIds: sessionIds,
                engine: row.engine,
            )
        }
    }

    /// One read of the world the poll exists for: the session list.
    ///
    /// Deliberately not ``refreshSessions(reconnectingIfNeeded:)``. That is the
    /// foreground refresh: it re-reads the workspace registry, writes the stored
    /// index, and its call reconnects a socket that failed. On a ten-second
    /// clock, each of those turns a computer that is asleep into work nobody
    /// asked for. A tick is one `session.catalog` on the connection already
    /// open (or the once-per-scope `session.list` fallback), with no reconnect
    /// and no retry of its own. The checked store elides an unchanged tick, so
    /// an idle poll costs no index write. A failure stays in the request log,
    /// the screen keeps what it had, and the next tick is the retry.
    ///
    /// What it must do is the half of the answer the screen and the island read:
    /// the list, and the Live Activity decision made from it -- the same
    /// controller call the foreground refresh makes, because a finished turn
    /// should end the activity through one path, not two.
    ///
    /// The poll's one directory read: what is running, as the host answers now.
    ///
    /// Silent on failure by design. A failed tick is not a new problem for the
    /// operator -- the banner over the list already carries the last failure
    /// they can act on -- and a poll that flashed an error every ten seconds
    /// while the computer slept would be the app complaining about its own timer.
    private func refreshRunningSessionList() async -> RunningPollCoordinator.ReadOutcome {
        guard let connection else {
            return .ignored
        }
        do {
            let outcome = try await refreshSessionCatalog(
                on: connection,
                includeLegacyWorkspaces: false,
            )
            guard case .applied = outcome else { return .ignored }
            // Read after the list, with the clock at the same instant: which
            // sessions are running is half of what the activity shows, and this
            // is the read that knows. It is the controller's existing entry
            // point, not a second decision path.
            await refreshLiveActivity()
            return .answered
        } catch {
            // Cancellation is this poll being stopped, not a failure: the app
            // was backgrounded, or another read found nothing running. Leave the
            // screen alone and let the loop end.
            if Task.isCancelled { return .ignored }
            // Only failures a fresh socket could fix count towards a reconnect.
            // An answer the host chose to send would be the same answer over a
            // new socket, and rebuilding the connection for it is real seconds
            // on a phone spent on nothing.
            //
            // No banner either way: the failure is already in the request log by
            // `loggedCall`, which is where "did the poll keep asking" is asked.
            if Self.isAboutTheConnection(error) {
                return .connectionFailure
            }
            return .ignored
        }
    }

    /// React to what the host pushes, and fall back to asking occasionally.
    private func startInteractionPoll(skipFirstCatalogRead: Bool = false) async {
        await startEventListening()
        interactionPoll?.cancel()
        interactionPoll = Task { [weak self] in
            var skipCatalogRead = skipFirstCatalogRead
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshInteractions()
                // A notification lost by the host must not leave a newly
                // started desktop session invisible until the next app launch.
                // This is the slow safety net; the host's session.changed
                // event is the fast path.
                if self.appIsActive, !skipCatalogRead {
                    _ = await self.refreshRunningSessionList()
                }
                skipCatalogRead = false
                try? await Task.sleep(for: Self.interactionPollSeconds)
            }
        }
    }

    /// Register the connection's event stream before any snapshot is requested.
    ///
    /// `events()` establishes the subscription before returning its stream. The
    /// await is the barrier that prevents a host.info snapshot from starting in
    /// the window where status events have no consumer.
    private func startEventListening() async {
        guard let opened = connection,
              let tag = currentTag else {
            return
        }
        if eventListenerConnection === opened, eventListener != nil { return }
        // A second entry while the first is registering must not create a
        // duplicate subscription. Its caller was reached from the same
        // connection path, and the first call completes installation.
        if eventListenerStartingFor === opened { return }

        eventListenerStartingFor = opened
        eventListener?.cancel()
        eventListener = nil
        eventListenerConnection = nil
        let stream = await opened.events()
        guard eventListenerStartingFor === opened else { return }
        eventListenerStartingFor = nil
        guard connection === opened, tag == currentTag else { return }

        eventListenerConnection = opened
        eventListener = Task { [weak self] in
            for await frame in stream {
                guard let self,
                      self.connection === opened,
                      self.currentTag == tag else {
                    return
                }
                guard case .event(let name, let data) = frame else { continue }
                self.noteHostEvent(name)
                if name == "relay.changed" {
                    await self.applyRelayChanged(data)
                    continue
                }
                if name == "session.changed" {
                    await self.handleSessionChanged(data)
                    continue
                }
                if name == "engine_status" {
                    self.applyEngineStatus(data, from: opened, tag: tag)
                    continue
                }
                if name == "narrative.update" || name == "narrative.answer" {
                    if let event = NarrativeReducer.decode(name: name, data: data) {
                        self.absorbNarrative(event)
                    }
                    continue
                }
                // Any other event name is for a future build; ignoring it is not
                // the same as failing on it.
                guard Self.interactionEvents.contains(name) else { continue }
                await self.refreshInteractions()
            }
            // A stream ends when the socket does. Clearing the reference here is
            // what lets the next read take the reconnect path instead of asking
            // a dead transport for an answer.
            guard !Task.isCancelled,
                  let self,
                  self.connection === opened else {
                return
            }
            await self.noteSocketClosed(opened)
        }
        linkWatchdogCoordinator.start(using: linkWatchdogOperations)
    }

    /// Note that the socket behind the current connection has gone.
    ///
    /// The event stream is the one signal a dead socket gives without a request
    /// being made: its loop finishes when the read loop tears the transport down.
    /// Before this, the model kept the dead object, and every later read was
    /// answered by it with `SOCKET_CLOSED` -- an error that asked for no
    /// reconnect, so the phone sat saying "the socket is not open" until the app
    /// was relaunched. Clearing the reference makes the next read open a new
    /// socket, which is the recovery every refresh path already has.
    ///
    /// - Parameter closed: the connection whose event stream ended.
    private func noteSocketClosed(_ closed: any LinkWatchdogCoordinator.Connection) async {
        // A reconnect may already have replaced it; only the socket that is
        // still the model's is this method's to forget.
        guard clearConnection(ifMatching: closed) else { return }
        scheduleLiveActivityDisconnectSweep()
        log.add(.connection, "the socket closed; the next read reconnects")
        let recoveryIdentity = currentReconnectIdentity

        // The one close the operator must see rather than infer: the relay
        // refuses more bytes once the day's allowance is gone, and closes this
        // socket with that sentence as the reason.
        if let reason = await closed.watchdogCloseReason(),
           reason.contains("traffic allowance spent") {
            log.add(.connection, "the relay closed the socket: the daily traffic allowance is spent")
            trafficNotice = true
        }
        guard currentReconnectIdentity == recoveryIdentity else { return }

        // A socket that dies cannot be left to the next read: if the request
        // that fails is a 60 s one, the screen says "connecting" for a minute
        // before anything retries. The relay goes first when the local network
        // was the route that died -- that is the one route which does not share
        // the network that broke -- and the LAN is asked again only *after* a
        // working socket exists. The old order asked the dead LAN first, spent
        // its probe timeout, and on a hotspot that had changed address never
        // reached the relay at all.
        guard appIsActive, !reconnecting else { return }
        let wasLocal = activeEndpoint?.isLocalNetwork == true
        log.add(.connection, wasLocal
            ? "the local link closed; failing over to the relay"
            : "the socket closed; reconnecting")
        Task { [weak self] in
            guard let self, let recoveryIdentity else { return }
            // One dial is not always enough on a phone that changed networks:
            // the first attempt can land while the radio is still selecting the
            // new interface, and the old build then sat on "offline" until the
            // operator pressed a button. Back off and try again while the app
            // is on screen; the fourth failure is the honest one and leaves the
            // failure card up.
            for attempt in 0..<4 {
                guard self.currentReconnectIdentity == recoveryIdentity else { return }
                let reconnected = await self.reconnect(preferringRelay: wasLocal)
                guard self.currentReconnectIdentity == recoveryIdentity else { return }
                if reconnected {
                    await self.refreshSessions(reconnectingIfNeeded: false)
                    guard self.currentReconnectIdentity == recoveryIdentity else { return }
                    await self.refreshInteractions()
                    guard self.currentReconnectIdentity == recoveryIdentity else { return }
                    // The relay is up, so asking the LAN cannot delay recovery.
                    // A Wi-Fi blip that came back gets its direct route; a
                    // genuinely lost one stays on the relay without another
                    // dead probe first.
                    if wasLocal, await self.scanForLocalNetwork() {
                        guard self.currentReconnectIdentity == recoveryIdentity else { return }
                        await self.refreshSessions(reconnectingIfNeeded: false)
                        guard self.currentReconnectIdentity == recoveryIdentity else { return }
                        await self.refreshInteractions()
                    }
                    return
                }
                guard self.appIsActive,
                      attempt < 3,
                      self.currentReconnectIdentity == recoveryIdentity
                else { return }
                try? await Task.sleep(for: .seconds(1 << attempt))
                guard self.currentReconnectIdentity == recoveryIdentity else { return }
            }
        }
    }

    /// Write down that the host pushed something.
    ///
    /// Every event, not only the four that move the pending set: "the host said
    /// nothing at all" and "the host said something this build ignored" look
    /// identical from the screen, and they have completely different answers.
    ///
    /// - Parameter name: the event name.
    /// Refresh the catalog after the host says a session appeared or changed.
    ///
    /// Coalesced: a desktop turn emits several summary updates, and each one is
    /// not worth a session.list/workspace.list pair. A short delay makes the
    /// burst one read while keeping a newly started session visibly immediate.
    ///
    /// The open conversation does not wait for that delay. `data` carries
    /// `sessionId` and `running`; the version for that session moves before
    /// the catalog read, and an event that lands during the cooldown is kept
    /// and run once the cooldown ends.
    func handleSessionChanged(_ data: JSONValue = .object([:])) async {
        noteSessionLiveChange(data)
        guard appIsActive else { return }
        if sessionChangedRefresh != nil {
            sessionChangedPending = true
            return
        }
        sessionChangedPending = false
        let coalesce = sessionChangedCoalesceDelay
        let cooldown = sessionChangedCooldown
        sessionChangedRefresh = Task { [weak self] in
            try? await Task.sleep(for: coalesce)
            guard !Task.isCancelled, let self, self.appIsActive else {
                self?.sessionChangedRefresh = nil
                return
            }
            self.sessionChangedRefreshCount += 1
            await self.refreshSessions(reconnectingIfNeeded: false)
            // The host emits one summary event per session when its catalog is
            // refreshed, which can be hundreds in a row. Hold the coalescing
            // slot briefly after the read so a new-session event cannot turn
            // that burst into a full session/workspace write every 200 ms.
            try? await Task.sleep(for: cooldown)
            guard !Task.isCancelled else {
                self.sessionChangedRefresh = nil
                return
            }
            let followUp = self.sessionChangedPending && self.appIsActive
            self.sessionChangedRefresh = nil
            if followUp {
                self.sessionChangedPending = false
                await self.handleSessionChanged(.object([:]))
            }
        }
    }

    /// Wait until the coalesced catalog refresh, including one cooldown follow-up, has finished.
    func waitForSessionChangedRefresh() async {
        while let task = sessionChangedRefresh {
            await task.value
        }
    }

    /// Tell the open conversation, and the in-memory row, about one `session.changed`.
    private func noteSessionLiveChange(_ data: JSONValue) {
        let removed = data["removed"]?.boolValue ?? false
        guard let sessionId = data["sessionId"]?.stringValue, !sessionId.isEmpty, !removed else { return }
        bumpSessionLiveRefresh(sessionId)
        guard let running = data["running"]?.boolValue,
              let index = hostSessions.firstIndex(where: { $0.sessionId == sessionId }),
              hostSessions[index].running != running
        else { return }
        var rows = hostSessions
        rows[index] = rows[index].settingRunning(running)
        replaceHostSessions(rows)
    }

    /// Move the live-refresh generation for one session.
    private func bumpSessionLiveRefresh(_ sessionId: String) {
        guard !sessionId.isEmpty else { return }
        var versions = sessionLiveRefreshVersion
        versions[sessionId, default: 0] &+= 1
        sessionLiveRefreshVersion = versions
    }

    private func noteHostEvent(_ name: String) {
        // Scoped to the machine that pushed it. The export's "did the host tell
        // us anything" question is about *this* host, and a list that survived a
        // switch answers it with the previous computer's events.
        guard let tag = currentTag else { return }
        lastHostContactAt = Date()
        refreshHostLiveness()
        var events = recentHostEventState.value(for: tag) ?? []
        events.insert(HostSummary.Event(at: Date(), name: name), at: 0)
        if events.count > Self.recentHostEventLimit {
            events.removeLast(events.count - Self.recentHostEventLimit)
        }
        recentHostEventState.publish(events, for: tag)
        log.add(.host, "event \(name)")
    }

    /// Fold one `engine_status` event into the lamp state for the socket that
    /// delivered it. A stream from a replaced connection owns nothing here.
    private func applyEngineStatus(
        _ data: JSONValue,
        from opened: MizarConnection,
        tag: HostTag,
    ) {
        guard connection === opened,
              currentTag == tag,
              let event = try? data.decoded(as: HostEngineStatusEvent.self) else {
            return
        }
        enginePresenceState.apply(event)
        publishEnginePresence()
    }

    /// Project the reducer's wire-name rows into the four picker engines.
    private func publishEnginePresence() {
        let next = enginePresenceState.engines.reduce(into: [AgentEngine: HostEngine]()) {
            presence, engine in
            guard let target = AgentEngine(rawValue: engine.id) else { return }
            presence[target] = engine
        }
        guard next != enginePresence else { return }
        enginePresence = next
    }

    /// How many host events are kept for the log export.
    private static let recentHostEventLimit = 50

    /// Read the pending approvals and questions.
    ///
    /// A read that fails leaves the last answer alone, and that is not tidiness.
    /// `pending = try? …` wrote `nil` on any failure, and two readers start at
    /// once on this — the poll below and the session screen's own refresh — so a
    /// slower *failure* could land after the other one's success and wipe a card
    /// that was already on screen. Nothing then re-read it for 45 seconds, which
    /// is how an approval or a question went missing for the whole of a UI
    /// test's twenty-second wait while every other figure on the screen was
    /// loaded.
    ///
    /// With nothing on screen there is nothing to lose, so that case gets one
    /// more try rather than a 45-second wait: a card the agent is blocked on is
    /// the most urgent thing the app draws.
    func refreshInteractions() async {
        guard let connection, let tag = currentTag else { return }
        if let read = try? await loggedCall("interactions.pending", on: connection, as: PendingInteractions.self) {
            // Only if this is still the machine the read was started for. The
            // poll outlives a switch -- it is cancelled on one, but a read
            // already in flight is not -- and a card from the previous computer drawn
            // over this one is an approval for a session that is not here.
            guard tag == currentTag else { return }
            pendingState.publish(read, for: tag)
            return
        }
        guard pending == nil else { return }
        try? await Task.sleep(for: .milliseconds(600))
        if let retried = try? await loggedCall("interactions.pending", on: connection, as: PendingInteractions.self) {
            guard tag == currentTag else { return }
            pendingState.publish(retried, for: tag)
        }
    }

    /// Answer an approval.
    ///
    /// - Parameters:
    ///   - approval: the request being answered.
    ///   - outcome: what to do with it.
    func answerApproval(_ approval: PendingApproval, outcome: ApprovalOutcome) async {
        guard let connection else { return }
        let payload = JSONValue.object([
            "requestId": .string(approval.requestId),
            "outcome": .string(outcome.rawValue),
        ])
        let accepted = (try? await loggedCall(
            "approval.answer",
            payload: payload,
            on: connection,
            as: AcceptanceResult.self,
        ))?.accepted ?? false
        // An approval that lets the agent continue is a prompt by another name:
        // the host is about to run a turn for this session, and the app does not
        // re-read the list after answering. Direct evidence, like a send.
        if accepted, let sessionId = approval.sessionId {
            notePromptAccepted(for: sessionId)
        }
        // Re-read rather than removing locally: the host is the authority on
        // what is still outstanding, and a racing device may have answered it.
        await refreshInteractions()
    }

    /// Answer a whole question batch.
    /// - Parameters:
    ///   - question: the batch being answered.
    ///   - answers: one answer per question, in the batch's order.
    func answerQuestion(_ question: PendingQuestion, answers: [QuestionAnswer]) async -> Bool {
        guard let connection, let tag = currentTag else { return false }
        let selectedAtStart = selectedSessionId
        let payload = JSONValue.object(["callId": .string(question.callId)])
        let batch = QuestionAnswerBatch(answers: answers)
        guard let encoded = try? JSONEncoder().encode(batch),
              let value = try? JSONDecoder().decode(JSONValue.self, from: encoded)
        else { return false }
        var merged = payload
        if case .object(var fields) = merged, case .object(let batchFields) = value {
            for (key, fieldValue) in batchFields { fields[key] = fieldValue }
            merged = .object(fields)
        }
        let accepted = (try? await loggedCall(
            "question.answer",
            payload: merged,
            on: connection,
            as: AcceptanceResult.self,
        ))?.accepted ?? false
        guard tag == currentTag else { return false }
        // An answer that continues a turn is a prompt by another name. The
        // list is not re-read after this call, so the accepted answer is the
        // evidence the running poll starts from.
        if accepted, let sessionId = question.sessionId {
            notePromptAccepted(for: sessionId)
        }
        await refreshInteractions()
        return accepted && tag == currentTag && selectedAtStart == selectedSessionId
            && (question.sessionId == nil || question.sessionId == selectedSessionId)
    }

    /// Load the model and permission catalogs, once.
    ///
    /// Once per *machine*: both are read for the host that is connected now and
    /// recorded as that machine's answer, so a switch reads the new machine's
    /// catalogue rather than drawing the old one's models.
    func loadCatalogs() async {
        guard let connection, let tag = currentTag else { return }
        if modelCatalog == nil {
            modelCatalogError = nil
            do {
                let read = try await loggedCall("model.catalog", on: connection, as: ModelCatalog.self)
                guard tag == currentTag else { return }
                modelCatalogError = nil
                modelCatalogState.publish(read, for: tag)
                if let sessionId = selectedSessionId,
                   let scope = sessionSettingsScope(for: sessionId) {
                    await sessionSettings.updateCatalogs(
                        scope: scope,
                        modelCatalog: read,
                    )
                }
            } catch {
                guard tag == currentTag, modelCatalog == nil else { return }
                let detail = Self.describe(error)
                modelCatalogError = detail.isEmpty
                    ? String(localized: "Could not load the model list")
                    : detail
            }
        }
        if permissionCatalog == nil {
            if let read = try? await loggedCall("permissions.catalog", on: connection, as: PermissionCatalog.self) {
                guard tag == currentTag else { return }
                permissionCatalogState.publish(read, for: tag)
                if let sessionId = selectedSessionId,
                   let scope = sessionSettingsScope(for: sessionId) {
                    await sessionSettings.updateCatalogs(
                        scope: scope,
                        permissionCatalog: read,
                    )
                }
            }
        }
        await refreshOpenSessionAuthority()
    }

    /// Read capability declarations from `host.info` and cache them under the
    /// selected session's exact scope.
    ///
    /// The engine row has to be `scope.agent.agentId`. Another engine's
    /// declaration is not evidence for this conversation.
    @discardableResult
    private func loadSessionFeatureCapabilities() async -> Bool {
        guard !isLocalAgentMode,
              let connection,
              let tag = currentTag,
              let sessionId = selectedSessionId,
              let info = try? await loggedCall(
                  "host.info",
                  on: connection,
                  as: HostInfo.self,
              ),
              tag == currentTag,
              selectedSessionId == sessionId else {
            return false
        }
        let scope = sessionSettingsScope(for: sessionId)
        let agentId = scope?.agent.agentId
            ?? engineScope?.rawValue
            ?? host?.engine
            ?? AgentEngine.dsh.rawValue
        if let engines = info.engines, !engines.contains(where: { $0.id == agentId }) {
            return false
        }
        if info.engines == nil, let advertised = info.engine, advertised != agentId {
            return false
        }
        let pluginCapabilities = Set(info.plugin?.capabilities ?? [])
        let hostSettings = pluginCapabilities.contains("session.settings.v1")
        let hostQueue = pluginCapabilities.contains("session.queue.v1")
        let engine = info.engines?.first { $0.id == agentId }
        let settings = RemoteFeatureCapability.resolve(
            hostAdvertises: hostSettings,
            engineSupport: engine?.capabilities?.settings?.supported,
        )
        let queue = RemoteFeatureCapability.resolve(
            hostAdvertises: hostQueue,
            engineSupport: engine?.capabilities?.queue?.supported,
        )
        let capabilities = SessionFeatureCapabilities(settings: settings, queue: queue)
        sessionSettings.adoptLiveCapabilities(capabilities)
        if let scope {
            await sessionSettings.updateCapabilities(scope: scope, capabilities: capabilities)
        }
        return true
    }

    /// Ask the open conversation's computer for its settings revision again.
    ///
    /// Session appearance, pull to refresh and "Check again" all come through
    /// here. A missing socket or an unnamed scope leaves the cached projection
    /// in place.
    func refreshSelectedSessionAuthority() async {
        await refreshOpenSessionAuthority()
        startSessionQueuePump()
    }

    /// Read `session.settings.get` for the open conversation and keep the revision.
    ///
    /// Called when a session is entered, when the socket is restored, and when
    /// catalogs are checked again. It does not wait for the queue to already
    /// hold work. A failed read leaves the cached snapshot and the local
    /// selection in place. There is no older settings method to fall back to.
    private func refreshOpenSessionAuthority() async {
        guard let sessionId = selectedSessionId,
              await loadSessionFeatureCapabilities(),
              let scope = sessionSettingsScope(for: sessionId) else {
            return
        }
        guard sessionSettings.settingsCapability == .supported
            || sessionSettings.settingsCapability == .unknown else {
            return
        }
        guard let connection else { return }
        let rpc = SessionSettingsRPC { method, payload in
            try await connection.request(method, payload: payload)
        }
        _ = await sessionSettings.refreshFromAuthority(
            scope: scope,
            rpc: rpc,
            supportsSettingsV1: true,
        )
    }

    /// Forget the cached catalogues and read them again.
    ///
    /// A provider added in Settings is a new model in the picker, and
    /// ``loadCatalogs`` only asks a machine that has not answered yet. This is
    /// the one caller that has a reason to ask twice.
    func reloadCatalogs() async {
        guard connection != nil else { return }
        modelCatalogState.clear()
        modelCatalogError = nil
        permissionCatalogState.clear()
        await loadCatalogs()
    }

    // MARK: - Skills

    /// Read the computer's skill list, incrementally, and put it on screen.
    ///
    /// The phone sends the ids and fingerprints it already holds; the host
    /// answers only the differences. That makes an ordinary refresh a few bytes
    /// rather than the whole list, and it is why the merge -- not the read -- is
    /// what keeps the palette correct when a directory could not be read.
    ///
    /// The contract, in order:
    /// - the on-device agent has no skill directories: `.localMode`, no request;
    /// - with no socket the cache on screen stays and nothing is shown as an
    ///   error, because a phone in a tunnel has not learned anything new;
    /// - a computer that does not advertise `agent.skills.v1` is not asked at
    ///   all, and is not asked again on this connection;
    /// - a read that fails leaves the cache in place: this is a background
    ///   convenience, never a banner;
    /// - `NOT_IMPLEMENTED` from a host whose capability bit was wrong is the
    ///   second line of defence and lands in the same `.unsupported` branch.
    ///
    /// - Parameter force: bypass the twenty-second throttle. The sidebar's
    ///   refresh button is the caller that means "now".
    func syncAgentSkills(force: Bool = false) async {
        guard !isLocalAgentMode else {
            agentSkillSupport = .localMode
            return
        }
        guard let hostId = host?.hostId else {
            // No pairing and no socket: there is no machine to ask.
            return
        }
        guard let connection, let tag = currentTag else {
            // No socket. What the cache put on screen is still the last thing
            // this computer said, and replacing it with nothing would make an
            // offline palette look like an empty one.
            if agentSkillHostId != hostId { loadCachedAgentSkills(for: hostId) }
            return
        }
        // Another machine's list is not this machine's starting point. This
        // normally already happened when the host was opened; it is repeated
        // here because a path that skipped that load must not merge into the
        // wrong catalog.
        if agentSkillHostId != hostId { loadCachedAgentSkills(for: hostId) }

        // A computer that has said it cannot is not asked again on this
        // connection. A reconnect changes the tag, and gets one more try.
        if agentSkillSupport == .unsupported, agentSkillPluginTag == tag { return }

        let now = Date()
        if !force,
           let last = agentSkillSyncStartedAt,
           now.timeIntervalSince(last) < Self.agentSkillSyncInterval
        {
            return
        }
        agentSkillSyncStartedAt = now

        // The capability, once per connection. Read through the same facade as
        // every other call so the request log has its method and duration; the
        // answer is a plugin report, not a balance, so it is kept here rather
        // than in `syncRelayTier`.
        if agentSkillPluginTag != tag {
            agentSkillPlugin = nil
            agentSkillPluginTag = nil
            do {
                let info = try await loggedCall("host.info", on: connection, as: HostInfo.self)
                // The operator may have switched computers during the round
                // trip; that answer belongs to a socket this app no longer has.
                guard tag == currentTag else { return }
                agentSkillPlugin = info.plugin
                agentSkillPluginTag = tag
            } catch {
                // Leave `.unknown`: a host.info that timed out says nothing
                // about whether the host supports skills, and the next refresh
                // should ask again. Silent by design.
                log.add(.sync, "skills: host.info did not answer, support stays unknown")
                return
            }
        }
        guard agentSkillPlugin?.supportsAgentSkills == true else {
            agentSkillSupport = .unsupported
            log.add(.sync, "skills: this computer does not advertise agent.skills.v1")
            return
        }
        agentSkillSupport = .supported

        // What this phone holds, in the shape the host diffs against. Empty is
        // a legitimate value: a reinstalled phone asks for everything.
        let known = agentSkills.map { skill in
            JSONValue.object([
                "id": .string(skill.id),
                "fingerprint": .string(skill.fingerprint),
            ])
        }
        do {
            let delta = try await loggedCall(
                "skill.catalog",
                payload: .object(["known": .array(known)]),
                on: connection,
                as: AgentSkillDelta.self,
            )
            // Both checks matter: the socket may have been replaced, and the
            // host may have been switched, while the answer was in flight.
            guard tag == currentTag, agentSkillHostId == hostId else { return }
            let held = AgentSkillCatalog(
                hostId: hostId,
                scannedAt: agentSkillsScannedAt.map(Self.skillMilliseconds) ?? 0,
                complete: true,
                skills: agentSkills,
            )
            let (merged, changed) = AgentSkillMerge.merge(held, delta: delta)
            agentSkills = merged.skills
            agentSkillsScannedAt = Self.skillDate(fromMilliseconds: merged.scannedAt)
            agentSkillHostId = merged.hostId
            // An answer whose fingerprints all match is not a reason to rewrite
            // the file; the first answer for a machine is, even when it is empty.
            if changed || !agentSkillsAreStored {
                do {
                    try agentSkillStore.save(merged)
                    agentSkillsAreStored = true
                } catch {
                    // A cache that cannot be written is a cache that does not
                    // exist, not a failure worth showing. The network works.
                    log.add(.cache, "skills: could not write this machine's cache")
                }
            }
            log.add(
                .sync,
                "skills: \(merged.skills.count) held, \(changed ? "changed" : "unchanged")",
            )
        } catch {
            // The old-computer case the capability bit could not catch. It is
            // not a network failure and retrying it on this socket is pointless.
            if let mizar = error as? MizarError, mizar.known == .notImplemented {
                agentSkillSupport = .unsupported
                log.add(.sync, "skills: the computer answered NOT_IMPLEMENTED")
            } else {
                // Timeout, closed socket, bad shape: keep the cache, say
                // nothing on screen, try again on the next trigger.
                log.add(.sync, "skills: catalog read failed, keeping the cache")
            }
        }
    }

    /// Put the stored skills for one machine on screen.
    ///
    /// Synchronous on purpose: the read is a small JSON file and the app is the
    /// main actor, so there is no suspension under which the operator could
    /// switch machines. A read for another machine still starts from an empty
    /// state -- the two caches are never combined.
    ///
    /// - Parameter hostId: the machine being opened, which must already be `host`.
    private func loadCachedAgentSkills(for hostId: String) {
        guard !isLocalAgentMode else { return }
        guard agentSkillHostId != hostId else { return }
        clearAgentSkills()
        agentSkillHostId = hostId
        guard let stored = try? agentSkillStore.load(hostId: hostId) else {
            log.add(.cache, "skills: nothing stored for this machine")
            return
        }
        agentSkills = stored.skills
        agentSkillsScannedAt = Self.skillDate(fromMilliseconds: stored.scannedAt)
        agentSkillsAreStored = true
        log.add(.cache, "skills: read \(stored.skills.count) from this machine's cache")
    }

    /// Drop the in-memory skill state.
    ///
    /// The stored file is deliberately untouched: a cache that is deleted on
    /// every reconnect would be empty exactly when the next launch needs it.
    /// Unpairing deletes the file through ``agentSkillStore``.
    private func clearAgentSkills() {
        agentSkills = []
        agentSkillsScannedAt = nil
        agentSkillSupport = .unknown
        agentSkillHostId = nil
        agentSkillsAreStored = false
        agentSkillPlugin = nil
        agentSkillPluginTag = nil
        agentSkillSyncStartedAt = nil
    }

    /// Forget the half of the skill state that belonged to one socket.
    ///
    /// Called from the one place every connection passes through. The skills
    /// themselves stay: an operator who walks into a lift keeps the list they
    /// can no longer refresh.
    private func forgetAgentSkillConnection() {
        agentSkillPlugin = nil
        agentSkillPluginTag = nil
        agentSkillSyncStartedAt = nil
        if !isLocalAgentMode { agentSkillSupport = .unknown }
    }

    /// The wire's scan time, in milliseconds, as a date for the footer.
    private static func skillDate(fromMilliseconds milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    /// A date as the wire's milliseconds, for the next merge.
    private static func skillMilliseconds(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// Send a prompt to a session.
    ///
    /// - Parameters:
    ///   - text: what to say.
    ///   - sessionId: the session to say it to.
    ///   - mode: how to hand it over when a turn is running: queued for the end
    ///     of it, or fed to it as guidance. See ``PromptMode``.
    /// - Returns: whether the host accepted it.
    @discardableResult
    func sendPrompt(_ text: String, to sessionId: String, mode: PromptMode = .queue) async -> Bool {
        guard !isHistoricalSession(sessionId),
              let connection,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        // A fresh key per submission: the host uses it to make a retry of the
        // same prompt idempotent, and reusing one would make a second, genuinely
        // different prompt look like a duplicate.
        let requestId = UUID().uuidString
        var fields: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "text": .string(text),
            "requestId": .string(requestId),
        ]
        // Only `steer` travels. `queue` is the host's default and an old plugin
        // has never heard of the field; spelling out the default on every send
        // would put every ordinary prompt behind a newer plugin. See
        // ``PromptMode/isExplicitOnTheWire``.
        if mode.isExplicitOnTheWire { fields["mode"] = .string(mode.rawValue) }
        do {
            let result = try await loggedCall(
                "session.prompt",
                payload: .object(fields),
                on: connection,
                as: PromptResult.self,
            )
            // Direct evidence, before any list read: the host has accepted a
            // prompt, so a turn is executing for this session whether or not the
            // list the app holds says so. See ``notePromptAccepted(for:)``.
            if result.accepted { notePromptAccepted(for: sessionId) }
            return result.accepted
        } catch {
            phase = .failed(Self.describe(error, authority: host?.authority))
            return false
        }
    }

    /// Send a prompt that carries attachments.
    ///
    /// The attachments have already been uploaded; what travels here is their
    /// host-issued ids. `text` may be empty — the host accepts a prompt that is
    /// only attachments — but a device talking to an old host plugin is refused
    /// (see ``uploadAttachment``), and the caller shows that as an update
    /// message rather than a send failure.
    ///
    /// - Parameters:
    ///   - text: what to say, possibly empty.
    ///   - attachmentIds: the ids from ``uploadAttachment``; at most 8, of which
    ///     at most 4 are images, as the host enforces.
    ///   - sessionId: the session to send to.
    ///   - mode: how to hand it over when a turn is running. See ``PromptMode``.
    /// - Returns: whether the host accepted it.
    @discardableResult
    func sendPrompt(
        _ text: String,
        attachmentIds: [String],
        to sessionId: String,
        mode: PromptMode = .queue,
    ) async -> Bool {
        guard !attachmentIds.isEmpty else {
            return await sendPrompt(text, to: sessionId, mode: mode)
        }
        guard !isHistoricalSession(sessionId), let connection else { return false }
        guard attachmentIds.count <= 8 else {
            lastError = String(localized: "At most 8 attachments can be sent at once.")
            return false
        }
        let requestId = UUID().uuidString
        var fields: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "requestId": .string(requestId),
            "attachmentIds": .array(attachmentIds.map { .string($0) }),
        ]
        // Omitted rather than empty: the host documents `text` as optional when
        // attachments exist, and an empty string is a different request from no
        // text at all to a host that trims.
        if !text.isEmpty { fields["text"] = .string(text) }
        if mode.isExplicitOnTheWire { fields["mode"] = .string(mode.rawValue) }
        do {
            let result = try await loggedCall(
                "session.prompt",
                payload: .object(fields),
                on: connection,
                as: PromptResult.self,
            )
            if result.accepted { notePromptAccepted(for: sessionId) }
            return result.accepted
        } catch {
            lastError = Self.describe(error)
            return false
        }
    }

    // MARK: - Prompts held for the end of a turn

    /// The prompt this session is holding, if it is holding one.
    /// - Parameter sessionId: the session to ask about.
    /// - Returns: what would be sent when its turn ends.
    func pendingPrompt(for sessionId: String) -> PendingPrompt? {
        pendingPrompts[sessionId]
    }

    /// The delegated children of one session, as the host lists them.
    ///
    /// The drawer's Subagents page and the count on its tab must be the same
    /// census, or the tab can say three while the page lists two. Both read
    /// this, and neither invents a number while the session list is unknown:
    /// an empty list is "not read yet" as much as it is "none", which is the
    /// same answer the turns segment gives for a conversation with no turns.
    ///
    /// - Parameter sessionId: the parent conversation, or `nil` when none is open.
    /// - Returns: the child rows, in the host's own order.
    func subagents(of sessionId: String?) -> [SessionRow] {
        guard let sessionId else { return [] }
        return sessions.filter { $0.isSubagent(of: sessionId) }
    }

    /// Keep a prompt back until the turn the session is running ends.
    ///
    /// Called by the composer for a text-only send while a turn is running and
    /// guided send is off. Nothing goes on the socket: the prompt is the phone's
    /// until ``deliverHeldPromptsIfDue()`` or the operator decides otherwise, and
    /// that is the whole difference from the host's queue.
    ///
    /// A second send while one is held is added to the same prompt rather than
    /// replacing it or stacking a second bar: one bar means one hand-over, and
    /// dropping the first would lose words the operator already committed to.
    ///
    /// - Parameters:
    ///   - text: what to say.
    ///   - sessionId: the session that is running.
    /// - Returns: whether it was held. An empty prompt is not.
    @discardableResult
    func holdPrompt(_ text: String, for sessionId: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isHistoricalSession(sessionId) else { return false }
        if var held = pendingPrompts[sessionId] {
            held.append(trimmed)
            pendingPrompts[sessionId] = held
            log.add(.sync, "held another prompt for \(sessionId) until its turn ends")
        } else {
            pendingPrompts[sessionId] = PendingPrompt(sessionId: sessionId, text: trimmed)
            log.add(.sync, "held a prompt for \(sessionId) until its turn ends")
        }
        // The turn may already be over as far as the app knows -- a send that
        // raced the host's own ending -- in which case this hands it over now.
        deliverHeldPromptsIfDue()
        return true
    }

    /// Take the held prompt back, for the field.
    /// - Parameter sessionId: the session to take it from.
    /// - Returns: the prompt, or `nil` when there was none.
    @discardableResult
    func takePendingPrompt(for sessionId: String) -> PendingPrompt? {
        guard let held = pendingPrompts.removeValue(forKey: sessionId) else { return nil }
        cancelHeldDelivery(for: sessionId)
        log.add(.sync, "held prompt for \(sessionId) taken back to the field")
        return held
    }

    /// Throw the held prompt away.
    ///
    /// - Parameter sessionId: the session to empty.
    func discardPendingPrompt(for sessionId: String) {
        guard pendingPrompts.removeValue(forKey: sessionId) != nil else { return }
        cancelHeldDelivery(for: sessionId)
        log.add(.sync, "held prompt for \(sessionId) discarded")
    }

    /// Hand the held prompt over now.
    ///
    /// The bar's send button lands here. The prompt leaves the bar before the
    /// request is on the wire, so the bar's exit is answered by the tap rather
    /// than by a round trip; a refusal puts it back, so nothing is lost, and
    /// stops the automatic hand-over from trying on its own -- an operator who
    /// just watched a send fail is the one who gets to decide about a retry.
    ///
    /// - Parameters:
    ///   - sessionId: the session the prompt is held for.
    ///   - mode: `.steer` to feed the running turn as guidance, `.queue` to let
    ///     the host start it.
    /// - Returns: whether the host accepted it.
    @discardableResult
    func sendPendingPrompt(for sessionId: String, as mode: PromptMode) async -> Bool {
        guard !deliveringHeldPrompts.contains(sessionId) else { return false }
        // A retry that is only sleeping is superseded by this tap: the text is
        // the same text, and two hand-overs would be two messages.
        cancelHeldDelivery(for: sessionId)
        let accepted = await deliverHeldPrompt(sessionId: sessionId, as: mode)
        if !accepted { stallHeldDelivery(for: sessionId) }
        return accepted
    }

    /// Note that the conversation screen has drawn a delivered prompt.
    ///
    /// One screen consumes one delivery. Leaving it in place would let a screen
    /// that appears later draw the same message a second time, which is a
    /// duplicate bubble over a conversation that already has the real one.
    ///
    /// - Parameter delivered: the delivery the screen handled.
    func acknowledgeDeliveredPrompt(_ delivered: DeliveredPrompt) {
        guard deliveredPrompts[delivered.sessionId]?.id == delivered.id else { return }
        deliveredPrompts.removeValue(forKey: delivered.sessionId)
    }

    /// Hand over every held prompt whose turn has ended.
    ///
    /// Called from the session list's observer -- the one read that can say a
    /// turn ended while the operator is in another conversation -- and when the
    /// app comes back on screen. The list is the source: a prompt is held only
    /// while its row says running, so a row that stopped is the evidence, and
    /// the conversation page is not consulted (it exists only while a session is
    /// open).
    private func deliverHeldPromptsIfDue() {
        guard !pendingPrompts.isEmpty, phase == .ready, connection != nil else { return }
        for (sessionId, held) in pendingPrompts {
            guard !held.automaticDeliveryStalled else { continue }
            guard heldDeliveries[sessionId] == nil,
                  !deliveringHeldPrompts.contains(sessionId) else { continue }
            guard let row = sessions.first(where: { $0.sessionId == sessionId }), !row.running else { continue }
            startHeldDelivery(for: sessionId)
        }
    }

    /// Start the automatic hand-over for one session.
    /// - Parameter sessionId: the session whose turn has ended.
    private func startHeldDelivery(for sessionId: String) {
        let token = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runHeldDelivery(for: sessionId)
            // Only the delivery that still owns the entry may clear it: a
            // cancelled retry waking up late must not remove its replacement,
            // which would then be doubled by the next read.
            guard self.heldDeliveries[sessionId]?.token == token else { return }
            self.heldDeliveries.removeValue(forKey: sessionId)
        }
        heldDeliveries[sessionId] = HeldDelivery(token: token, task: task)
    }

    /// Try to hand a held prompt over, with a couple of retries.
    /// - Parameter sessionId: the session whose turn has ended.
    private func runHeldDelivery(for sessionId: String) async {
        for attempt in 0..<Self.heldDeliveryAttempts {
            guard !Task.isCancelled else { return }
            guard pendingPrompts[sessionId] != nil else { return }
            // The turn may have started again -- another phone, the computer,
            // or a prompt that went out over the socket just now -- in which
            // case the held one is for the end of *that* turn.
            guard let row = sessions.first(where: { $0.sessionId == sessionId }), !row.running else { return }
            if await deliverHeldPrompt(sessionId: sessionId, as: .queue) { return }
            guard attempt + 1 < Self.heldDeliveryAttempts else { break }
            do {
                try await Task.sleep(for: .seconds(attempt == 0 ? 2 : 4))
            } catch {
                return
            }
        }
        // Out of attempts. The bar keeps the text and its send key; nothing here
        // asks the host again until the operator does.
        stallHeldDelivery(for: sessionId)
        log.add(.sync, "held prompt for \(sessionId) could not be sent automatically; it stays in the bar")
    }

    /// Stop the automatic hand-over for a session without emptying the bar.
    ///
    /// - Parameter sessionId: the session whose held prompt stays put.
    private func stallHeldDelivery(for sessionId: String) {
        guard var held = pendingPrompts[sessionId] else { return }
        held.stallAutomaticDelivery()
        pendingPrompts[sessionId] = held
    }

    /// The one place a held prompt leaves the phone.
    ///
    /// - Parameters:
    ///   - sessionId: the session it belongs to.
    ///   - mode: how the host should take it. See ``PromptMode``.
    /// - Returns: whether the host accepted it.
    private func deliverHeldPrompt(sessionId: String, as mode: PromptMode) async -> Bool {
        guard !deliveringHeldPrompts.contains(sessionId) else { return false }
        guard let held = pendingPrompts.removeValue(forKey: sessionId) else { return false }
        deliveringHeldPrompts.insert(sessionId)
        defer { deliveringHeldPrompts.remove(sessionId) }
        // Which computer this prompt is for. The request is a suspension, and a
        // host switch clears `pendingPrompts` while it is in flight -- without
        // this, a failure would put the old computer's held prompt back under the
        // new one, and a success would draw it there.
        let hostId = host?.hostId
        let accepted = await sendPrompt(held.text, to: sessionId, mode: mode)
        guard host?.hostId == hostId else {
            log.add(.sync, "held prompt for \(sessionId) finished after its computer was left; dropped")
            return accepted
        }
        guard accepted else {
            restore(held, for: sessionId)
            log.add(.sync, "held prompt for \(sessionId) was refused; it stays in the bar")
            return false
        }
        deliveredPrompts[sessionId] = DeliveredPrompt(sessionId: sessionId, text: held.text)
        log.add(.sync, "held prompt for \(sessionId) sent (\(mode.rawValue))")
        return true
    }

    /// Put a refused prompt back in the bar.
    ///
    /// Anything typed while the request was in flight was held after it, and
    /// keeps its order behind it.
    ///
    /// - Parameters:
    ///   - held: the prompt the host refused.
    ///   - sessionId: the session it belongs to.
    private func restore(_ held: PendingPrompt, for sessionId: String) {
        if var existing = pendingPrompts[sessionId] {
            existing.prepend(held.text)
            pendingPrompts[sessionId] = existing
        } else {
            pendingPrompts[sessionId] = held
        }
    }

    /// Stop a sleeping retry for one session.
    /// - Parameter sessionId: the session whose delivery is no longer wanted.
    private func cancelHeldDelivery(for sessionId: String) {
        heldDeliveries.removeValue(forKey: sessionId)?.task.cancel()
    }

    /// Upload one attachment over the socket that is already open.
    ///
    /// Throws the host's own ``MizarError``; `NOT_IMPLEMENTED` is the one the
    /// composer recognises as "this computer's plugin is too old". The request
    /// bodies are deliberately not logged: a chunk is 128 KiB of base64, and a
    /// log an operator exports is not the place for it.
    ///
    /// - Parameters:
    ///   - data: the bytes.
    ///   - kind: image or file.
    ///   - name: the file name.
    ///   - mediaType: the IANA media type.
    ///   - sessionId: the session the attachment belongs to.
    ///   - progress: called with the fraction sent, on an arbitrary executor.
    /// - Returns: the host's record of the stored attachment.
    func uploadAttachment(
        data: Data,
        kind: AttachmentKind,
        name: String,
        mediaType: String,
        sessionId: String,
        progress: (@Sendable (Double) -> Void)? = nil,
    ) async throws -> AttachmentRef {
        guard !isHistoricalSession(sessionId) else {
            throw MizarError(
                code: "SESSION_HISTORICAL",
                message: "a retained session is read-only",
            )
        }
        guard let connection else {
            throw MizarError(
                code: "SOCKET_CLOSED",
                message: "the computer is not connected",
                retryable: true,
            )
        }
        let uploader = AttachmentUploader { method, payload in
            try await connection.request(method, payload: payload)
        }
        let ref = try await uploader.upload(
            sessionId: sessionId,
            kind: kind,
            name: name,
            mediaType: mediaType,
            data: data,
            progress: progress,
        )
        log.add(.request, "uploaded \(name) (\(data.count) bytes) -> \(ref.attachmentId)")
        return ref
    }

    /// Dispatch one bridge call for the preview page.
    ///
    /// Deliberately not the generic `call(_:payload:as:)` above: a preview is a
    /// *sequence* of calls whose progress is the point (one `file.stat`, then a
    /// slice per 256 KiB), and the retry that method performs would restart a
    /// half-read document from the beginning. The caller decides what a failure
    /// means — `PreviewCenter` falls back to its cached copy, or says which half
    /// of the link is down.
    ///
    /// - Parameters:
    ///   - method: `file.stat` or `file.read`.
    ///   - payload: the method's arguments.
    /// - Returns: the `result` of the answer.
    /// - Throws: `MizarError` from the host, one raised here when the preview is
    ///   locked out (``previewUnlocked``), or one when there is no socket at all.
    func previewCall(_ method: String, _ payload: JSONValue?) async throws -> JSONValue? {
        // The second guard, beside the one the page draws: a locked feature
        // never reaches the socket, so no state of the UI can make a paid-only
        // method run. Same shape as the activity feed's refusal.
        guard previewUnlocked else {
            let failure = MizarError(
                code: "PREVIEW_LOCKED",
                message: activeEndpoint?.isDirectPath == true
                    ? "the file preview is not available over a P2P direct link"
                    : "the file preview needs a paid account or a local network link",
                retryable: true,
            )
            logRequest(method, payload: payload, since: .now, error: failure)
            throw failure
        }
        guard let connection else {
            let failure = MizarError(
                code: "NO_CONNECTION",
                message: "not connected to the computer",
                retryable: true,
            )
            logRequest(method, payload: payload, since: .now, error: failure)
            throw failure
        }
        let started = ContinuousClock.now
        do {
            let value = try await connection.request(method, payload: payload)
            logRequest(method, payload: payload, since: started, error: nil)
            return value
        } catch {
            logRequest(method, payload: payload, since: started, error: error)
            throw error
        }
    }

    /// The account's token changed, so the socket's identity headers are stale.
    ///
    /// A relay reads its traffic identity from the WebSocket upgrade request and
    /// strips it before forwarding, so the only way to change it is a new socket.
    /// This is a reconnect, not a disconnect-and-wait: the session list is bigger
    /// than a dropped socket should cost either way, but a phone that has just
    /// signed in should show as signed in on the relay within a round trip.
    private func accountIdentityChanged() {
        // The socket's identity is the session token, so any change is a
        // reconnect; done before the guard below, which is about the host.
        syncAnnouncements()
        guard host != nil else { return }
        accountReconnectTask?.cancel()
        accountReconnectTask = Task { [weak self] in
            guard let self else { return }
            // A sign-in while the app is on the failure screen still counts: the
            // reconnect is what moves it back to ready.
            guard await self.reconnect(patient: false) else { return }
            await self.refreshSessions()
            // The new identity may carry a different plan, and the tunnel's
            // relay should follow it. Done after the reconnect: `relay.set`
            // needs a live socket.
            await self.syncRelayTier()
        }
    }

    /// The reconnect a sign-in or sign-out asked for, kept so a second change
    /// cannot stack two redials on one socket.
    private var accountReconnectTask: Task<Void, Never>?

    // MARK: - Relay tier

    /// A plan change may mean the tunnel belongs on the other relay.
    private func accountPlanChanged() {
        relaySyncTask?.cancel()
        relaySyncTask = Task { [weak self] in
            await self?.syncRelayTier()
        }
    }

    /// Ask the host to put its tunnel on the relay this account's tier pays for.
    ///
    /// The host redials; this side only says which of the two public relays the
    /// phone should be reached through. A host from before `relay.set` answers
    /// `NOT_IMPLEMENTED` and is left alone. The pairing's stored base URL is
    /// updated from the answer so the next reconnect dials the right relay, and
    /// a relayed socket is redialled once the host has had time to move.
    func syncRelayTier(
        validity: (@MainActor () -> Bool)? = nil,
    ) async {
        // A relay tier is a fact about a computer's tunnel. The on-device agent
        // has no tunnel, and asking it would read `host.info` for an answer it
        // does not have.
        guard !isLocalAgentMode else { return }
        guard let connection, phase == .ready, let tag = currentTag else { return }
        // Captured before the round trip: the operator can switch computers
        // while it is in flight, and this answer is only about this socket.
        let engineSnapshot = enginePresenceState.beginSnapshot()
        guard let info = try? await connection.call("host.info", as: HostInfo.self) else { return }
        guard relayTierIsCurrent(tag, validity: validity) else { return }
        // The skills sync needs the same plugin report, and this is already the
        // once-per-connection read of it. Caching it here keeps a refresh from
        // paying a second `host.info`; `syncAgentSkills` still reads one itself
        // when this path is skipped (a self-hosted relay).
        agentSkillPlugin = info.plugin
        agentSkillPluginTag = tag
        // The direct-path line is what a cable-attached test reads when the
        // punched route is planned and never attempted: "nil" here is the whole
        // answer, and it is otherwise invisible from the outside.
        log.add(
            .connection,
            "host.info: netEndpointId \(info.netEndpointId.map { String($0.prefix(8)) + "…" } ?? "nil")",
        )
        // Learned on every ready socket rather than at pairing: the host may
        // have been upgraded, or its engine may have failed to start at pairing
        // time and started since. A pairing that gains an identity gains a route
        // without being re-paired, and one that loses it falls back to the relay
        // because `.p2p` is derived from this field and disappears with it.
        if let endpointId = info.netEndpointId, !endpointId.isEmpty {
            await rememberDirectPathIdentity(endpointId)
            guard relayTierIsCurrent(tag, validity: validity) else { return }
        }
        // The computer list draws these under the machine's name. Learned on
        // every ready socket for the same reason as the direct-path identity:
        // the host may have been upgraded since the pairing, and the value is
        // written into the pairing so an offline computer keeps its labels.
        if let desktop = info.desktop, !desktop.isEmpty {
            await rememberDesktopIdentity(desktop)
            guard relayTierIsCurrent(tag, validity: validity) else { return }
        }
        // Which agents this computer serves, and which one this socket is bound
        // to. Read on every ready socket, like the identity and the desktop
        // label above, because a host upgraded mid-pairing can start serving
        // three agents without the phone being re-paired.
        if let engines = info.engines {
            enginePresenceState.applySnapshot(engines, startedAt: engineSnapshot)
            publishEnginePresence()
            await rememberEngines(engines.map(\.id))
            guard relayTierIsCurrent(tag, validity: validity) else { return }
            if let reportedEngine = info.engine.flatMap(AgentEngine.init(rawValue:)) {
                await adoptEngineScope(reportedEngine)
                guard relayTierIsCurrent(tag, validity: validity) else { return }
            }
        }
        confirmedAgentScope = ConfirmedAgentScope(
            tag: tag,
            reportedEngine: info.engine,
        )
        // A self-hosted relay is where it is because the operator configured
        // it, not because a plan moved. There is no other tier to move to. The
        // engine presence above is still worth reading on this path.
        guard !isSelfHosted else { return }
        guard let relay = info.relay else { return }
        // Developer mode is a dial-time detour, and the host this phone reached
        // through it is on an experimental relay on purpose. Asking that host
        // for the public origin the tier names would carry it -- and the
        // experiment with it -- onto production, and `rememberRelayBaseURL`
        // below would refuse to record where it went. Not asking is the same
        // rule, applied a step earlier.
        guard DeveloperRelay.current() == nil else {
            log.add(.connection, "relay: developer mode on; not asking the host to move")
            return
        }
        let desired = RelayTier.baseURL(paid: account.isPaid)
        if RelayTier.canonicalOrigin(relay.url) == desired {
            // The host is already on the right relay. The phone's stored base
            // URL can still be stale -- a fallback may have landed on the
            // alternate -- so repair that from the host's own answer.
            if let baseURL = relay.baseURL, baseURL != host?.baseURL {
                await rememberRelayBaseURL(baseURL)
                guard relayTierIsCurrent(tag, validity: validity) else { return }
            }
            return
        }
        guard relayTierIsCurrent(tag, validity: validity) else { return }
        do {
            let result = try await connection.call(
                "relay.set",
                payload: .object(["url": .string(desired)]),
                as: RelaySetResult.self,
            )
            guard relayTierIsCurrent(tag, validity: validity) else { return }
            let baseURL = result.baseURL
                ?? host?.baseURL.flatMap { RelayTier.rebased($0, onto: result.url) }
            if let baseURL {
                await rememberRelayBaseURL(baseURL)
                guard relayTierIsCurrent(tag, validity: validity) else { return }
            }
            log.add(.connection, "relay: host moved to \(result.url)")
            guard relayTierIsCurrent(tag, validity: validity) else { return }
            scheduleRelayReconnect(to: baseURL)
        } catch {
            guard relayTierIsCurrent(tag, validity: validity) else { return }
            // An older host answers NOT_IMPLEMENTED: it predates relay tiers and
            // is already where its configuration says, so there is nothing to
            // report. Anything else is a connection failure the next request
            // will surface; this must not take the screen down.
            if let failure = error as? MizarError, failure.known == .notImplemented { return }
            log.add(
                .connection,
                "relay: could not move the host to \(desired) — "
                    + Self.describe(error, authority: desired),
            )
        }
    }

    private func relayTierIsCurrent(
        _ tag: HostTag,
        validity: (@MainActor () -> Bool)?,
    ) -> Bool {
        (validity?() ?? true) && tag == currentTag
    }

    /// Remember which agents this computer said it serves.
    ///
    /// Stored on the pairing so the choice can be offered while the computer is
    /// offline -- and so a tap can ask "which agent?" *before* a socket opens,
    /// which is the only way the merged list never appears at all.
    ///
    /// - Parameter engines: the wire names, in the host's order.
    private func rememberEngines(_ engines: [String]) async {
        guard var current = host else { return }
        guard current.knownEngines != engines else { return }
        current = current.remembering(engines: engines)
        host = current
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == current.credentialStorageIdentity
        }) {
            hosts[index] = current
        }
        try? await credentials.save(current)
        log.add(.connection, "agents: this computer serves \(engines.joined(separator: ", "))")
    }

    /// Take the computer's own word for which agent this connection is bound to.
    ///
    /// The phone's stored choice is an intention; this is what the arriving rows
    /// were actually filtered by, because a token the relay minted is scoped on
    /// the computer's side. A phone whose stored choice and token disagree would
    /// otherwise filter by the wrong one and show an empty list that is not
    /// empty.
    ///
    /// - Parameter engine: the agent the host named, or `nil` for "all agents".
    private func adoptEngineScope(_ engine: AgentEngine?) async {
        let engine = engine ?? host.map(Self.defaultEngine(for:)) ?? .dsh
        guard engine != engineScope else { return }
        sessionDirectoryGeneration &+= 1
        engineScope = engine
        // The old lists were already filtered before this correction arrived.
        // Re-filtering them cannot recover rows discarded under the wrong
        // engine and would carry another agent's rows across the boundary.
        hostSessions = []
        historicalHostSessions = []
        workspaces = nil
        titles = [:]
        sessionCatalogCursor = nil
        sessionDirectoryUpdatedAt = nil
        sessions = []
        hasStoredIndex = false
        sessionsAreKnown = false
        publishMergedSessions()
        guard let selectedHost = host else { return }
        var current = selectedHost
        let wire = engine.rawValue
        if current.engine != wire {
            current = current.opened(on: wire)
            host = current
            if let index = hosts.firstIndex(where: {
                $0.credentialStorageIdentity == current.credentialStorageIdentity
            }) {
                hosts[index] = current
            }
            try? await credentials.save(current)
            log.add(.connection, "agent: this connection is \(engine.title)")
        }
        // The corrected agent selects a different persisted directory. Load
        // that exact directory instead of re-filtering rows already discarded
        // under the earlier answer, then refresh the live catalog for it.
        await loadIndex(for: current.hostId)
        await refreshSessions(reconnectingIfNeeded: false)
    }

    /// The agents this computer offers a choice of.
    ///
    /// Empty when there is nothing to choose. The pairing remembers the answer
    /// from the last connection, so this works while the computer is offline.
    var engineChoices: [AgentEngine] {
        guard !isLocalAgentMode, let host else { return [] }
        return host.engineChoices.compactMap(AgentEngine.init(rawValue:))
    }

    /// The eight destinations the picker draws.
    ///
    /// Deliberately independent of ``engineChoices``: a destination that is not
    /// installed still has a page, and the disabled state belongs on the row,
    /// not on the existence of the choice.
    var agentChoices: [AgentTarget] {
        guard !isLocalAgentMode, host != nil else { return [] }
        return AgentTarget.all
    }

    /// Open this computer as one agent, or as all of them.
    ///
    /// A live connection is redialled, because the choice travels at `hello` and
    /// the host would otherwise keep answering for the agent it was told about
    /// when the socket opened.
    ///
    /// - Parameters:
    ///   - engine: the agent to show, or `nil` for every agent the computer has.
    ///   - hostId: the computer. Defaults to the open one.
    @discardableResult
    func chooseEngine(_ engine: AgentEngine?, for hostId: String? = nil) async -> Bool {
        guard let hostId = hostId ?? host?.hostId else { return false }
        let current = host?.hostId == hostId
            ? host
            : hostsOnCurrentServer.first(where: {
                $0.hostId == hostId
            }) ?? hosts.first(where: { $0.hostId == hostId })
        guard let current else { return false }
        // Tapping the agent that is already on screen is not a reason to drop a
        // working socket. Compared against the effective scope rather than the
        // record, because those differ for a connection the relay scoped -- and
        // only for the computer that is open: choosing for another one is a
        // stored preference, not a comparison with what is on screen.
        if host?.hostId == hostId, engine == engineScope { return true }
        if engine != engineScope { surfaceScope = nil }
        let updated = current.opened(on: engine?.rawValue)
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == current.credentialStorageIdentity
        }) { hosts[index] = updated }
        if host?.hostId == hostId { host = updated }
        try? await credentials.save(updated)
        // Asked for a computer while another is open: storing the choice is the
        // whole of it. Except under the on-device agent, where `host` is nil by
        // design (``enterLocalAgent``), so "not the open computer" cannot be
        // told from "nothing is open" -- and a tap there means leave the local
        // agent and open this computer, which ``open(hostId:)`` already does.
        guard host?.hostId == hostId || isLocalAgentMode else { return true }
        return await open(updated)
    }

    /// The target a computer should open with when its row is tapped.
    ///
    /// The last engine is stored on the pairing, and the surface is stored on
    /// this phone by host id. If either is absent, the first destination the
    /// computer actually serves is used, which is DSH on an account desktop.
    func preferredAgent(for hostId: String) -> AgentTarget {
        let record = host?.hostId == hostId
            ? host
            : hostsOnCurrentServer.first { $0.hostId == hostId }
                ?? hosts.first { $0.hostId == hostId }
        let engine = record?.engine.flatMap(AgentEngine.init(rawValue:))
        let served = record?.engineChoices.compactMap(AgentEngine.init(rawValue:)) ?? []
        let candidates = served.isEmpty
            ? AgentTarget.all
            : AgentTarget.all.filter { served.contains($0.engine) }
        // No remembered engine: the first available destination, not the
        // first engine with a default surface. For a Claude-only computer that
        // is CC GUI, which is the top row the picker would show.
        guard let chosen = engine else {
            return candidates.first ?? AgentTarget(engine: .dsh, surface: nil)
        }
        guard chosen.hasSurfaces else { return AgentTarget(engine: chosen, surface: nil) }
        let surface = Self.storedSurface(for: hostId, engine: chosen) ?? .cli
        return candidates.first { $0.engine == chosen && $0.surface == surface }
            ?? candidates.first { $0.engine == chosen }
            ?? AgentTarget(engine: chosen, surface: surface)
    }

    /// Whether a picker row can be selected.
    ///
    /// The lamp is the persistent bridge, not "a turn is running": DSH while its
    /// plugin is attached, Codex while its app-server is alive, Claude while its
    /// hooks and hook endpoint are in place. A host that predates `engaged`
    /// falls back to the old membership rule so an older computer still has a
    /// picker.
    func isAgentAvailable(_ target: AgentTarget) -> Bool {
        guard isConnected, host != nil else { return false }
        return Self.agentAvailable(
            target,
            presence: enginePresence[target.engine],
            choices: engineChoices,
        )
    }

    /// The picker's availability rule, separated from the model for tests.
    static func agentAvailable(
        _ target: AgentTarget,
        presence: HostEngine?,
        choices: [AgentEngine],
    ) -> Bool {
        if let presence {
            if presence.available == false { return false }
            if presence.configured == false { return false }
            if let engaged = presence.engaged { return engaged }
        }
        return choices.isEmpty || choices.contains(target.engine)
    }

    /// Whether the agent serving this conversation takes attachments.
    ///
    /// `nil` means the host did not say (old build); the composer then keeps
    /// its previous queue-based fallback. DSH is the reason this field exists:
    /// it accepts images through `session.prompt` while deliberately having no
    /// durable queue, so queue support cannot stand in for attachment support.
    func agentSupportsAttachments(for sessionId: String) -> Bool? {
        let agentId = sessionSettingsScope(for: sessionId)?.agent.agentId
            ?? engineScope?.rawValue
            ?? host?.engine
        guard let agentId, let engine = AgentEngine(rawValue: agentId) else {
            return nil
        }
        return enginePresence[engine]?.attachments
    }

    /// Switch to one of the six visible destinations.
    ///
    /// Changing engine redials; changing only GUI/CLI keeps the socket and
    /// refilters the list, because both surfaces are served by the same token.
    func chooseAgent(_ target: AgentTarget, for hostId: String? = nil) async {
        do {
            _ = try await applyAgentChoice(target, for: hostId)
        } catch {
            guard let hostId = hostId ?? host?.hostId else {
                reportAccountFailure(error)
                return
            }
            let wasConnected = isConnected
            _ = await switchAgentOffline(
                to: target,
                hostId: hostId,
                failure: error,
                rewriteCredential: isSelfHosted,
            )
            if wasConnected {
                reportAccountFailure(error)
            } else {
                log.add(
                    .connection,
                    "agent: offline switch to \(target.id): \(error.localizedDescription)",
                )
            }
        }
    }

    /// Start the full-screen Agent switch used by the picker.
    func beginAgentSwitch(_ target: AgentTarget) {
        startAgentSwitch(target, originalTarget: agentTarget, forceReload: false)
    }

    private func startAgentSwitch(
        _ target: AgentTarget,
        originalTarget: AgentTarget?,
        forceReload: Bool,
    ) {
        guard let ticket = agentSwitchCoordinator.begin(target) else { return }
        reconnectInvalidation &+= 1
        agentSwitchOriginalTarget = originalTarget
        agentSwitchOriginalHostId = host?.hostId
        agentSwitchOriginalHost = host
        agentSwitchOriginalPhase = phase
        agentSwitchOriginalWasConnected = isConnected
        agentSwitchForcesReload = forceReload
        agentSwitchTarget = target
        agentSwitchError = nil
        agentSwitchTask = Task { [weak self] in
            // Let the full-screen surface draw before disk and network work
            // starts. Activating the row must feel immediate.
            await Task.yield()
            guard let self, self.agentSwitchCoordinator.isCurrent(ticket) else { return }
            let error = await self.performAgentSwitch(ticket)
            guard self.agentSwitchCoordinator.finish(ticket) else { return }
            self.agentSwitchTask = nil
            if let error {
                self.agentSwitchTarget = ticket.target
                self.agentSwitchError = error
            } else {
                self.agentSwitchTarget = nil
                self.agentSwitchError = nil
                self.clearAgentSwitchOrigin()
            }
        }
    }

    /// Retry the full-screen switch after its error card appears.
    func retryAgentSwitch() {
        guard agentSwitchError != nil, let target = agentSwitchTarget else { return }
        let originalTarget = agentSwitchOriginalTarget
        agentSwitchError = nil
        startAgentSwitch(
            target,
            originalTarget: originalTarget,
            forceReload: true,
        )
    }

    /// Leave the error card without trapping the operator in a failed target.
    func dismissAgentSwitchError() {
        guard agentSwitchError != nil else { return }
        agentSwitchError = nil
        agentSwitchTarget = nil
        clearAgentSwitchOrigin()
    }

    private func performAgentSwitch(
        _ ticket: AgentSwitchCoordinator.Ticket,
    ) async -> String? {
        let originalTarget = agentSwitchOriginalTarget
        let originalHostId = agentSwitchOriginalHostId
        let forceReload = agentSwitchForcesReload
        let isValid: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.agentSwitchCoordinator.isCurrent(ticket)
                && self.host?.hostId == originalHostId
        }
        do {
            let directoryLoaded = try await applyAgentChoice(
                ticket.target,
                for: nil,
                validity: isValid,
                forceReload: forceReload,
            )
            guard isValid() else { return nil }
            guard host?.hostId == originalHostId, agentTarget == ticket.target else {
                throw AgentSwitchFailure(
                    message: String(localized: "The computer did not open the selected agent."),
                )
            }
            guard directoryLoaded, agentSwitchDirectoryIsReady else {
                throw AgentSwitchFailure(
                    message: isConnected
                        ? String(localized: "The computer connected, but its session list did not finish loading.")
                        : String(localized: "No saved session list is available for this agent yet."),
                )
            }
            if originalTarget?.engine != ticket.target.engine, isConnected {
                guard let confirmation = confirmedAgentScope,
                      currentTag.map({ $0 == confirmation.tag }) == true
                else {
                    throw AgentSwitchFailure(
                        message: String(localized: "The computer did not confirm the selected agent. Try again."),
                    )
                }
                guard AgentSwitchPolicy.confirmation(
                    engine: ticket.target.engine,
                    reported: confirmation.reportedEngine,
                ) != .mismatch else {
                    throw AgentSwitchFailure(
                        message: String(localized: "The computer did not confirm the selected agent. Try again."),
                    )
                }
            }
            return nil
        } catch is AgentSwitchSuperseded {
            return nil
        } catch is CancellationError {
            guard agentSwitchCoordinator.isCurrent(ticket) else { return nil }
            await recoverFailedAgentSwitch()
            return String(localized: "The selected agent could not be opened. Try again.")
        } catch {
            guard agentSwitchCoordinator.isCurrent(ticket) else { return nil }
            await recoverFailedAgentSwitch()
            return agentSwitchMessage(error)
        }
    }

    /// Apply a picker choice without owning the full-screen presentation.
    private func applyAgentChoice(
        _ target: AgentTarget,
        for requestedHostId: String?,
        validity: @MainActor () -> Bool = { true },
        forceReload: Bool = false,
    ) async throws -> Bool {
        guard validity() else { throw AgentSwitchSuperseded() }
        let hostId = requestedHostId ?? host?.hostId
        guard let hostId else {
            throw AgentSwitchFailure(
                message: String(localized: "There is no computer to switch."),
            )
        }
        let nextSurface = target.engine.hasSurfaces ? target.surface : nil
        let record = host?.hostId == hostId
            ? host
            : hostsOnCurrentServer.first(where: { $0.hostId == hostId })
                ?? hosts.first(where: { $0.hostId == hostId })
        guard let record else {
            throw AgentSwitchFailure(
                message: String(localized: "That computer is no longer available."),
            )
        }
        let usesAccountRelay = record.baseURL.map {
            AccountClient.isAccountHost($0)
        } == true
        let accountDesktop = account.desktops.first { $0.deviceId == hostId }
        let isAccountHost = AgentSwitchPolicy.isAccountPairing(
            isSelfHosted: isSelfHosted,
            deviceId: record.deviceId,
            hostId: hostId,
            usesAccountRelay: usesAccountRelay,
        )
        let route = AgentSwitchPolicy.route(
            isOpenHost: host?.hostId == hostId,
            isAccountHost: isAccountHost,
            isSelfHosted: isSelfHosted,
            currentEngine: engineScope,
            targetEngine: target.engine,
            targetAvailable: isConnected && enginePresence[target.engine] != nil
                ? isAgentAvailable(target) : nil,
        )

        let returningToAccountEngine = route == .accountReconnect
            && browsingOfflineAgent && record.engine == target.engine.rawValue
        let disconnectedSwitch = !isConnected && !forceReload && !returningToAccountEngine
            && (route == .accountReconnect || route == .storedReconnect)
        if route == .cachedDirectory || disconnectedSwitch {
            let loaded = await switchAgentOffline(
                to: target,
                hostId: hostId,
                rewriteCredential: isSelfHosted,
            )
            guard validity() else { throw AgentSwitchSuperseded() }
            return loaded
        }

        if route == .storedPreference {
            Self.storeSurface(nextSurface, for: hostId)
            guard await chooseEngine(target.engine, for: hostId) else {
                throw AgentSwitchFailure(
                    message: String(localized: "That computer could not be prepared."),
                )
            }
            return true
        }

        if !forceReload, target == agentTarget, agentSwitchDirectoryIsReady {
            return true
        }

        if route == .accountReconnect {
            var desktop = accountDesktop
            if desktop == nil {
                await account.loadDesktops()
                guard validity() else { throw AgentSwitchSuperseded() }
                desktop = account.desktops.first { $0.deviceId == hostId }
            }
            guard let desktop else {
                throw AgentSwitchFailure(
                    message: String(localized: "The account computer list could not be loaded. Try again."),
                )
            }
            let connection = try await account.connect(
                to: desktop,
                engine: target.engine,
            )
            guard validity() else { throw AgentSwitchSuperseded() }
            Self.storeSurface(nextSurface, for: hostId)
            guard let origin = URL(string: RelayTier.paidBaseURL) else {
                throw AgentSwitchFailure(
                    message: String(localized: "The account relay address is invalid."),
                )
            }
            let loaded = await openAccountDesktop(
                desktop,
                using: connection,
                at: origin,
                engine: target.engine,
            )
            guard validity() else { throw AgentSwitchSuperseded() }
            guard loaded else {
                throw AgentSwitchFailure(
                    message: String(localized: "The computer connected, but its session list did not finish loading."),
                )
            }
            return loaded
        }

        Self.storeSurface(nextSurface, for: hostId)
        if route == .storedReconnect {
            browsingOfflineAgent = true
            let opened = await chooseEngine(target.engine, for: hostId)
            guard validity() else { throw AgentSwitchSuperseded() }
            guard opened, agentTarget == target else {
                throw AgentSwitchFailure(
                    message: String(localized: "The computer could not open the selected agent."),
                )
            }
            return opened && agentSwitchDirectoryIsReady
        } else if route == .sameEngineSurface {
            setSurface(nextSurface)
            if forceReload {
                let loaded = await refreshSessions(reconnectingIfNeeded: true)
                guard validity() else { throw AgentSwitchSuperseded() }
                return loaded && agentSwitchDirectoryIsReady
            }
            // Both surfaces are projections of the same complete host list.
            return agentSwitchDirectoryIsReady
        }

        // A forced same-engine retry explicitly re-reads the directory. The
        // normal surface switch above does not spend a request.
        if isConnected {
            return await refreshSessions(reconnectingIfNeeded: false)
        }
        await loadIndex(for: hostId)
        return agentSwitchDirectoryIsReady
    }

    private func recoverFailedAgentSwitch() async {
        guard let originalHost = agentSwitchOriginalHost,
              let originalTarget = agentSwitchOriginalTarget
        else { return }
        let scopeChanged = host != originalHost || agentTarget != originalTarget
        if scopeChanged {
            reconnectInvalidation &+= 1
            disconnectCurrent(preserveSelection: true)
            if let index = hosts.firstIndex(where: {
                $0.credentialStorageIdentity == originalHost.credentialStorageIdentity
            }) {
                hosts[index] = originalHost
            } else {
                hosts.append(originalHost)
            }
            host = originalHost
            engineScope = originalTarget.engine
            setSurface(
                originalTarget.engine.hasSurfaces ? originalTarget.surface : nil,
            )
            Self.storeSurface(surfaceScope, for: originalHost.hostId)
            browsingOfflineAgent = true
            phase = agentSwitchOriginalPhase ?? .ready
            connectionError = nil
            linkFailure = nil
            try? await credentials.save(originalHost)
            await loadIndex(for: originalHost.hostId)
        } else {
            if let originalPhase = agentSwitchOriginalPhase {
                phase = originalPhase
            }
            if !isConnected {
                await loadIndex(for: originalHost.hostId)
            }
        }

        guard agentSwitchOriginalWasConnected, !isConnected else { return }
        await reconnectAfterFailedAgentSwitch(
            to: originalHost,
            target: originalTarget,
        )
    }

    private func reconnectAfterFailedAgentSwitch(
        to originalHost: PairedHost,
        target: AgentTarget,
    ) async {
        var recoveredOnline = false
        let usesAccountRelay = originalHost.baseURL.map {
            AccountClient.isAccountHost($0)
        } == true
        let usesAccount = AgentSwitchPolicy.isAccountPairing(
            isSelfHosted: isSelfHosted,
            deviceId: originalHost.deviceId,
            hostId: originalHost.hostId,
            usesAccountRelay: usesAccountRelay,
        )
        if usesAccount {
            guard host == originalHost,
                  let desktop = account.desktops.first(where: {
                      $0.deviceId == originalHost.hostId
                  })
            else { return }
            do {
                let connection = try await account.connect(
                    to: desktop,
                    engine: target.engine,
                )
                guard host == originalHost,
                      let origin = URL(string: RelayTier.paidBaseURL)
                else { return }
                recoveredOnline = await openAccountDesktop(
                    desktop,
                    using: connection,
                    at: origin,
                    engine: target.engine,
                )
            } catch {
                // One bounded recovery attempt. The restored cached scope
                // remains usable when this fails.
            }
        } else {
            guard host == originalHost else { return }
            recoveredOnline = await open(originalHost)
        }

        guard !recoveredOnline else { return }
        if isConnected {
            reconnectInvalidation &+= 1
            disconnectCurrent(preserveSelection: true)
            host = originalHost
            engineScope = target.engine
            setSurface(target.engine.hasSurfaces ? target.surface : nil)
            Self.storeSurface(surfaceScope, for: originalHost.hostId)
            await loadIndex(for: originalHost.hostId)
        }
        if hasStoredIndex {
            browsingOfflineAgent = true
            phase = .ready
        }
    }

    private func clearAgentSwitchOrigin() {
        agentSwitchOriginalTarget = nil
        agentSwitchOriginalHostId = nil
        agentSwitchOriginalHost = nil
        agentSwitchOriginalPhase = nil
        agentSwitchOriginalWasConnected = false
        agentSwitchForcesReload = false
    }

    private var agentSwitchDirectoryIsReady: Bool {
        if isConnected {
            return phase == .ready && sessionsAreKnown
        }
        guard browsingOfflineAgent, hasStoredIndex else { return false }
        if case .failed = phase {
            return true
        }
        return phase == .ready && !firstLoad
    }

    private func setSurface(_ surface: AgentSurface?) {
        surfaceScope = surface
        publishMergedSessions()
        guard let selectedSessionId,
              !sessions.contains(where: { $0.sessionId == selectedSessionId })
        else { return }
        self.selectedSessionId = nil
    }

    private func agentSwitchMessage(_ error: any Error) -> String {
        if let accountError = error as? AccountError {
            return account.message(for: accountError)
        }
        if let failure = error as? AgentSwitchFailure,
           let message = failure.errorDescription,
           !message.isEmpty {
            return message
        }
        return String(localized: "The selected agent could not be opened. Try again.")
    }

    /// Switch the open computer to another agent without a live socket, loading
    /// whatever cached sessions and confirmed stash overlay exist on this phone.
    @discardableResult
    private func switchAgentOffline(
        to target: AgentTarget,
        hostId: String,
        failure: (any Error)? = nil,
        rewriteCredential: Bool = true,
    ) async -> Bool {
        let selected = host?.hostId == hostId
            ? host
            : hostsOnCurrentServer.first(where: {
                $0.hostId == hostId
            }) ?? hosts.first(where: { $0.hostId == hostId })
        guard let current = selected else { return false }
        let previousPhase = phase
        let previousLinkFailure = linkFailure
        let previousConnectionError = connectionError
        let nextSurface = target.engine.hasSurfaces ? target.surface : nil
        reconnectInvalidation &+= 1
        disconnectCurrent()
        let updated = rewriteCredential
            ? current.opened(on: target.engine.rawValue)
            : current
        if rewriteCredential {
            if let index = hosts.firstIndex(where: {
                $0.credentialStorageIdentity == current.credentialStorageIdentity
            }) { hosts[index] = updated }
            try? await credentials.save(updated)
        }
        host = updated
        engineScope = target.engine
        setSurface(nextSurface)
        Self.storeSurface(nextSurface, for: hostId)
        browsingOfflineAgent = true
        if case .failed = previousPhase {
            linkFailure = previousLinkFailure
            connectionError = previousConnectionError
            phase = previousPhase
        } else if let failure {
            failConnection(failure, authority: updated.authority ?? updated.baseURL)
        }
        await loadIndex(for: hostId)
        guard host?.hostId == hostId, agentTarget == target,
              browsingOfflineAgent, !isConnected else { return false }
        // disconnectCurrent() resets the root to .launching even for a local switch.
        if phase == .launching {
            firstLoad = false
            phase = .ready
        }
        return agentSwitchDirectoryIsReady
    }

    /// The surface this phone last chose for a computer.
    ///
    /// Stored on the phone, not in the pairing record: a surface is a view of
    /// one engine, and the host token only ever carried the engine. A missing
    /// value defaults to CLI for Claude/Codex, because that is where most
    /// existing conversations came from and it makes the picker start on a
    /// real row rather than an invisible "all surfaces".
    private static func defaultEngine(for host: PairedHost) -> AgentEngine {
        host.engineChoices.compactMap(AgentEngine.init(rawValue:)).first ?? .dsh
    }

    private static func storedSurface(for hostId: String?, engine: AgentEngine?) -> AgentSurface? {
        guard let engine, engine.hasSurfaces, let hostId else { return nil }
        if let raw = UserDefaults.standard.string(forKey: "mizar.agent.surface.\(hostId)"),
           let surface = AgentSurface(rawValue: raw) {
            return surface
        }
        return .cli
    }

    private static func storeSurface(_ surface: AgentSurface?, for hostId: String?) {
        guard let hostId else { return }
        let key = "mizar.agent.surface.\(hostId)"
        if let surface {
            UserDefaults.standard.set(surface.rawValue, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }


    /// Persist the identity the host punches under.
    ///
    /// - Parameter endpointId: the host's direct-path identity, from `host.info`.
    private func rememberDirectPathIdentity(_ endpointId: String) async {
        guard let host, host.netEndpointId != endpointId else { return }
        let updated = host.remembering(netEndpointId: endpointId)
        self.host = updated
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == updated.credentialStorageIdentity
        }) { hosts[index] = updated }
        try? await credentials.save(updated)
        log.add(.connection, "direct path: this computer can be punched")
    }

    /// Persist what this computer is, for the computer list.
    ///
    /// - Parameter desktop: the host's answer from `host.info`.
    private func rememberDesktopIdentity(_ desktop: HostDesktop) async {
        guard let host, host.desktop != desktop else { return }
        let updated = host.remembering(desktop: desktop)
        self.host = updated
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == updated.credentialStorageIdentity
        }) { hosts[index] = updated }
        try? await credentials.save(updated)
        log.add(.connection, "desktop: this computer is \(desktop.os) · \(desktop.client)")
    }

    /// Persist the relay base URL the host reported or promised.
    ///
    /// Developer mode is a dial-time detour, not the pairing's home: writing the
    /// lab URL here would leave the phone on it after the hidden switch is off,
    /// which is the one thing this mode promises not to do.
    private func rememberRelayBaseURL(_ baseURL: String) async {
        guard DeveloperRelay.current() == nil else {
            log.add(.connection, "relay: developer mode on; keeping the stored pairing on the online relay")
            return
        }
        guard let host, host.baseURL != baseURL else { return }
        let previous = host
        let moved = previous.moved(toRelay: baseURL)
        self.host = moved
        // Learning the relay address is the same pairing, not a second
        // computer. The storage identity includes the origin, so saving the
        // moved record without removing the direct one draws the host twice.
        if previous.credentialStorageIdentity != moved.credentialStorageIdentity {
            hosts.removeAll {
                $0.credentialStorageIdentity == previous.credentialStorageIdentity
            }
            try? await credentials.remove(previous)
        }
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == moved.credentialStorageIdentity
        }) {
            hosts[index] = moved
        } else {
            hosts.append(moved)
        }
        try? await credentials.save(moved)
    }

    /// Redial once the host has had time to move its tunnel.
    ///
    /// The answer travelled over the tunnel the host is about to replace, so the
    /// host waits a beat before moving. Dialling exactly the new room avoids
    /// first trying the relay the host just left.
    private func scheduleRelayReconnect(to baseURL: String?) {
        guard let activeEndpoint,
              case .relay = activeEndpoint,
              let baseURL,
              let identity = currentReconnectIdentity else {
            return
        }
        relaySwitchTask?.cancel()
        relaySwitchTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            guard self.currentReconnectIdentity == identity else { return }
            guard await self.reconnect(over: .relay(baseURL: baseURL)) else { return }
            await self.refreshSessions(reconnectingIfNeeded: false)
            await self.refreshInteractions()
        }
    }

    /// Apply a `relay.changed` event another device asked for.
    private func applyRelayChanged(_ data: JSONValue) async {
        guard let changed = try? data.decoded(as: HostRelay.self) else { return }
        let baseURL = changed.baseURL
            ?? host?.baseURL.flatMap { RelayTier.rebased($0, onto: changed.url) }
        if let baseURL { await rememberRelayBaseURL(baseURL) }
        scheduleRelayReconnect(to: baseURL)
    }

    /// The relay switch or sync in flight, so a second change cannot stack two
    /// redials on one socket.
    private var relaySyncTask: Task<Void, Never>?
    private var relaySwitchTask: Task<Void, Never>?

    /// Start a session in a directory.
    ///
    /// - Parameter cwd: the directory to work in.
    /// - Returns: the new session's id, or `nil` when the host refused.
    func createSession(cwd: String, select: Bool = true) async -> String? {
        guard let connection else { return nil }
        let payload = JSONValue.object(["cwd": .string(cwd)])
        // A create is followed by a list read that can arrive while the host is
        // still folding the new session into its workspace registry. That read
        // is allowed to be newer, but it must not erase the list the operator
        // was just reading: keep the pre-create rows and workspaces as a floor,
        // then add the new session locally if the host has not listed it yet.
        let beforeSessions = hostSessions
        let beforeWorkspaces = workspaces
        do {
            let result = try await loggedCall("session.create", payload: payload, on: connection, as: CreateSessionResult.self)
            await refreshSessions()
            if select { selectedSessionId = result.sessionId }
            adoptCreatedSession(
                result.sessionId,
                cwd: cwd,
                keeping: beforeSessions,
                workspaces: beforeWorkspaces,
            )
            await persistIndex()
            return result.sessionId
        } catch {
            phase = .failed(Self.describe(error, authority: host?.authority))
            return nil
        }
    }

    /// Keep a just-created session visible without letting a transient list
    /// replace the sessions and workspaces that were already on screen.
    ///
    /// The host updates its workspace registry around `session.create`; the
    /// `session.list`/`workspace.list` pair immediately after it can be a
    /// partial answer. Replacing the old index with that answer is what made
    /// the sidebar collapse to the new session and the one that had been open.
    /// This is deliberately scoped to creation: a normal refresh is still free
    /// to remove sessions that are really gone.
    private func adoptCreatedSession(
        _ sessionId: String,
        cwd: String,
        keeping oldSessions: [SessionRow],
        workspaces oldWorkspaces: [WorkspaceRow]?,
    ) {
        let row = SessionRow(
            sessionId: sessionId,
            updatedAt: Date().timeIntervalSince1970 * 1000,
            running: false,
            blank: true,
            agentAvailable: true,
            cwd: cwd,
        )
        hostSessions = CreatedSessionAdoption.sessionsAfterCreate(
            current: hostSessions,
            previous: oldSessions,
            new: row,
        )
        publishMergedSessions()
        guard let next = CreatedSessionAdoption.workspacesAfterCreate(
            current: workspaces,
            previous: oldWorkspaces,
            cwd: cwd,
            sessionId: sessionId,
        ) else { return }
        workspaces = next
    }

    /// Branch through the selected turn's exact inclusive log boundary.
    /// A host or selection change while the request is away must not navigate
    /// the operator back to a conversation they have already left.
    func forkSession(sessionId: String, atSeq: Int) async throws {
        guard let connection else {
            throw NSError(domain: "MizarBranch", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Not connected to the computer."),
            ])
        }
        let epoch = connectionEpoch
        let navigation = selectionGeneration
        let hostId = host?.hostId
        let payload = JSONValue.object([
            "sessionId": .string(sessionId),
            "atSeq": .integer(Int64(atSeq)),
        ])
        struct ForkResult: Decodable, Sendable { let sessionId: String }
        let result = try await loggedCall("session.fork", payload: payload, on: connection, as: ForkResult.self)
        guard !Task.isCancelled, connectionEpoch == epoch, host?.hostId == hostId,
              selectionGeneration == navigation, selectedSessionId == sessionId else { return }
        await refreshSessions()
        guard !Task.isCancelled, connectionEpoch == epoch, host?.hostId == hostId,
              selectionGeneration == navigation, selectedSessionId == sessionId else { return }
        guard !result.sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "MizarBranch", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "The conversation was not branched. Try again."),
            ])
        }
        selectedSessionId = result.sessionId
    }

    /// Start a session in a directory and give it its first prompt, in that
    /// order, before opening it.
    ///
    /// The order is the point. Selecting the session first -- which is what
    /// `createSession` does -- swaps the screen the operator typed on for the
    /// conversation while the send is still in flight, and the screen that was
    /// going to watch for the prompt arriving is gone. Sent first, the prompt is
    /// left in ``pendingFirstPrompt`` for the conversation to pick up and watch
    /// for itself.
    ///
    /// - Parameters:
    ///   - cwd: the directory to work in.
    ///   - prompt: what to say first.
    /// - Returns: the new session's id, or `nil` when the host refused either.
    @discardableResult
    func startSession(cwd: String, prompt: String) async -> String? {
        if !isLocalAgentMode {
            return await startRemoteSessionDurably(cwd: cwd, prompt: prompt)
        }
        guard let sessionId = await createSession(cwd: cwd, select: false) else { return nil }
        // The model chosen on the home screen, applied to the session it was
        // chosen for. The host creates a session on its own default and only
        // then accepts a switch, so this is the earliest it can happen -- and it
        // is best effort: a refusal leaves the default in place, and the
        // conversation's own bar then names what is actually answering rather
        // than repeating a choice that did not take.
        if let choice = newSessionModel {
            _ = await setModel(
                provider: choice.provider,
                model: choice.model,
                effort: choice.effort,
                sessionId: sessionId,
            )
        }
        guard await sendPrompt(prompt, to: sessionId) else {
            // The session exists and is empty; open it so the operator can see
            // it and try again from there, with their words still to hand.
            selectedSessionId = sessionId
            return nil
        }
        pendingFirstPrompt[sessionId] = prompt
        selectedSessionId = sessionId
        return sessionId
    }

    private func startRemoteSessionDurably(
        cwd: String,
        prompt: String,
    ) async -> String? {
        guard let connection,
              let agent = sessionSettingsScope(for: "__new__")?.agent else {
            return nil
        }
        let configuration = SessionTurnConfiguration(
            model: chosenModelSelection(for: nil),
            permissionPreset: nil,
        )
        let draft: SessionDraft
        do {
            draft = try await sessionSettings.beginSessionDraft(
                agent: agent,
                text: prompt,
                configuration: configuration,
                workspacePath: cwd,
            )
        } catch {
            lastError = String(localized: "The new session draft could not be saved.")
            return nil
        }
        guard let createID = draft.createOperationID else { return nil }
        do {
            _ = try await sessionSettings.prepareCreateOperation(
                draftScope: draft.scope,
                operationID: createID,
            )
            let value = try await loggedCall(
                "session.create",
                payload: .object([
                    "cwd": .string(cwd),
                    "operationId": .string(createID.rawValue),
                    "engineId": .string(agent.agentId),
                ]),
                on: connection,
                as: JSONValue.self,
            )
            guard var receipt = AppModel.decodeSessionOperationReceipt(value) else {
                return nil
            }
            if receipt.effectiveStatus == "running" || receipt.effectiveStatus == "accepted" {
                try await sessionSettings.recordCreateResult(
                    scope: draft.scope,
                    operationID: createID,
                    result: .accepted,
                )
                for _ in 0..<20 where receipt.sessionId == nil {
                    try await Task.sleep(for: .milliseconds(250))
                    guard let payload = sessionOperationStatusPayload(
                        operationID: createID,
                        sessionId: nil,
                    ) else {
                        return nil
                    }
                    if let value = try? await connection.request(
                        "session.operation.status",
                        payload: payload,
                    ) {
                        receipt = AppModel.decodeSessionOperationReceipt(value) ?? receipt
                    }
                }
            }
            guard receipt.effectiveStatus == "completed",
                  let sessionId = receipt.sessionId else {
                return nil
            }
            let target = RemoteSessionScope(agent: agent, sessionId: sessionId)
            _ = try await sessionSettings.bindSessionDraft(draft.id, to: target)
            try await sessionSettings.recordCreateResult(
                scope: target,
                operationID: createID,
                result: .accepted,
            )
            try await sessionSettings.recordCreateResult(
                scope: target,
                operationID: createID,
                result: .completed,
            )
            await sessionSettings.focus(scope: target)

            let settingsRPC = SessionSettingsRPC { method, payload in
                try await connection.request(method, payload: payload)
            }
            _ = await sessionSettings.refreshFromAuthority(
                scope: target,
                rpc: settingsRPC,
                supportsSettingsV1: sessionSettingsCapability != .hostMissing
                    && sessionSettingsCapability != .agentUnsupported,
            )
            guard let revision = sessionSettings.confirmedRevision,
                  let expected = sessionSettings.confirmedConfiguration
                    ?? sessionSettings.pendingConfiguration else {
                return nil
            }
            _ = try await sessionSettings.enqueueMessage(
                scope: target,
                text: prompt,
                expectedRevision: revision,
                expectedTurnConfig: expected,
            )
            startSessionQueuePump()
            adoptCreatedSession(
                sessionId,
                cwd: cwd,
                keeping: hostSessions,
                workspaces: workspaces,
            )
            pendingFirstPrompt[sessionId] = prompt
            selectedSessionId = sessionId
            return sessionId
        } catch {
            lastError = String(localized: "The new session could not be created.")
            log.add(
                .request,
                "durable session.create failed: \(String(describing: error))",
            )
            return nil
        }
    }

    /// Create a workspace folder under the on-device agent's root.
    ///
    /// The remote half of the app can only *use* a directory the computer
    /// already has. The on-device agent owns its root, so a workspace here is
    /// something this phone can make: one folder, named by the operator,
    /// directly in the folder the Files app shows.
    ///
    /// - Parameter name: the folder name. No slashes; the kernel refuses what
    ///   cannot be a folder.
    /// - Returns: the workspace, as the kernel reports it.
    @discardableResult
    func createLocalWorkspace(name: String) async throws -> WorkspaceRow {
        guard let connection, isLocalAgentMode else { throw LocalWorkspaceFailure.notConnected }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LocalWorkspaceFailure.emptyName }
        // Asked before the kernel is: "already exists" is a sentence this app
        // has words for, and the kernel's own message is a diagnostic
        // (`workspace.create: "Projects" already exists`) that reads like a bug
        // report on screen.
        if workspaceChoices.contains(where: { $0.title == trimmed }) {
            throw LocalWorkspaceFailure.duplicateName
        }
        let payload = JSONValue.object(["name": .string(trimmed)])
        let result = try await loggedCall(
            "workspace.create",
            payload: payload,
            on: connection,
            as: WorkspaceCreateResult.self,
        )
        // The session list and the workspace registry are one answer on this
        // host; reading both is what makes the new folder appear with the
        // others rather than only after a manual refresh.
        await refreshSessions(reconnectingIfNeeded: false)
        return result.workspace
    }

    /// Why a workspace could not be made.
    enum LocalWorkspaceFailure: LocalizedError {
        case notConnected
        case emptyName
        case duplicateName

        var errorDescription: String? {
            switch self {
            case .notConnected: String(localized: "The on-device agent is not connected.")
            case .emptyName: String(localized: "Type a workspace name.")
            case .duplicateName: String(localized: "A workspace with that name already exists.")
            }
        }
    }

    /// The first prompt of a session started from the home screen, waiting for
    /// its conversation to open and watch for it. Taken once.
    var pendingFirstPrompt: [String: String] = [:]

    /// Ask the host to stop the current turn.
    func cancelTurn(sessionId: String) async {
        guard let connection else { return }
        let payload = JSONValue.object(["sessionId": .string(sessionId)])
        _ = try? await loggedCall("session.cancel", payload: payload, on: connection, as: AcceptanceResult.self)
    }

    // MARK: - Full-detail activity (unlocked accounts)

    /// The running turn's process details, accumulated per session.
    ///
    /// A feed, not the last answer. The poll merges its newest window into the
    /// feed and the operator's scrolling prepends older pages, so the list on
    /// screen only ever grows -- replacing it with each answer would re-animate
    /// every row once a poll and throw away the older pages the operator had
    /// asked for. See ``ActivityFeed`` for the merge rules and their tests.
    ///
    /// Only ever populated for an **unlocked** account (paid, or connected over
    /// a LAN link) and only while a turn is running. A locked account never
    /// fills this, because it never asks: the methods below return before
    /// touching the socket. That is a product boundary, not a UI one -- a screen
    /// that hides the detail but still spends the bandwidth is the wrong half of
    /// the trade.
    ///
    /// Nothing here is persisted. The summary-only history is what the phone
    /// keeps; this is a live view of a turn that is happening now, and when the
    /// turn ends the detail goes with it.
    private var sessionActivity: [String: ActivityFeed] = [:]

    /// Bumped whenever the accumulated detail changes.
    ///
    /// The detail list is read through a method, and the running row needs a
    /// direct observable dependency to redraw when a window lands or a page is
    /// prepended. The revision is that dependency; it is deliberately an
    /// integer, not a copy of the feed. It is bumped only when there is a real
    /// change, so a poll that repeats what is held does not redraw the area.
    private(set) var activityRevision = 0

    /// How many recent entries one poll asks for.
    ///
    /// Small on purpose: the newest few dozen rows are what the window follows,
    /// and older rows are a deliberate walk backwards. Asking for the host's
    /// default 200 every second is most of this feature's traffic spent on rows
    /// nobody is looking at.
    private static let activityLatestEntries = 60

    /// How many entries one lazy older page asks for.
    private static let activityOlderEntries = 100

    /// Sessions with a full-detail window read in flight.
    ///
    /// The poll is a round trip, so without this a slow host would have two
    /// reads of the same session in flight and the slower, older answer could
    /// land last.
    private var activityReads: Set<String> = []

    /// Sessions with an older page in flight, so a scroll that keeps bouncing
    /// at the top cannot stack pages.
    private var activityOlderReads: Set<String> = []

    /// The accumulated details for a session, for the running-turn row.
    ///
    /// - Parameter sessionId: the session.
    /// - Returns: the rows, oldest first, or `nil` when there are none, or when
    ///   the full detail is not unlocked. The check is repeated here so a caller
    ///   cannot draw a detail area the account has no right to by reading a stale
    ///   cache; ``advancedFeaturesUnlocked`` is what makes a LAN link entitled
    ///   to it without a paid plan.
    func activity(for sessionId: String) -> [ActivityEntry]? {
        guard advancedFeaturesUnlocked else { return nil }
        return sessionActivity[sessionId]?.entries
    }

    /// Whether older rows may still be read from the host.
    ///
    /// - Parameter sessionId: the session.
    /// - Returns: whether a scroll to the top of the detail area is worth a
    ///   request.
    func activityHasOlder(for sessionId: String) -> Bool {
        guard advancedFeaturesUnlocked else { return false }
        return sessionActivity[sessionId]?.canLoadOlder ?? false
    }

    /// Read the running turn's latest process details.
    ///
    /// Unlocked accounts only -- paid, or connected over a LAN link. Called on a
    /// poll by the running-turn row itself (see `TurnActivitySummary`), which is
    /// where "while it is running" is decided; this method is the fetch, not the
    /// schedule.
    ///
    /// Deliberately not through `loggedCall`: that writes a request entry into the
    /// log, and a log line every second or two for the whole of a turn would bury
    /// the events the log export exists for.
    ///
    /// A failure is not shown and does not erase anything. The last answer stays
    /// on screen: the detail is decoration on a row that already says how long
    /// the turn has been going, and a dropped read is not news.
    ///
    /// - Parameter sessionId: the session to read.
    func refreshActivity(for sessionId: String) async {
        guard advancedFeaturesUnlocked, let connection, !activityReads.contains(sessionId) else { return }
        activityReads.insert(sessionId)
        defer { activityReads.remove(sessionId) }
        do {
            let result = try await connection.sessionActivity(
                sessionId: sessionId,
                maxEntries: Self.activityLatestEntries,
            )
            // An answer about another session is not this session's detail. The
            // host echoes the id; trusting it is one cheap check against a
            // mis-routed answer landing under the wrong row.
            guard result.sessionId.isEmpty || result.sessionId == sessionId else { return }
            guard let turn = result.turn else {
                // The turn ended (or was cancelled) between polls. The detail
                // area has nothing left to describe, so it goes -- not faded,
                // gone, because there is no turn for it to belong to.
                clearActivity(for: sessionId)
                return
            }
            if var feed = sessionActivity[sessionId], feed.turn == turn {
                let changed = feed.merge(latest: result)
                sessionActivity[sessionId] = feed
                if changed { activityRevision &+= 1 }
            } else if let feed = ActivityFeed(latest: result) {
                // A new turn (or the first read of this one): its process is a
                // different list, not more rows on the old one.
                sessionActivity[sessionId] = feed
                activityRevision &+= 1
            }
        } catch {
            // Keep what is on screen; see the doc comment.
        }
    }

    /// Read one older page of the running turn's details.
    ///
    /// Called when the detail area is scrolled to its top. The page goes in
    /// front of what is held; a page that adds nothing ends the walk (an older
    /// host ignores the request and answers the newest window again), which is
    /// the no-progress guard that keeps a scroll at the top from looping.
    ///
    /// A failure leaves the feed as it was and shows nothing: the rows already on
    /// screen are still true, and the next scroll to the top asks again.
    ///
    /// - Parameter sessionId: the session to extend.
    /// - Returns: whether the page added rows.
    @discardableResult
    func loadOlderActivity(for sessionId: String) async -> Bool {
        guard advancedFeaturesUnlocked, let connection,
              let cursor = sessionActivity[sessionId]?.olderCursor,
              let turn = sessionActivity[sessionId]?.turn,
              sessionActivity[sessionId]?.canLoadOlder == true,
              !activityOlderReads.contains(sessionId)
        else { return false }
        activityOlderReads.insert(sessionId)
        defer { activityOlderReads.remove(sessionId) }
        do {
            let result = try await connection.sessionActivity(
                sessionId: sessionId,
                maxEntries: Self.activityOlderEntries,
                beforeSeq: cursor,
                turn: turn,
            )
            // Re-read the feed: a poll may have merged a window while this page
            // was in flight, and the newer tail must not be overwritten.
            guard var feed = sessionActivity[sessionId], feed.turn == turn else { return false }
            let grew = feed.prepend(older: result)
            sessionActivity[sessionId] = feed
            activityRevision &+= 1
            return grew
        } catch {
            log.add(.request, "activity older page failed for \(sessionId)")
            return false
        }
    }

    /// Forget a session's full detail.
    ///
    /// Called when the running-turn row collapses, is scrolled away, or the
    /// session turns out to have stopped. Keeps a paid feed from outliving the
    /// turn it describes.
    ///
    /// - Parameter sessionId: the session to forget.
    func clearActivity(for sessionId: String) {
        guard sessionActivity[sessionId] != nil else { return }
        var next = sessionActivity
        next.removeValue(forKey: sessionId)
        sessionActivity = next
        activityRevision &+= 1
    }

    /// Switch the session's model, and optionally its reasoning effort.
    ///
    /// The choice is shown before the host agrees, and taken back when it does
    /// not. Both halves are deliberate. Shown first, because the round trip is
    /// real and a picker that sat blank until it landed read as not working --
    /// and because the host has no "what is this session using" read on this side
    /// of the protocol, so what this app asked for is the only thing there is to
    /// show. Taken back after, because the failure used to be swallowed: a switch
    /// the host refused was drawn as applied for the rest of the process, and
    /// there was nothing on screen that could contradict it. That is a lie about
    /// the operator's own session, and it is the kind that gets acted on.
    ///
    /// - Parameters:
    ///   - provider: the provider id.
    ///   - model: the model id.
    ///   - effort: the reasoning level, or `nil` for the provider default.
    ///   - sessionId: the session to change.
    /// - Returns: whether the host agreed. The picker keeps itself open when it
    ///   did not, so the operator sees the choice go back rather than watching a
    ///   sheet close over a switch that never happened.
    @discardableResult
    func setModel(provider: String, model: String, effort: String?, sessionId: String) async -> Bool {
        // Read before either success path writes `modelChoice`. A comparison
        // after that write would see the new route and never draw a rule.
        let previousSelection = chosenModelSelection(for: sessionId)
        let route = SessionSettingsSetterRoute(
            isLocalAgentMode: isLocalAgentMode,
            scope: sessionSettingsScope(for: sessionId),
        )
        if route == .unavailableRemote {
            lastError = String(
                localized: "The computer identity or session settings capability is not confirmed.",
            )
            return false
        }
        if case .remote(let scope) = route {
            let selection = ModelSelection(
                provider: provider,
                model: model,
                reasoningEffort: effort,
            )
            do {
                try await sessionSettings.recordModelSelection(
                    scope: scope,
                    selection: selection,
                    expectedRevision: sessionSettings.pendingExpectedRevision
                        ?? sessionSettings.confirmedRevision,
                )
                modelChoice[sessionId] = ModelChoice(
                    provider: provider,
                    model: model,
                    effort: effort,
                )
            } catch {
                lastError = String(localized: "Could not switch model")
                return false
            }
            recordLocalModelNotice(
                sessionId: sessionId,
                previous: previousSelection,
                model: model,
                effort: effort,
            )
            return true
        }
        guard route == .localLegacy else { return false }

        // Local-agent compatibility path only. A remote session can never
        // reach this legacy setter.
        // Remembered before the call, not after. The host has no "what is this
        // session using" read on the phone's side of the protocol, so this is
        // what lets the picker show a checkmark when it is reopened -- without
        // it the picker started blank every time, and there was no way to tell
        // what was selected.
        let previous = modelChoice[sessionId]
        modelChoice[sessionId] = ModelChoice(provider: provider, model: model, effort: effort)
        guard let connection else {
            // Nothing was asked, so nothing may be shown as applied. The picker
            // is open on a screen with no socket under it, which is a state the
            // operator can be in: this is not a switch that failed, it is one
            // that was never sent.
            modelChoice[sessionId] = previous
            lastError = String(localized: "Could not switch model")
            return false
        }
        var fields: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            "provider": .string(provider),
            "model": .string(model),
        ]
        if let effort { fields["reasoningEffort"] = .string(effort) }
        do {
            _ = try await loggedCall(
                "session.model.set",
                payload: .object(fields),
                on: connection,
                as: SelectModelResult.self,
            )
            recordLocalModelNotice(
                sessionId: sessionId,
                previous: previousSelection,
                model: model,
                effort: effort,
            )
            return true
        } catch {
            // Only if it is still the choice being taken back. A read cannot
            // overtake this -- the actor runs one call at a time -- but the
            // operator can choose again while this one is in flight, and
            // restoring an older value over a newer one would be a second lie in
            // the opposite direction.
            if modelChoice[sessionId] == ModelChoice(provider: provider, model: model, effort: effort) {
                modelChoice[sessionId] = previous
            }
            let reason = Self.describe(error)
            if !reason.isEmpty { lastError = reason }
            log.add(
                .request,
                "model switch refused: \(provider)/\(model)"
                    + (reason.isEmpty ? "" : " -- \(reason)"),
            )
            return false
        }
    }

    /// Presets the host accepted here, ahead of the projection that confirms
    /// them.
    ///
    /// The host confirms a switch by its `permissions` projection changing, not
    /// by the command's return value -- the bridge says so in as many words --
    /// so between the call returning and the next `session.stats` the screen
    /// holds the old preset. The picker is dismissed in that window, and
    /// reopening it read the old frame: choose a preset, reopen, see the old one
    /// ticked. This map is what the screen reads until the host's answer lands.
    private var appliedPermissions: [String: String] = [:]

    /// The preset to show for a session.
    ///
    /// - Parameters:
    ///   - sessionId: the session.
    ///   - reported: the last figure the host's stats frame carried.
    /// - Returns: a preset the host accepted here and has not yet confirmed,
    ///   else the host's own answer.
    func permissionPreset(for sessionId: String, reported: String?) -> String? {
        if let scope = sessionSettingsScope(for: sessionId),
           sessionSettings.scope == scope {
            if let pending = sessionSettings.pendingConfiguration?.permissionPreset {
                return pending
            }
            if let confirmed = sessionSettings.confirmedConfiguration?.permissionPreset {
                return confirmed
            }
        }
        return appliedPermissions[sessionId] ?? reported
    }

    /// Switch the session's permission preset.
    ///
    /// A success is recorded locally before the host's projection is re-read:
    /// see ``appliedPermissions``. A refusal comes back as `nil`, and the picker
    /// shows it rather than closing on a switch that did not happen.
    ///
    /// - Parameters:
    ///   - preset: the preset value.
    ///   - sessionId: the session to change.
    /// - Returns: the host's report, or `nil` when it could not be reached.
    func setPermission(_ preset: String, sessionId: String) async -> SetPermissionResult? {
        let route = SessionSettingsSetterRoute(
            isLocalAgentMode: isLocalAgentMode,
            scope: sessionSettingsScope(for: sessionId),
        )
        if route == .unavailableRemote {
            lastError = String(
                localized: "The computer identity or session settings capability is not confirmed.",
            )
            return nil
        }
        if case .remote(let scope) = route {
            // Desktop does not publish permission comparability metadata yet.
            // Leave a real change unclassified so the controller fails closed.
            let permissionChange: SessionPermissionChange? = nil
            do {
                try await sessionSettings.recordPermissionSelection(
                    scope: scope,
                    permissionPreset: preset,
                    expectedRevision: sessionSettings.pendingExpectedRevision
                        ?? sessionSettings.confirmedRevision,
                    permissionChange: permissionChange,
                )
            } catch {
                lastError = String(localized: "The permission did not change. Try again.")
                return nil
            }
            // The picker remains open until session.settings.v1 produces an
            // authoritative receipt. Its current row already reads the durable
            // pending intent from the accessor above.
            return nil
        }
        guard route == .localLegacy else { return nil }

        // Local-agent compatibility path only. A remote session can never reach
        // the legacy permission setter.
        guard let connection else { return nil }
        let payload = JSONValue.object([
            "sessionId": .string(sessionId),
            "preset": .string(preset),
        ])
        guard let result = try? await loggedCall(
            "session.permission.set",
            payload: payload,
            on: connection,
            as: SetPermissionResult.self,
        ), result.commandResult.succeeded else {
            log.add(.request, "permission switch refused: \(preset)")
            return nil
        }
        appliedPermissions[sessionId] = preset
        // Ask for the frame that actually confirms the switch. Best effort: the
        // override above already draws the right answer if this read fails.
        _ = await stats(for: sessionId)
        return result
    }

    /// The host's answer to `session.archive`.
    private struct ArchiveSessionResult: Decodable, Sendable {
        let archived: Bool
    }

    /// Archive a session on the computer, and take it off this phone's list.
    ///
    /// Non-destructive on the host: the plugin archives without stopping work,
    /// so a session whose turn is running is refused and the refusal is shown.
    /// A long-press is not the moment to silently kill an agent mid-turn.
    ///
    /// The row is removed locally before the list is re-read, so the menu action
    /// has a visible effect immediately; the read is what makes the workspace
    /// counts, the pending set and the stored index agree with the host. If the
    /// host refuses, nothing is removed and ``lastError`` carries the reason to
    /// the banner over the list.
    ///
    /// - Parameter sessionId: the session to archive.
    /// - Returns: whether the host accepted it.
    @discardableResult
    func archiveSession(_ sessionId: String) async -> Bool {
        guard !isHistoricalSession(sessionId) else { return false }
        guard let connection, let tag = currentTag, let hostId = host?.hostId else {
            lastError = String(localized: "Not connected to the computer.")
            return false
        }
        let payload = JSONValue.object(["sessionId": .string(sessionId)])
        do {
            _ = try await loggedCall(
                "session.archive",
                payload: payload,
                on: connection,
                as: ArchiveSessionResult.self,
            )
        } catch {
            let message = Self.describe(error, authority: host?.authority ?? host?.baseURL)
            lastError = message.isEmpty ? String(localized: "The session was not archived.") : message
            log.add(.request, "archive refused for \(sessionId)")
            return false
        }
        guard tag == currentTag else {
            log.add(.cache, "archive for \(sessionId) finished after its scope was left")
            return false
        }
        // Archive is an authoritative move, unlike an omitted row in a partial
        // list. Keep the body and title and publish the row in the historical
        // projection immediately; a stale legacy list cannot reactivate it.
        let archived = SessionDirectory.archiving(
            sessionId: sessionId,
            in: currentSessionIndex(hostId: hostId),
        )
        let persisted: Bool
        if let identity = sessionDirectoryIdentity(for: hostId) {
            persisted = await commitStoredSessionDirectory(archived, identity: identity)
        } else {
            persisted = false
        }
        if !persisted {
            log.add(.cache, "archive: checked write failed; the active row remains on screen")
        }
        await refreshSessions()
        return true
    }

    /// Forget every pairing and return to the pairing screen.
    ///
    /// Distinct from forgetting one machine: this is "start over", which is what
    /// a reinstall or a shared phone needs.
    func unpair() async {
        isUnpairing = true
        defer { isUnpairing = false }
        let isRunningLocalAgent = isLocalAgentMode
        let forgettingHosts = hosts
        // Captured before any pairing or connection state is cleared: the
        // overlay file is keyed by the stable server/account/host/agent scope,
        // and only those exact files are deleted below.
        let forgottenOverlayScopes = Dictionary(
            forgettingHosts.compactMap { paired in
                sessionDirectoryIdentity(for: paired.hostId)
                    .map { (paired.hostId, $0.stashOverlayScopeKey) }
            },
            uniquingKeysWith: { first, _ in first },
        )
        revokeLiveActivityAuthorization(for: forgettingHosts.map(\.hostId))
        liveActivityUnpairRevision &+= 1
        let relayHeaders = liveActivityRelayHeaders
        let accountId = isSelfHosted ? nil : account.session?.profile.id
        let routeSettings = LiveActivityHostConnection.RouteSettings(
            localNetworkFirst: settings.localNetworkFirst,
            directConnection: settings.directConnection,
        )
        multiHostLiveActivityTask?.cancel()
        multiHostLiveActivityTask = nil
        _ = multiHostLiveActivity.forgetAll()
        let forgetting = forgettingHosts.map(\.hostId)
        // Clear the visible pairing state before socket closes, keychain writes,
        // or best-effort unregister requests can suspend this action.
        host = nil
        hosts = []
        aggregateLiveActivityState = nil
        LastOpenedHostStore.store(nil)
        phase = .unpaired
        if !isRunningLocalAgent && settings.values.liveActivitiesEnabled {
            await liveActivity.refresh(state: .init())
        }
        await multiHostLiveActivity.waitForRefreshCompletion()
        await waitForDirectPushRegistrations()
        // The paired values contain the credentials needed for these requests.
        // Run cleanup after the UI transition so an offline desktop cannot hold
        // the unpair screen open.
        Task.detached(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                for pairedHost in forgettingHosts {
                    group.addTask {
                        await MultiHostLiveActivityMonitor.unregisterPushRegistration(
                            from: pairedHost,
                            relayHeaders: relayHeaders,
                            accountId: accountId,
                            routeSettings: routeSettings,
                        )
                    }
                }
            }
        }
        interactionPoll?.cancel()
        eventListener?.cancel()
        await connection?.disconnect()
        clearConnection()
        welcome = nil
        hostSessions = []
        historicalHostSessions = []
        sessionCatalogCursor = nil
        sessionDirectoryUpdatedAt = nil
        sessionCatalogLegacyScopes.removeAll()
        appliedSessionCatalogSequence.removeAll()
        sessions = []
        stashOverlayEntries = []
        selectedSessionId = nil
        // Captured first. Iterating `hosts` after `hosts = []` walked an empty
        // array, so "start over" left every stored session list on disk.
        try? await credentials.clear()
        for forgotten in forgetting {
            await withSessionDirectoryWrite { () -> Void in
                await sessionIndexStore(for: forgotten)?.remove(hostId: forgotten)
            }
            // The pairing is gone, so the skills read through it are gone too.
            // An id paired again later must start from the host's answer, not
            // from this phone's memory of a previous pairing.
            agentSkillStore.delete(hostId: forgotten)
            // The same for what the offline stash left behind.
            await stashReplays.remove(hostId: forgotten)
            if let scopeKey = forgottenOverlayScopes[forgotten] {
                await stashOverlay.remove(hostId: forgotten, scopeKey: scopeKey)
            }
        }
        titles = [:]
        workspaces = nil
        hasStoredIndex = false
        // Every host-scoped value, for every machine at once. `connection` is
        // already nil, so none of these is readable any more -- dropping them is
        // what keeps them out of the next pairing's export.
        modelChoice = [:]
        newSessionModel = nil
        backgroundTasksBySession = [:]
        localSessionNotices = [:]
        modelCatalogState.clear()
        modelCatalogError = nil
        permissionCatalogState.clear()
        pendingState.clear()
        recentHostEventState.clear()
        clearAgentSkills()
        log.add(.connection, "unpaired: every stored credential and index removed")
    }

    // MARK: - The log export

    /// Write everything this phone knows into a zip, and hand back the file.
    ///
    /// Everything the archive needs is gathered here, at the moment the button is
    /// tapped: the log so far, the build and the phone, the switch positions, and
    /// what the host last said. Nothing is cached for it, because the interesting
    /// report is always about what is happening now.
    ///
    /// A failure is written to the log and returned as `nil` rather than thrown
    /// at the view: the screen has nothing useful to say about the temporary
    /// directory being full, and an alert over a settings list is worse than a
    /// row that says the export did not happen.
    ///
    /// - Returns: the archive, or `nil` when it could not be written.
    @discardableResult
    func exportLogs() async -> LogArchive? {
        let environment = await AppEnvironment.facts()
        do {
            let archive = try LogArchiveWriter.write(
                records: log.records,
                environment: environment,
                settings: settings.values,
                host: hostSummary,
                // The temporary directory, deliberately: this is a copy of the
                // app's state and it is meant to leave the phone. Keeping it
                // would leave a second, longer-lived log on disk with no way to
                // delete it from the screen that made it.
                to: FileManager.default.temporaryDirectory,
            )
            lastLogExport = archive
            log.add(
                .app,
                "log export: \(archive.fileName), \(archive.fileCount) files, "
                    + "\(archive.byteCount) bytes, \(archive.recordCount) records",
            )
            return archive
        } catch {
            log.add(.app, "log export failed: \(Self.describe(error))")
            lastLogExport = nil
            return nil
        }
    }

    /// What the host last said, as the archive describes it.
    ///
    /// Built by hand rather than by encoding the frames the app holds, and that
    /// is the point: a `WelcomeFrame` carries the device id, a `PairedHost`
    /// carries the device token, and a dump of either would put a credential into
    /// a file whose entire purpose is to be sent to somebody else. Every field
    /// here is one somebody chose to include.
    var hostSummary: HostSummary {
        HostSummary(
            connected: isConnected,
            phase: phaseName,
            current: host.map(machine),
            pairedHosts: hosts.map(machine),
            protocolVersion: welcome?.protocolVersion,
            sessionCount: sessions.count,
            titledSessionCount: titles.count,
            // `nil` stays `nil`: "the computer has not said how many workspaces it
            // has" and "it has none" are different answers here too.
            workspaceCount: workspaces?.count,
            lastError: lastError,
            pendingApprovals: (pending?.approvals ?? []).map { approval in
                HostSummary.Approval(
                    requestId: approval.requestId,
                    sessionId: approval.sessionId,
                    toolName: approval.toolName,
                    // The presentation text if the tool supplied one, else the
                    // raw reason: the same choice the card on screen makes, so
                    // the archive describes what the operator was looking at.
                    reason: approval.reasonText(preferring: Locale.preferredLanguages.first ?? "en"),
                    waitingSeconds: Date(timeIntervalSince1970: approval.requestedAt / 1000)
                        .distance(to: Date())
                        .rounded(),
                )
            },
            pendingQuestions: (pending?.questions ?? []).map { question in
                HostSummary.Question(
                    callId: question.callId,
                    sessionId: question.sessionId,
                    count: question.questions.count,
                    // Shortened, because this is a summary and not a transcript.
                    // The question is on screen; what the archive needs is enough
                    // to recognise which one it was.
                    firstPrompt: question.questions.first.map { String($0.question.prefix(120)) },
                )
            },
            recentEvents: recentHostEventsForArchive,
        )
    }

    /// Where the app is in its life, as a word the archive can carry.
    var phaseName: String {
        switch phase {
        case .launching: "launching"
        case .unpaired: "unpaired"
        case .connecting: "connecting"
        case .ready: "ready"
        case .failed: "failed"
        }
    }

    /// One machine, as the archive describes it.
    /// - Parameter paired: the pairing.
    /// - Returns: the machine, and never its token.
    private func machine(_ paired: PairedHost) -> HostSummary.Machine {
        // The live route is recorded for the machine in use and for no other: a
        // second pairing's address is whatever it was paired with, which is a
        // different fact and a misleading one if it is labelled "in use".
        let described = paired.hostId == host?.hostId ? activeEndpoint.map(Self.routeDescription) : nil
        return HostSummary.Machine(
            hostId: paired.hostId,
            name: paired.label ?? paired.hostName,
            route: described?.name ?? (paired.authority != nil ? "direct (not in use)" : "relay (not in use)"),
            address: described?.address ?? paired.authority ?? paired.baseURL,
            pairedAt: paired.pairedAt,
        )
    }

    /// Refresh the session list.
    func refreshSessions() async {
        await refreshSessions(reconnectingIfNeeded: true)
    }

    /// What a metadata reload brought back.
    struct MetadataReload: Equatable, Sendable {
        /// How many sessions the desktop listed.
        var sessions: Int
        /// How many conversations were re-read from the desktop.
        var conversations: Int
        /// Whether the desktop answered at all.
        var reached: Bool
    }

    /// One rebuild of the local session data, as the files page draws it.
    ///
    /// A value rather than a handful of loose flags, because every screen that
    /// shows a rebuild has to agree about what the phase means. The numbers are
    /// filled in as they are learned: `total` is the session list's own count
    /// once `.listing` has answered, and `completed` climbs with the history
    /// pass. A failed run keeps `result` so the count it did finish survives the
    /// failure.
    struct SessionRebuildProgress: Equatable, Sendable {
        /// Where the rebuild is. The order is the order the work happens in.
        enum Phase: Equatable, Sendable {
            /// The session list is being read from the computer again.
            case listing
            /// The active targets are being snapshotted before any body is read.
            case preparing
            /// Every conversation page is being read again.
            case rebuilding
            /// Completed replacements are being settled into the index.
            case finishing
            /// Everything that was asked for was rebuilt.
            case done
            /// The computer stopped answering. What finished was kept.
            case failed

            /// Whether this phase still has work behind it.
            var isRunning: Bool {
                switch self {
                case .listing, .preparing, .rebuilding, .finishing: true
                case .done, .failed: false
                }
            }
        }

        var phase: Phase
        var completed: Int = 0
        var total: Int = 0
        /// The session the history pass is reading right now, when it has one.
        var currentTitle: String?
        var startedAt: Date
        /// Set once the pass has settled, so the elapsed time stops ticking.
        var finishedAt: Date?
        var result: MetadataReload?
        var failure: String?

        /// Whether the rebuild is still running.
        var isRunning: Bool { phase.isRunning }

        /// How full the bar is.
        ///
        /// A finished run is full whatever the count said: a run that rebuilt
        /// nothing still finished.
        var fraction: Double {
            if phase == .done { return 1 }
            guard total > 0 else { return 0 }
            return min(1, Double(completed) / Double(total))
        }
    }

    /// Reload everything the phone shows about the sessions, from the desktop.
    ///
    /// **Nothing is deleted first.** The stored pages are re-read in place --
    /// ``syncConversation(for:)`` merges the host's answer over what is already
    /// stored -- so a computer that is slow, flaky or unreachable costs the
    /// screen a refresh, not the phone's only copy of its history. The list
    /// read that proves the desktop can answer still runs first; a failure
    /// leaves the stored pages, the index and the rows untouched and comes back
    /// with `reached == false`.
    ///
    /// The conversation the operator is in is re-read as well: a session's
    /// page is where its turns, their summaries and their usage come from, and
    /// those are what the turn rows draw.
    func reloadSessionMetadata() async -> MetadataReload {
        await reloadSessionData(clearingIndex: false)
    }

    /// Rebuild every active top-level conversation without deleting the copies
    /// already on this phone.
    ///
    /// This keeps the old API as a compatibility entry point for the guide and
    /// older callers. It uses the same safe, targeted replacement path as the
    /// settings rebuild: a failed list read changes nothing, and each later
    /// session failure leaves that session's existing copy intact.
    ///
    /// - Returns: what the desktop answered, and whether it answered at all.
    func clearSessionDataAndReload() async -> MetadataReload {
        await reloadSessionData(clearingIndex: true)
    }

    /// The rebuild the files page starts, as it runs.
    ///
    /// The coordinator rather than a value on this class, and the difference is
    /// the point: a rebuild over a relay is minutes long, so its numbers have to
    /// outlive the page that started it. ``sessionRebuildCoordinator`` is the
    /// only writer; this forwards its value the way ``syncProgress`` forwards
    /// the history pass's.
    private let sessionRebuildCoordinator = SessionRebuildCoordinator()
    private let conversationCacheWriteCoordinator = ConversationWriteCoordinator()

    /// How far the rebuild that is running -- or the last one -- has got.
    var sessionRebuild: SessionRebuildProgress? { sessionRebuildCoordinator.progress }

    /// Rebuild every active top-level conversation from the computer.
    ///
    /// Preparation snapshots only the rows the current host scope still lists as
    /// active. Each target is then staged and committed through
    /// ``ConversationSyncCoordinator/replaceConversation(using:)``; the stored
    /// copy remains readable until a successful checked commit replaces or
    /// merges it.
    ///
    /// Runs as a task of its own, and a second call while one is running is
    /// ignored. Both of those are the contract the page draws: the operator can
    /// leave settings while it runs, come back, and still find the count; and
    /// two rebuilds over one list would compete for the same targets.
    @discardableResult
    func rebuildLocalSessionData() -> Task<Void, Never>? {
        let prepared = SessionRebuildPlanBox()
        let started = sessionRebuildCoordinator.start(
            SessionRebuildCoordinator.Steps(
                preflight: { [weak self] in
                    await self?.sessionRebuildPreflight() ?? false
                },
                list: { [weak self] in
                    self?.hostSessions.filter { !$0.isSubagent }.count ?? 0
                },
                prepare: { [weak self] in
                    guard let self,
                          let plan = self.sessionRebuildPlan()
                    else { return 0 }
                    prepared.plan = plan
                    return plan.targets.count
                },
                rebuild: { [weak self] report in
                    guard let self,
                          let plan = prepared.plan
                    else { return 0 }
                    let completed = await self.rebuildConversationTargets(
                        plan,
                        reporting: report,
                    )
                    prepared.completed = completed
                    return completed
                },
                finish: { [weak self] in
                    guard let self else {
                        return MetadataReload(sessions: 0, conversations: 0, reached: false)
                    }
                    await self.persistIndex()
                    await self.refreshLiveActivity()
                    return MetadataReload(
                        sessions: self.sessions.count,
                        conversations: prepared.completed,
                        reached: self.connection != nil,
                    )
                },
            ),
        )
        guard started != nil else {
            log.add(.settings, "session rebuild: already running, second request ignored")
            return nil
        }
        return started
    }

    /// Prove the computer can list before any target is touched.
    private func sessionRebuildPreflight() async -> Bool {
        guard await refreshSessions(reconnectingIfNeeded: true),
              connection != nil,
              currentSessionRebuildRunIdentity != nil
        else {
            let message = String(localized: "Your computer did not answer. Your saved sessions are kept.")
            lastError = message
            connectionError = message
            log.add(.cache, "rebuild: kept the local session data; the computer did not answer")
            return false
        }
        return true
    }

    /// Snapshot the current active top-level rows and their exact durable scopes.
    private func sessionRebuildPlan() -> SessionRebuildPlan? {
        guard let identity = currentSessionRebuildRunIdentity else { return nil }
        let targets = hostSessions.compactMap { row -> SessionRebuildTarget? in
            guard !row.isSubagent,
                  !isHistoricalSession(row.sessionId),
                  let targetScope = sessionRebuildTargetScope(for: row, in: identity)
            else { return nil }
            return SessionRebuildTarget(
                row: row,
                targetScope: targetScope,
                scopeId: Self.sessionRebuildScopeId(for: targetScope),
            )
        }
        return SessionRebuildPlan(identity: identity, targets: targets)
    }

    private var currentSessionRebuildRunIdentity: SessionRebuildRunIdentity? {
        guard connection != nil,
              let history = currentHistorySyncIdentity,
              let directory = sessionDirectoryIdentity(for: history.hostId)
        else { return nil }

        if isLocalAgentMode {
            guard history.hostId == Self.localHostId,
                  let agent = sessionSettingsScope(for: "__scope__")?.agent,
                  Self.sessionRebuildAgent(agent, matchesDirectory: directory)
            else { return nil }
            return SessionRebuildRunIdentity(
                history: history,
                directory: directory,
                access: .scoped(agent),
            )
        }

        guard let selectedHost = currentSessionRebuildSelectedHost(namedBy: history) else {
            return nil
        }

        if let agent = sessionSettingsScope(for: "__scope__")?.agent,
           sessionRebuildAgent(agent, matches: selectedHost, directory: directory) {
            return SessionRebuildRunIdentity(
                history: history,
                directory: directory,
                access: .scoped(agent),
            )
        }

        guard let directDirectory = currentDirectSessionRebuildDirectoryIdentity(),
              directDirectory == directory
        else { return nil }
        return SessionRebuildRunIdentity(
            history: history,
            directory: directDirectory,
            access: .direct,
        )
    }

    private func currentSessionRebuildSelectedHost(
        namedBy history: ConversationSyncCoordinator.RunIdentity,
    ) -> PairedHost? {
        guard let selectedHost = host,
              history.hostId == selectedHost.hostId
        else { return nil }
        let matches = hostsOnCurrentServer.filter {
            $0.credentialStorageIdentity == selectedHost.credentialStorageIdentity
        }
        guard Set(matches.map(\.credentialStorageIdentity)).count == 1,
              let current = matches.first,
              current.hostId == selectedHost.hostId
        else { return nil }
        return current
    }

    private func currentDirectSessionRebuildDirectoryIdentity() -> SessionDirectoryIdentity? {
        guard connection != nil,
              !isLocalAgentMode,
              serverSelection.mode == .official,
              account.session == nil,
              directPairingStoresUnscoped,
              let history = currentHistorySyncIdentity,
              let selectedHost = currentSessionRebuildSelectedHost(namedBy: history),
              sessionRebuildSelectedHostIsUnambiguous(selectedHost),
              let directory = sessionDirectoryIdentity(for: history.hostId),
              directory.serverMode == .official,
              directory.accountId == nil
        else { return nil }
        return directory
    }

    private func sessionRebuildSelectedHostIsUnambiguous(_ selectedHost: PairedHost) -> Bool {
        let matches = hostsOnCurrentServer.filter { candidate in
            candidate.credentialStorageIdentity == selectedHost.credentialStorageIdentity
                || candidate.hostId == selectedHost.hostId
                || candidate.deviceId == selectedHost.deviceId
        }
        let identities = Set(matches.map(\.credentialStorageIdentity))
        guard identities.count == 1 else { return false }
        return identities.contains(selectedHost.credentialStorageIdentity)
    }

    private nonisolated static func sessionRebuildAgent(
        _ agent: RemoteAgentScope,
        matchesDirectory directory: SessionDirectoryIdentity,
    ) -> Bool {
        agent.serverMode == directory.serverMode
            && agent.canonicalOrigin == directory.origin
            && agent.accountId == directory.accountId
    }

    private func sessionRebuildAgent(
        _ agent: RemoteAgentScope,
        matches selectedHost: PairedHost,
        directory: SessionDirectoryIdentity,
    ) -> Bool {
        guard Self.sessionRebuildAgent(agent, matchesDirectory: directory) else {
            return false
        }
        if agent.hostId == selectedHost.hostId { return true }

        guard directory.serverMode == .official,
              agent.serverMode == .official,
              let accountId = account.session?.profile.id,
              agent.accountId == accountId,
              let canonical = sessionRebuildVerifiedCanonicalHostId(
                  for: selectedHost,
                  accountId: accountId,
              ),
              canonical == agent.hostId
        else { return false }
        return sessionRebuildCanonicalHostIsUnambiguous(
            canonical,
            selectedHost: selectedHost,
            accountId: accountId,
        )
    }

    private func sessionRebuildVerifiedCanonicalHostId(
        for host: PairedHost,
        accountId: String,
    ) -> String? {
        var canonicalIds = Set<String>()
        for directoryId in [host.hostId, host.deviceId] {
            if let canonical = OnboardingCanonicalHostMap.canonicalHostId(
                accountId: accountId,
                directoryDeviceId: directoryId,
            ) {
                canonicalIds.insert(canonical)
            }
        }
        if let binding = LiveActivityHostIdentityStore.shared.binding(for: host),
           binding.matches(host) {
            canonicalIds.insert(binding.canonicalHostId)
        }
        return canonicalIds.count == 1 ? canonicalIds.first : nil
    }

    private func sessionRebuildCanonicalHostIsUnambiguous(
        _ canonicalHostId: String,
        selectedHost: PairedHost,
        accountId: String,
    ) -> Bool {
        let matches = hostsOnCurrentServer.filter { candidate in
            candidate.credentialStorageIdentity == selectedHost.credentialStorageIdentity
                || candidate.hostId == canonicalHostId
                || sessionRebuildVerifiedCanonicalHostId(
                    for: candidate,
                    accountId: accountId,
                ) == canonicalHostId
        }
        let identities = Set(matches.map(\.credentialStorageIdentity))
        guard identities.count == 1 else { return false }
        return identities.contains(selectedHost.credentialStorageIdentity)
    }

    private func sessionRebuildTargetScope(
        for row: SessionRow,
        in identity: SessionRebuildRunIdentity?,
    ) -> SessionRebuildTargetScope? {
        if let identity {
            switch identity.access {
            case .scoped(let agent):
                guard let scope = sessionSettingsScope(for: row.sessionId),
                      scope.agent == agent
                else { return nil }
                return .scoped(scope)
            case .direct:
                guard sessionSettingsScope(for: row.sessionId) == nil,
                      let directory = currentDirectSessionRebuildDirectoryIdentity(),
                      directory == identity.directory
                else { return nil }
                return .direct(directory)
            }
        }

        if let scope = sessionSettingsScope(for: row.sessionId) {
            return .scoped(scope)
        }
        guard let directory = currentDirectSessionRebuildDirectoryIdentity() else {
            return nil
        }
        return .direct(directory)
    }

    private func sessionRebuildCache(
        for sessionId: String,
        targetScope: SessionRebuildTargetScope,
    ) -> (any ConversationCache)? {
        switch targetScope {
        case .scoped(let scope):
            guard sessionSettingsScope(for: sessionId) == scope else { return nil }
        case .direct(let directory):
            guard sessionSettingsScope(for: sessionId) == nil,
                  currentDirectSessionRebuildDirectoryIdentity() == directory
            else {
                return nil
            }
        }
        return conversationCache(for: sessionId)
    }

    private nonisolated static func sessionRebuildRowsMatchSource(
        _ current: SessionRow,
        _ captured: SessionRow,
    ) -> Bool {
        guard current.sessionId == captured.sessionId,
              current.origin == captured.origin,
              current.parentSessionId == captured.parentSessionId,
              current.isSubagent == captured.isSubagent
        else { return false }

        let currentRevision = verifiedContentRevision(current.contentRevision)
        let capturedRevision = verifiedContentRevision(captured.contentRevision)
        switch (currentRevision, capturedRevision) {
        case let (.some(current), .some(captured)):
            return current == captured
        case (nil, nil):
            return current.updatedAt == captured.updatedAt
        default:
            return false
        }
    }

    private func sessionRebuildIdentity(
        for identity: SessionRebuildRunIdentity,
    ) -> ConversationSyncCoordinator.RunIdentity? {
        guard currentSessionRebuildRunIdentity == identity else { return nil }
        return identity.history
    }

    private func isSessionRebuildTargetCurrent(
        _ target: SessionRebuildTarget,
        in plan: SessionRebuildPlan,
    ) -> Bool {
        guard currentSessionRebuildRunIdentity == plan.identity,
              !isHistoricalSession(target.row.sessionId),
              let row = hostSessions.first(where: { $0.sessionId == target.row.sessionId }),
              Self.sessionRebuildRowsMatchSource(row, target.row),
              !row.isSubagent,
              let currentScope = sessionRebuildTargetScope(
                  for: row,
                  in: plan.identity,
              ),
              currentScope == target.targetScope
        else { return false }
        return Self.sessionRebuildScopeId(for: currentScope) == target.scopeId
    }

    /// Rebuild each captured target once. Only durable replacement/merge commits
    /// count as completed; every other outcome keeps the existing cached copy.
    private func rebuildConversationTargets(
        _ plan: SessionRebuildPlan,
        reporting: @MainActor (Int, Int, String?, String?) -> Void,
    ) async -> Int {
        let total = plan.targets.count
        var completed = 0
        for target in plan.targets {
            if Task.isCancelled {
                let message = String(localized: "Session rebuild was cancelled.")
                lastError = message
                log.add(.cache, "rebuild: cancelled after \(completed) durable commits")
                reporting(completed, total, nil, message)
                break
            }
            guard currentSessionRebuildRunIdentity == plan.identity,
                  connection != nil
            else {
                let message = String(localized: "Session rebuild stopped because the active computer, account, agent, or session scope changed.")
                lastError = message
                log.add(.cache, "rebuild: stopped; the active run scope changed")
                reporting(completed, total, nil, message)
                break
            }
            guard isSessionRebuildTargetCurrent(target, in: plan) else {
                let message = String(localized: "One session changed before it could be rebuilt. Its saved copy was kept.")
                lastError = message
                log.add(.cache, "rebuild: target \(target.row.sessionId) is no longer current; kept its cached copy")
                reporting(completed, total, target.row.title, message)
                return completed
            }

            let outcome = await replaceConversationStaged(
                row: target.row,
                in: plan.identity,
                target: target,
            )
            switch outcome {
            case .replaced, .merged:
                completed += 1
                reporting(completed, total, target.row.title, nil)
            case .preserved(let failure):
                if currentSessionRebuildRunIdentity != plan.identity
                    || connection == nil
                    || !isSessionRebuildTargetCurrent(target, in: plan)
                {
                    let message = String(localized: "Session rebuild stopped because the active computer, account, agent, or session scope changed.")
                    lastError = message
                    log.add(.cache, "rebuild: scope changed while rebuilding \(target.row.sessionId)")
                    reporting(completed, total, target.row.title, message)
                    return completed
                }
                let message = Self.sessionRebuildFailureText(failure)
                lastError = message
                log.add(.cache, "rebuild: \(target.row.sessionId) kept its cached copy (\(message))")
                reporting(completed, total, target.row.title, message)
                if case .cancelled = failure { break }
            }
        }
        return completed
    }

    /// The one staged fetch and checked commit path for one exact session row.
    ///
    /// A later verified server `contentRevision` belongs here: its source
    /// target selects `.verifiedFull(revision:)`, while a legacy row whose
    /// revision is nil keeps `.merge` and preserves local-only records.
    ///
    /// The rebuild passes its run identity, which keeps exactly that run's
    /// scope rules. The revision scheduler passes none and supplies `validity`
    /// instead: it is driven by the catalog's own exact directory identity and
    /// row token, not by a rebuild that is not running.
    private func replaceConversationStaged(
        row: SessionRow,
        in identity: SessionRebuildRunIdentity?,
        target: SessionRebuildTarget? = nil,
        validity: (@MainActor () -> Bool)? = nil,
    ) async -> ConversationSyncCoordinator.ReplacementOutcome {
        guard connection != nil,
              !isHistoricalSession(row.sessionId),
              let currentRow = hostSessions.first(where: { $0.sessionId == row.sessionId }),
              Self.sessionRebuildRowsMatchSource(currentRow, row),
              !currentRow.isSubagent
        else {
            return .preserved(.staleIdentity)
        }
        if let identity {
            guard currentSessionRebuildRunIdentity == identity else {
                return .preserved(.staleIdentity)
            }
        }

        let targetScope: SessionRebuildTargetScope
        if let target {
            guard let identity,
                  Self.sessionRebuildRowsMatchSource(target.row, row),
                  let currentScope = sessionRebuildTargetScope(for: row, in: identity),
                  currentScope == target.targetScope,
                  Self.sessionRebuildScopeId(for: currentScope) == target.scopeId
            else { return .preserved(.staleIdentity) }
            targetScope = currentScope
        } else {
            guard let currentScope = sessionRebuildTargetScope(for: row, in: identity) else {
                return .preserved(.staleIdentity)
            }
            targetScope = currentScope
        }

        let scopeId = Self.sessionRebuildScopeId(for: targetScope)
        guard let cache = sessionRebuildCache(
            for: row.sessionId,
            targetScope: targetScope,
        ) else { return .preserved(.staleIdentity) }

        let replacementIdentity = identity?.history
            ?? ConversationSyncCoordinator.RunIdentity(
                hostId: targetScope.hostId,
                invalidation: 0,
            )
        let targetIsCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self,
                  validity?() ?? true,
                  self.connection != nil,
                  !self.isHistoricalSession(row.sessionId),
                  let current = self.hostSessions.first(where: { $0.sessionId == row.sessionId }),
                  Self.sessionRebuildRowsMatchSource(current, row),
                  !current.isSubagent
            else { return false }
            if let identity {
                guard self.currentSessionRebuildRunIdentity == identity else { return false }
            }
            guard let currentScope = self.sessionRebuildTargetScope(
                for: row,
                in: identity,
            ) else { return false }
            return currentScope == targetScope
                && Self.sessionRebuildScopeId(for: currentScope) == scopeId
        }
        guard targetIsCurrent() else { return .preserved(.staleIdentity) }

        // A row that names a content revision is trusted to that exact source
        // body; a row the host could not name one for keeps the merge that
        // preserves local-only records.
        let sourceRevision = Self.verifiedContentRevision(row.contentRevision)
        let logPrefix = identity == nil ? "history revision" : "session rebuild"
        let replacement = ConversationSyncCoordinator.ReplacementOperations(
            identity: { [weak self] in
                guard let self, targetIsCurrent() else { return nil }
                return replacementIdentity
            },
            cache: cache,
            leases: conversationCacheWriteCoordinator,
            target: ConversationReplacementTarget(
                sessionId: row.sessionId,
                scopeId: scopeId,
                sourceUpdatedAt: row.updatedAt,
                sourceContentRevision: sourceRevision,
            ),
            mode: sourceRevision.map { .verifiedFull(revision: $0) } ?? .merge,
            loadPage: { [weak self] request, valid in
                guard let self else { throw CancellationError() }
                let historyValidity: ConversationSyncCoordinator.Validity = {
                    valid() && targetIsCurrent()
                }
                guard historyValidity() else { throw CancellationError() }
                let page: SessionMessagesResult
                switch request {
                case .head:
                    page = try await self.messages(
                        sessionId: row.sessionId,
                        afterSeq: .empty,
                        historyValidity: historyValidity,
                    )
                case .before(let beforeSeq):
                    page = try await self.messages(
                        sessionId: row.sessionId,
                        beforeSeq: beforeSeq,
                        afterSeq: .empty,
                        historyValidity: historyValidity,
                    )
                }
                guard historyValidity() else { throw CancellationError() }
                return page
            },
            log: { [weak self] message in
                self?.log.add(.sync, "\(logPrefix): \(message)")
            },
        )
        return await conversationSyncCoordinator.replaceConversation(using: replacement)
    }

    private nonisolated static func sessionRebuildScopeId(
        for target: SessionRebuildTargetScope,
    ) -> String {
        switch target {
        case .scoped(let scope):
            let agent = scope.agent
            return [
                agent.serverMode.rawValue,
                agent.canonicalOrigin,
                agent.accountId ?? "",
                agent.hostId,
                agent.agentId,
            ]
            .map { "\($0.utf8.count):\($0)" }
            .joined(separator: "|")
        case .direct(let directory):
            return [
                "direct",
                directory.serverMode.rawValue,
                directory.origin,
                directory.accountId ?? "",
                directory.hostId,
                directory.engine ?? "",
                String(directory.selectionGeneration),
                String(directory.directoryGeneration),
            ]
            .map { "\($0.utf8.count):\($0)" }
            .joined(separator: "|")
        }
    }

    private nonisolated static func sessionRebuildFailureText(
        _ failure: ConversationSyncCoordinator.ReplacementFailure,
    ) -> String {
        switch failure {
        case .cancelled:
            String(localized: "Session rebuild was cancelled.")
        case .staleIdentity:
            String(localized: "One session changed while it was being rebuilt. Its saved copy was kept.")
        case .pageFailed(let message):
            String(localized: "One conversation page failed to load. Its saved copy was kept. \(message)")
        case .stageFailed(let error):
            String(localized: "One conversation failed validation. Its saved copy was kept. \(String(describing: error))")
        case .commitRefused:
            String(localized: "One conversation changed before commit. Its saved copy was kept.")
        }
    }

    /// The one reload. The metadata path stays incremental; the compatibility
    /// "clear" path is now a safe full targeted rebuild.
    ///
    /// **Ask before deleting.** The phone's cached pages and session index are
    /// the only answer an operator has when the computer is unreachable, so the
    /// list read that proves this reload can replace them runs first. A
    /// computer that does not answer leaves every stored page, the index and
    /// the rows on screen exactly as they were, and the caller gets
    /// `reached == false` with the reason on ``lastError``.
    ///
    /// Neither path deletes stored pages first.
    ///
    /// - Parameter clearingIndex: compatibility name for running the full
    ///   targeted rebuild instead of the selected-session metadata refresh.
    /// - Returns: what the desktop answered.
    private func reloadSessionData(clearingIndex: Bool) async -> MetadataReload {
        if clearingIndex {
            guard await sessionRebuildPreflight() else {
                return MetadataReload(sessions: sessions.count, conversations: 0, reached: false)
            }
            guard let plan = sessionRebuildPlan() else {
                let message = String(localized: "Your computer did not answer. Your saved sessions are kept.")
                lastError = message
                connectionError = message
                return MetadataReload(sessions: sessions.count, conversations: 0, reached: false)
            }
            let completed = await rebuildConversationTargets(plan, reporting: { _, _, _, _ in })
            await persistIndex()
            await refreshLiveActivity()
            return MetadataReload(
                sessions: plan.targets.count,
                conversations: completed,
                reached: connection != nil,
            )
        }
        guard await refreshSessions(reconnectingIfNeeded: true) else {
            let message = String(localized: "Your computer did not answer. Your saved sessions are kept.")
            lastError = message
            connectionError = message
            log.add(.cache, "reload: kept the local session data; the computer did not answer")
            return MetadataReload(sessions: sessions.count, conversations: 0, reached: false)
        }
        var reloaded = 0
        if let sessionId = selectedSessionId {
            await syncConversation(for: sessionId)
            reloaded = 1
        }
        return MetadataReload(
            sessions: sessions.count,
            conversations: reloaded,
            reached: connection != nil,
        )
    }

    // MARK: - The operator's own network

    /// How long a LAN probe waits for a host that may not be there.
    ///
    /// Short on purpose. The probe is one of several, it is only ever a guess
    /// about a network, and every second it spends on an address that is not
    /// the computer is a second the refresh it precedes has not started.
    private static let lanProbeTimeout: TimeInterval = 2.5

    /// The operator asked for a refresh.
    ///
    /// Every manual refresh asks the LAN question first. The relay is the route
    /// that works from anywhere, which is exactly why a phone ends up on it and
    /// stays there: a reconnect dials whichever route worked last, and coming
    /// home does not change that by itself. The scan is best effort and silent
    /// when it finds nothing -- the read it precedes is the answer the operator
    /// actually asked for.
    func manualRefresh() async {
        let askedTheLAN = settings.values.localNetworkFirst
        let switched = await scanForLocalNetwork()
        if askedTheLAN, !switched, connection == nil, activeEndpoint?.isLocalNetwork == true {
            // The scan just probed the local address and it did not answer, and
            // there is no socket to refresh. Dial the relay first rather than
            // making the refresh below spend another direct timeout on the
            // address the scan has already ruled out.
            _ = await reconnect(preferringRelay: true)
        }
        await refreshSessions()
    }

    /// Reconnect because the operator asked for it.
    ///
    /// The same route policy as a refresh: with local-network priority on, the
    /// LAN question is asked first, and a hit *is* the reconnect -- the scan
    /// dials the address it found. With it off, the button dials the stored
    /// routes straight away, which is the fast path the transfer setting is
    /// for.
    ///
    /// - Parameter patient: whether to keep trying long enough to outlast a
    ///   phone that has lost its network.
    /// - Returns: whether a connection is now open.
    @discardableResult
    func reconnectFromUser(patient: Bool = true) async -> Bool {
        if settings.values.localNetworkFirst, await scanForLocalNetwork() {
            return true
        }
        return await reconnect(patient: patient)
    }

    /// The developer relay switch moved, so redial on the relay it changed.
    ///
    /// ``DeveloperRelay`` rewrites the relay route at dial time and leaves the
    /// stored pairing on the online relay, which means nothing moves until the
    /// next dial. Redial now, preferring the relay over a direct route: the
    /// switch only changes relay addresses, so a LAN scan or a direct attempt
    /// would answer on the route it did not move. `reconnect` keeps the current
    /// pairing, engine and selection.
    func developerRelayChanged() async {
        guard host != nil else { return }
        await reconnect(preferringRelay: true)
    }

    /// A transport switch moved, and the answer is now rather than later.
    ///
    /// The two switches are forbidding a *route*, not expressing a preference
    /// about the next reconnect, so a link that is using the route that was just
    /// switched off is closed here -- immediately, while the operator is still
    /// looking at the toggle -- and the redial that follows can only use what
    /// remains (`RoutePolicy` is what decides, in both places). Turning one on
    /// is the same news in reverse: the LAN watch starts again, and the local
    /// network is asked once so the switch feels applied rather than
    /// remembered.
    ///
    /// Called from the settings screen's own `onChange`, which is the only thing
    /// that can flip these.
    func transportPreferenceChanged() async {
        updateLanWatch()
        // Turning 局域网优先 on while the relay is carrying the socket: ask now,
        // because that is the whole point of the switch. The scan is the thing
        // that moves the pairing, and it refuses itself when the switch is off.
        if settings.localNetworkFirst, connection != nil, activeEndpoint?.isLocalNetwork != true {
            await scanForLocalNetwork()
        }
        // Twice, not once: a reconnect that was already in flight when the
        // switch moved can land on the route it forbids, and the second pass is
        // what closes that one too.
        for _ in 0..<2 {
            guard let host, let endpoint = activeEndpoint else { return }
            let allowed = RoutePolicy.allows(
                endpoint,
                localNetworkFirst: settings.localNetworkFirst,
                directConnection: settings.directConnection,
            )
            guard !allowed else { return }
            // Named by the switch that forbade it, because that is the sentence
            // an operator reads back in an export: "I turned that off, so why is
            // it still here" has to be answerable from one line.
            let switchName: String
            switch endpoint {
            case .direct: switchName = "local network first"
            case .p2p: switchName = "direct connection"
            case .relay: switchName = "relay"
            }
            log.add(
                .connection,
                "\(switchName) switched off: closing the \(Self.routeName(endpoint)) link now",
            )
            let remaining = RoutePolicy.allowed(
                host.endpoints,
                localNetworkFirst: settings.localNetworkFirst,
                directConnection: settings.directConnection,
            )
            guard !remaining.isEmpty else {
                // Nothing is left to redial: the switches now forbid every route
                // this pairing has. Drop the link (the operator asked for that)
                // and say why, rather than leaving a socket up that the settings
                // no longer allow or a screen that still calls it connected.
                eventListener?.cancel()
                interactionPoll?.cancel()
                await connection?.disconnect()
                clearConnection()
                let message = String(
                    localized: "No route is allowed: the local network and the direct connection are both off, and this pairing has no relay address. Turn one back on to reconnect.",
                )
                connectionError = message
                // A switch, not a network: the phone is what refuses to dial,
                // so the cross sits on the phone's own side.
                let topology = LinkStatus.plannedTopology(for: host)
                linkFailure = LinkStatus(
                    topology: topology,
                    connected: false,
                    broken: topology == .relay ? .phoneToRelay : .phoneToComputer,
                    label: .computerUnreachable,
                )
                phase = .failed(message)
                return
            }
            // `reconnect` disconnects first, so the socket is gone before this
            // call returns, and its route list can only contain what remains.
            await reconnect(preferringRelay: true)
        }
    }

    /// The app came back from the background.
    ///
    /// iOS freezes the process, and a socket that was fine when the screen went
    /// away can be dead by the time it comes back -- on a phone that changed
    /// networks in a pocket it usually is. The app used to keep the dead object
    /// and say "Offline" until somebody found the Reconnect button, which is the
    /// reported bug: leave the app, come back, everything is offline.
    ///
    /// So returning is a redial, not a read on the old socket -- and the redial
    /// asks the local network first, because that is where the phone usually is.
    ///
    /// The order is the operator's: **scan the LAN, and only if nothing answers
    /// start the other routes**, whose waits the launch plan owns (see
    /// ``connect(using:preferring:)``). That is
    /// cheaper than the sequential redial this used to do: a dead LAN address
    /// no longer costs its whole leash before the relay is even started.
    ///
    /// The scan after the redial is not redundant. A pairing made while the
    /// computer listened only on loopback stores the relay address and nothing
    /// else; its LAN addresses exist only in the host's own answer, and the host
    /// can only be asked over a live socket. So the *second* scan runs once there
    /// is one, and a LAN address that changed while the app slept is found there.
    func refreshAfterReturning() async {
        beginAutomaticRefresh()
        defer { endAutomaticRefresh() }
        // 1. The operator is usually back on their own Wi-Fi. A hit here has
        //    already dialled the LAN address and switched the pairing to it.
        let onLocalNetwork = await scanForLocalNetwork()
        if !onLocalNetwork, let host {
            // 2. Nothing we know answered: replace whatever socket the return
            //    inherited and race the routes the switches allow.
            // A redial is not a different computer. Keep the conversation on
            // screen through it; clearing the selection here wrote an empty
            // lastSession and made a return look like a deliberate home tap.
            disconnectCurrent(preserveSelection: true)
            if (try? await connect(using: host)) != nil {
                // 3. A socket exists now, so the host can be asked for the
                //    addresses it is listening on -- the one fact the pairing
                //    cannot know in advance.
                await scanForLocalNetwork()
            }
        }
        await refreshSessions(reconnectingIfNeeded: false)
        await refreshInteractions()
        // A return that did not get a socket back is not a handover; the card
        // describes a computer this phone cannot reach, and it goes now rather
        // than waiting for another grace period.
        if connection == nil {
            cancelLiveActivityDisconnectSweep()
            await refreshLiveActivity()
        } else {
            cancelLiveActivityDisconnectSweep()
        }
        // A return is a new link to the computer, so the home page's figures
        // are read again; in the background, so the screen is usable first.
        Task { await loadUsageOverview() }
        // The same kind of pass for the skills: the desktop may have installed
        // one while the phone was in a pocket, and the palette is one tap away.
        // Throttled and silent; a return that failed to get a socket keeps the
        // cache instead.
        Task { await syncAgentSkills(force: false) }
        if connection == nil, let host {
            await pullStash(for: host)
            await reloadStashOverlay(for: host.hostId)
        }
    }

    /// Mark an automatic pass as running, for the refresh button to draw.
    ///
    /// Paired with ``endAutomaticRefresh()`` on every path, including the
    /// cancelled ones: a counter left above zero would leave the button
    /// spinning and untappable until the app was relaunched.
    private func beginAutomaticRefresh() {
        automaticRefreshes += 1
    }

    /// Mark an automatic pass as finished.
    private func endAutomaticRefresh() {
        automaticRefreshes = max(0, automaticRefreshes - 1)
    }

    /// Try the operator's own network before the relay.
    ///
    /// Candidates are the direct address the pairing carries plus, when the
    /// host is reachable at all, every address its listener is bound to
    /// (`host.info`'s `addresses`, a plugin 0.8.5+ field). Each is probed over
    /// plain HTTP with the same unauthenticated `hello` the pairing screen uses,
    /// and the host id in the answer must match this pairing's: an address that
    /// answers as somebody else's computer is not this computer.
    ///
    /// The stored address is the one that may be stale -- it is a DHCP lease
    /// from whenever the phone was paired -- which is why the live socket is
    /// also asked what it is listening on now.
    ///
    /// - Returns: whether the scan dialled a local route and is now connected
    ///   over it.
    @discardableResult
    func scanForLocalNetwork(historyValidity: (@MainActor () -> Bool)? = nil) async -> Bool {
        guard historyValidity?() ?? true else { return false }
        // The transfer switch is the budget decision. With LAN priority off
        // there is no question to ask, and asking it would add a probe timeout
        // to every reconnect for an answer the operator said they would rather
        // not wait for. The one log line stays so the diagnosis can tell "the
        // operator turned it off" from "the scan ran and found nothing".
        guard settings.values.localNetworkFirst else {
            log.add(.connection, "LAN scan: skipped (local network priority is off)")
            return false
        }
        guard let host else { return false }
        if connection != nil, activeEndpoint?.isLocalNetwork == true {
            log.add(.connection, "LAN scan: already on the local network")
            return false
        }
        var candidates = host.endpoints.compactMap { endpoint -> String? in
            guard case .direct(let authority) = endpoint else { return nil }
            return authority
        }
        if let connection {
            // Best effort: an older host answers without `addresses`, and the
            // stored authority is still probed.
            if let info = try? await connection.call("host.info", as: HostInfo.self) {
                guard historyValidity?() ?? true else { return false }
                candidates.append(contentsOf: (info.addresses ?? []).filter { !$0.isEmpty })
            }
        }
        var seen: Set<String> = []
        let ordered = candidates.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !ordered.isEmpty else {
            log.add(.connection, "LAN scan: this pairing knows no direct address")
            return false
        }
        // Probed together rather than one after another. The addresses are
        // attempts at the same question, and on a phone that has walked out of
        // range none of them is coming: waiting for the first timeout before
        // starting the second would make a pull-to-refresh cost one timeout per
        // address. The earliest candidate that answered as this computer still
        // wins, so the order continues to decide between two working addresses.
        // The identity the socket authenticated as, not the one the pairing
        // record carries. An account pairing is written with the account's
        // device/host id (3556… on this phone), while the computer calls itself
        // 29d9… in `welcome` and `/hello`; comparing the probe's host id to the
        // stored one rejected the very address that had just answered and left
        // every LAN scan on "no local address answered".
        let hostId = welcome?.hostId ?? host.hostId
        let probe = PairingClient(transport: URLSessionHTTPTransport(timeout: Self.lanProbeTimeout))
        var answered: Set<String> = []
        await withTaskGroup(of: (authority: String, matched: Bool).self) { group in
            guard historyValidity?() ?? true else { return }
            for authority in ordered {
                group.addTask {
                    guard let answer = try? await probe.hello(authority: authority) else {
                        return (authority, false)
                    }
                    // An address that answers as somebody else's computer is
                    // not this computer, however plausible it looks.
                    return (authority, answer.hostId == hostId)
                }
            }
            for await result in group where result.matched {
                answered.insert(result.authority)
            }
        }
        guard historyValidity?() ?? true else { return false }
        log.add(.connection, "LAN scan: \(answered.count) of \(ordered.count) address(es) answered as this computer")
        guard let authority = ordered.first(where: answered.contains) else {
            log.add(.connection, "LAN scan: no local address answered")
            return false
        }
        if case .direct(let current) = activeEndpoint, current == authority {
            // The route already in use is this address and it answered: the
            // link is direct, but nothing moved. A foreground return still
            // wants its redial, so this is not a switch.
            return false
        }
        return await moveToLocalRoute(authority: authority, historyValidity: historyValidity)
    }

    /// Move the pairing to a direct address that has just answered.
    ///
    /// The credential is written first: if the dial below fails and the app is
    /// killed, the next launch must try the address that answered rather than
    /// the lease that expired. A dial that fails after a successful HTTP probe
    /// puts the previous route back -- a link that half works is not worth
    /// losing the working one for -- and the log says so.
    ///
    /// - Parameter authority: the `host:port` that answered as this computer.
    /// - Returns: whether the app is now connected over it.
    private func moveToLocalRoute(
        authority: String,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard historyValidity?() ?? true else { return false }
        // The scan is the only caller and already refuses when the switch is
        // off; this is the same question asked where the dial happens, because
        // a future caller must not be able to route around the setting.
        guard settings.values.localNetworkFirst else {
            log.add(.connection, "LAN scan: not moving to \(authority); local network first is off")
            return false
        }
        guard let host else { return false }
        let previousHost = host
        let previousEndpoint = activeEndpoint
        let previousConnection = connection
        let moved = host.moved(to: authority)
        // Open the direct candidate while the relay is still carrying traffic.
        // The old implementation closed the working socket first and then
        // dialled the LAN; a lost LAN at that moment meant a minute of
        // "connecting" instead of a stable connection. A candidate that fails
        // costs one probe and changes nothing.
        let candidate = makeConnection(host: moved, endpoint: .direct(authority: authority))
        log.add(.connection, "LAN scan: dialling \(authority) as a second socket")
        let candidateWelcome: WelcomeFrame
        do {
            candidateWelcome = try await candidate.connect()
            guard historyValidity?() ?? true else {
                await candidate.disconnect()
                return false
            }
            // A handshake proves the listener, not a usable path. Ask the
            // cheapest question on this socket before taking the relay down.
            _ = try await candidate.call("ping", as: PingResult.self)
            guard historyValidity?() ?? true else {
                await candidate.disconnect()
                return false
            }
        } catch {
            await candidate.disconnect()
            log.add(.connection, "LAN scan: \(authority) did not answer after the handshake; keeping the previous route")
            if historyValidity?() ?? true {
                self.host = previousHost
                activeEndpoint = previousEndpoint
            }
            return false
        }
        guard historyValidity?() ?? true else {
            await candidate.disconnect()
            return false
        }

        // It answered. Adopt it before closing the relay, so there is no
        // instant with neither socket: the same order every reconnect uses,
        // only without the teardown in front.
        installConnection(candidate)
        welcome = candidateWelcome
        activeEndpoint = .direct(authority: authority)
        self.host = moved
        if let index = hosts.firstIndex(where: {
            $0.credentialStorageIdentity == moved.credentialStorageIdentity
        }) {
            hosts[index] = moved
        }
        interactionPoll?.cancel()
        await startInteractionPoll()
        phase = .ready
        connectionError = nil
        linkFailure = nil
        lastError = nil
        log.add(.connection, "LAN scan: switched to the local network at \(authority)")
        try? await credentials.save(moved)
        await previousConnection?.disconnect()
        guard historyValidity?() ?? true else { return false }
        await refreshSessions(reconnectingIfNeeded: false, historyValidity: historyValidity)
        guard historyValidity?() ?? true else { return false }
        await refreshInteractions()
        return true
    }

    /// How often the app asks whether its computer is on the local network.
    ///
    /// Slow on purpose. This is not a health check -- the socket already knows
    /// whether it is alive -- it is the one question a phone cannot be told the
    /// answer to: "am I back on my own Wi-Fi". Half a minute is fast enough to
    /// feel automatic when somebody walks back into the house, and slow enough
    /// that a phone out on cellular spends almost nothing on it.
    private static let lanWatchInterval: Duration = .seconds(30)

    /// Start or stop the resident LAN watch from whether the app is on screen.
    ///
    /// The task sleeps first, so a return to the foreground does not scan twice:
    /// ``refreshAfterReturning()`` has just asked the same question. iOS freezes
    /// the process in the background, so there is nothing to keep running there.
    private func updateLanWatch() {
        guard appIsActive else {
            guard lanWatch != nil else { return }
            lanWatch?.cancel()
            lanWatch = nil
            return
        }
        guard settings.values.localNetworkFirst else {
            // Off means no probing at all, not a task that wakes every half
            // minute to decide not to. The watch exists only to notice a
            // computer that came back onto the network; with the route
            // forbidden there is nothing for it to notice.
            lanWatch?.cancel()
            lanWatch = nil
            return
        }
        guard lanWatch == nil else { return }
        log.add(.connection, "LAN watch: started, one probe every \(Self.lanWatchInterval)")
        lanWatch = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.lanWatchInterval)
                } catch {
                    // Cancellation is the stop path; there is nothing to report.
                    return
                }
                guard !Task.isCancelled, let self else { return }
                await self.lanWatchTick()
            }
        }
    }

    /// Ask the local network, on a slow clock, whether the computer is on it.
    ///
    /// The relay is the route that works from anywhere, which is exactly why a
    /// phone ends up on it and stays there: a reconnect dials whichever route
    /// worked last, and carrying the phone back into its own Wi-Fi does not
    /// change that by itself. So the app asks on a timer, and moves the pairing
    /// to the direct address the moment one answers -- which is also the moment
    /// the relay stops metering this phone's traffic.
    ///
    /// Silent by design: a scan that finds nothing changes nothing on screen and
    /// says nothing to the operator; its own log lines are the record. Nothing
    /// is asked when the answer is already known -- a direct link in use, no
    /// socket to be on the relay in the first place, or a reconnect already
    /// choosing a route -- and nothing is asked when the operator has turned
    /// local-network priority off, because that switch is their answer to this
    /// exact question.
    private func lanWatchTick() async {
        guard appIsActive, host != nil else { return }
        guard settings.values.localNetworkFirst else { return }
        guard connection != nil, !reconnecting else { return }
        guard activeEndpoint?.isLocalNetwork != true else { return }
        await scanForLocalNetwork()
    }

    /// Refresh the session list, reconnecting first when the socket is gone.
    ///
    /// Every assignment below is behind the subject the read was started for.
    /// `call` can reconnect -- which replaces the socket and can land on a
    /// different pairing entirely -- and a list read for one computer assigned after
    /// that draws that computer's sessions under another one's name. The list is the
    /// machine's, and so is the workspace set written with it.
    ///
    /// - Parameter reconnectingIfNeeded: whether a failure should be retried
    ///   over a fresh connection. The background refresh says no: a reconnect
    ///   can take the whole of the assertion, and a list read that fails
    ///   off screen is a list read for the next foreground.
    ///
    /// A refresh with no socket at all -- the computer was unreachable long enough
    /// for the connection to be torn down -- opens one before it reads. That is
    /// the recovery the list's old yellow Retry button performed by hand, and
    /// with that button gone it has to live in the refresh the operator already
    /// has: pull to refresh, and the toolbar's refresh, both land here.
    @discardableResult
    func refreshSessions(
        reconnectingIfNeeded: Bool = true,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard historyValidity?() ?? true else { return false }
        if connection == nil {
            guard reconnectingIfNeeded,
                  await reconnect(historyValidity: historyValidity),
                  historyValidity?() ?? true else { return false }
        }
        guard connection != nil, let tag = currentTag else { return false }
        do {
            guard let connection else { return false }
            let outcome = try await refreshSessionCatalog(
                on: connection,
                includeLegacyWorkspaces: true,
                historyValidity: historyValidity,
            )
            guard historyValidity?() ?? true else { return false }
            guard tag == currentTag else {
                log.add(.cache, "session catalog for \(tag.hostId) dropped, the machine changed under it")
                return false
            }
            guard case .applied(let complete) = outcome else { return false }
            // Which sessions are running is half of what the island shows. A
            // partial catalog can still carry trustworthy status rows, so update
            // the existing activity path before deciding rebuild completeness.
            await refreshLiveActivity()
            guard tag == currentTag else { return false }
            // A modern incomplete catalog is a valuable non-destructive merge
            // but not proof that a later clear-and-rebuild can reproduce every
            // session. Keep the rows and make the preflight fail closed.
            guard complete else {
                lastError = String(localized: "The computer returned only part of the session catalog.")
                return false
            }
            lastError = nil
            return true
        } catch {
            guard historyValidity?() ?? true else { return false }
            if reconnectingIfNeeded,
               await reconnect(historyValidity: historyValidity),
               historyValidity?() ?? true {
                return await refreshSessions(reconnectingIfNeeded: false, historyValidity: historyValidity)
            }
            // Reported, not fatal. The pairing is still good and most of the
            // screen is still usable; throwing the operator out to a failure
            // screen over one dropped request is a worse answer than saying so.
            // Only if this is still the machine it was asked about: a failed read
            // for a computer the operator has left is not this screen's problem.
            guard tag == currentTag else { return false }
            lastError = Self.describe(error).isEmpty ? nil : Self.describe(error)
            return false
        }
    }

    /// Run one call, reconnecting once if the socket has gone away.
    ///
    /// - Parameters:
    ///   - method: the method name.
    ///   - type: the result type.
    /// - Returns: the decoded result.
    /// - Throws: when the call fails twice.
    /// Run one call, reconnecting once if the socket has gone away.
    ///
    /// - Parameters:
    ///   - method: the method name.
    ///   - payload: the arguments, when the method takes any.
    ///   - type: the result type.
    /// - Returns: the decoded result.
    /// - Throws: when the call fails twice.
    private func call<T: Decodable & Sendable>(
        _ method: String,
        payload: JSONValue? = nil,
        as type: T.Type,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async throws -> T {
        guard historyValidity?() ?? true else { throw CancellationError() }
        guard let connection else {
            let failure = MizarError(code: "NO_CONNECTION", message: "not connected to the computer")
            logRequest(method, payload: payload, since: .now, error: failure)
            throw failure
        }
        let started = ContinuousClock.now
        do {
            let result = try await connection.call(method, payload: payload, as: type)
            guard historyValidity?() ?? true else { throw CancellationError() }
            logRequest(method, payload: payload, since: started, error: nil)
            return result
        } catch {
            guard historyValidity?() ?? true else { throw CancellationError() }
            guard Self.isAboutTheConnection(error) else {
                logRequest(method, payload: payload, since: started, error: error)
                throw error
            }
            guard await reconnect(historyValidity: historyValidity) else {
                logRequest(method, payload: payload, since: started, error: error)
                throw error
            }
            guard historyValidity?() ?? true else { throw CancellationError() }
            guard let fresh = self.connection else { throw error }
            do {
                let result = try await fresh.call(method, payload: payload, as: type)
                guard historyValidity?() ?? true else { throw CancellationError() }
                logRequest(method, payload: payload, since: started, error: nil)
                return result
            } catch {
                logRequest(method, payload: payload, since: started, error: error)
                throw error
            }
        }
    }

    /// Whether a failure is one a fresh socket could fix.
    ///
    /// The distinction this draws is between a socket that is not working and an
    /// *answer* the host chose to send over one that is. Every failure used to
    /// reconnect, so a `NOT_IMPLEMENTED` from an older host tore the connection
    /// down on every session-list refresh -- which the context figure noticed
    /// first, and which is why `refreshWorkspaces` was taken off this path by
    /// hand -- and a `WRITER_HELD` or a `RESPONSE_TOO_LARGE` did the same to a
    /// request whose answer would be identical over a brand-new socket. A
    /// reconnect is a WebSocket, a handshake and a re-subscription: real seconds
    /// on a phone, spent on nothing.
    ///
    /// A cancelled read is the other half. The screen that asked has gone away,
    /// and the app used to answer that by rebuilding the connection underneath
    /// whatever was still on screen.
    ///
    /// - Parameter error: what the call threw.
    /// - Returns: whether to reconnect and try the request again.
    private static func isAboutTheConnection(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let urlError = error as? URLError, urlError.code == .cancelled { return false }
        guard let mizar = error as? MizarError else {
            // A transport failure or a decode failure: something about this
            // socket or this frame, and worth one fresh attempt.
            return true
        }
        // The host saying "this one might work in a moment".
        if mizar.retryable { return true }
        switch mizar.known {
        // Codes that say the socket itself is finished with this device.
        case .unauthenticated, .deviceRevoked, .pairingRequired,
             .malformedFrame, .protocolVersionMismatch:
            return true
        default:
            return false
        }
    }

    /// Run one call on a connection the caller already holds, logging it.
    ///
    /// The counterpart of ``call(_:payload:as:)`` for the requests that are
    /// deliberately not retried -- presence, the catalogues, the interaction
    /// reads, the registration with the relay. Each of those has its own answer
    /// for a failure, and a reconnect underneath them would be a second attempt
    /// nobody asked for, over a link the caller is about to report on.
    ///
    /// - Parameters:
    ///   - method: the wire method.
    ///   - payload: the arguments, when there are any.
    ///   - connection: the connection to use.
    ///   - type: the result type.
    /// - Returns: the decoded result.
    /// - Throws: whatever the call threw.
    @discardableResult
    private func loggedCall<T: Decodable & Sendable>(
        _ method: String,
        payload: JSONValue? = nil,
        on connection: MizarConnection,
        as type: T.Type,
    ) async throws -> T {
        let started = ContinuousClock.now
        do {
            let result = try await connection.call(method, payload: payload, as: type)
            if self.connection === connection {
                lastHostContactAt = Date()
                refreshHostLiveness()
            }
            logRequest(method, payload: payload, since: started, error: nil)
            return result
        } catch {
            logRequest(method, payload: payload, since: started, error: error)
            throw error
        }
    }

    /// Write one host call into the activity log.
    ///
    /// The method, the *names* of its arguments, how long it took and how it
    /// ended. Never the values: prompts, answers, prompts' session text and the
    /// device token all travel in payloads, and a diagnostic archive that quoted
    /// them would be a transcript of somebody's work rather than a record of a
    /// connection. The names are what makes a failure diagnosable -- that a
    /// request carried a `beforeSeq` and no `maxMessages` is the whole answer to
    /// some questions.
    ///
    /// - Parameters:
    ///   - method: the wire method.
    ///   - payload: the arguments, when there were any.
    ///   - started: when the call began.
    ///   - error: what went wrong, or `nil` when it worked.
    private func logRequest(
        _ method: String,
        payload: JSONValue?,
        since started: ContinuousClock.Instant,
        error: (any Error)?,
    ) {
        let taken = ContinuousClock.now - started
        var arguments: [String] = []
        if case .object(let fields) = payload { arguments = Array(fields.keys) }
        let detail = RequestDetail(
            method: method,
            arguments: arguments,
            durationMs: taken / .milliseconds(1),
            outcome: error == nil ? .ok : .failed,
            errorCode: (error as? MizarError)?.code,
            errorMessage: error.flatMap { Self.describe($0).isEmpty ? nil : Self.describe($0) },
        )
        log.add(.request, detail.summary, request: detail)
    }

    /// Open a fresh connection to the current machine.
    ///
    /// The app had no way back from a dropped socket: `URLSessionWebSocketTask`
    /// does not reconnect, and every screen simply failed until the app was
    /// restarted. A phone changes networks constantly -- walking out of Wi-Fi
    /// range is enough -- so this is the common case, not an edge one.
    ///
    /// Two callers want different things from it. A call that has just failed
    /// wants one quick retry before it reports, so those paths get three fast
    /// attempts. The failure screen's button is a person asking again, and there
    /// the only honest answer is to keep trying while their network comes back:
    /// three attempts inside a second is a formality, not a retry. The device log
    /// from the phone that prompted this reads `-1009`, "not connected to the
    /// internet" -- no number of sub-second retries outlasts that.
    ///
    /// The route that was working comes first and the rest of the pairing
    /// follows it: a dropped request is asking to rebuild that socket, and a
    /// route that has actually gone away must fall through to the other one
    /// *inside this reconnect* rather than being retried until the next read.
    /// That fall-through is the fix for the reported bug -- a phone connected
    /// over the LAN kept dialling the lost local address while the relay in the
    /// same pairing was never tried.
    ///
    /// - Parameters:
    ///   - patient: whether to keep trying long enough to outlast a
    ///     phone that has lost its network.
    ///   - tryingEveryRoute: whether to start from the pairing's own order
    ///     instead of the route that worked last. A foreground return uses
    ///     this: the network may have changed while the app slept.
    ///   - preferringRelay: whether to put the relay in front. A local link
    ///     that has just died uses this -- the one thing that failure says is
    ///     that the network carrying it is gone.
    ///   - exactRoute: dial exactly this route, no fallback. A LAN scan that is
    ///     moving the pairing to a new address needs to know whether *that*
    ///     address works, not whether some other route does.
    /// - Returns: whether a connection is now open.
    @discardableResult
    func reconnect(
        patient: Bool = false,
        tryingEveryRoute: Bool = false,
        preferringRelay: Bool = false,
        over exactRoute: PairedHost.Endpoint? = nil,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard historyValidity?() ?? true else { return false }
        guard host != nil else { return connection != nil }
        if browsingOfflineAgent,
           let host,
           AgentSwitchPolicy.isAccountPairing(
               isSelfHosted: isSelfHosted,
               deviceId: host.deviceId,
               hostId: host.hostId,
               usesAccountRelay: host.baseURL.map {
                   AccountClient.isAccountHost($0)
               } == true,
           ),
           host.engine != engineScope?.rawValue {
            log.add(
                .connection,
                "reconnect: blocked offline account scope \(host.engine ?? "nil") -> "
                    + "\(engineScope?.rawValue ?? "nil")",
            )
            return false
        }

        // The failure ranking stays local to this call: it decides which
        // diagnostic the AppModel writes, while the coordinator owns when each
        // attempt starts and stops.
        var shown: RouteFailure?
        let operations = ReconnectCoordinator.Operations(
            identity: { self.currentReconnectIdentity },
            snapshot: {
                guard let host = self.host else { return nil }
                return ReconnectCoordinator.Snapshot(
                    host: host,
                    activeEndpoint: self.activeEndpoint,
                    localNetworkFirst: self.settings.localNetworkFirst,
                    directConnection: self.settings.directConnection,
                )
            },
            isConnected: { self.connection != nil },
            prepare: {
                self.eventListener?.cancel()
                self.interactionPoll?.cancel()
                let closing = self.connection
                self.clearConnection()
                await closing?.disconnect()
            },
            makeCandidate: { _, host, route in
                ReconnectSocketCandidate(
                    connection: self.makeConnection(host: host, endpoint: route),
                )
            },
            adopt: { identity, host, route, attempt, attemptCount, candidate, isCurrent in
                await self.adoptReconnect(
                    candidate,
                    identity: identity,
                    host: host,
                    route: route,
                    attempt: attempt,
                    attemptCount: attemptCount,
                    isCurrent: isCurrent,
                )
            },
            noteFailure: { context in
                let failed = RouteFailure(
                    isRelay: ReconnectPlan.isRelay(context.route),
                    address: Self.routeDescription(context.route).address,
                    error: context.error,
                )
                let message = Self.describe(failed)
                self.log.add(
                    .connection,
                    "reconnect attempt \(context.attempt + 1)/\(context.attemptCount) over "
                        + "\(Self.routeName(context.route)) failed: \(message)",
                )
                if shown == nil || Self.weight(failed) >= Self.weight(shown!) {
                    shown = failed
                }
                let reported = shown.map { Self.describe($0) } ?? message
                self.connectionError = reported.isEmpty ? nil : reported
                self.lastError = reported.isEmpty ? nil : reported
                self.linkFailure = shown.map {
                    LinkStatus.failure($0.error, authority: $0.address, isRelay: $0.isRelay)
                }
                if case .failed = self.phase, !reported.isEmpty {
                    self.phase = .failed(reported)
                }
            },
            noRoutes: { _, snapshot in
                self.log.add(
                    .connection,
                    "reconnect: no route the switches allow "
                        + "(local network first \(snapshot.localNetworkFirst ? "on" : "off"), "
                        + "direct connection \(snapshot.directConnection ? "on" : "off"))",
                )
            },
            routeName: { Self.routeName($0) },
            log: { self.log.add(.connection, $0) },
        )

        return await reconnectCoordinator.reconnect(
            patient: patient,
            tryingEveryRoute: tryingEveryRoute,
            preferringRelay: preferringRelay,
            over: exactRoute,
            historyValidity: historyValidity,
            using: operations,
        )
    }

    private func adoptReconnect(
        _ candidate: any ReconnectCoordinator.Candidate,
        identity: ReconnectCoordinator.RunIdentity,
        host: PairedHost,
        route: PairedHost.Endpoint,
        attempt: Int,
        attemptCount: Int,
        isCurrent: @escaping ReconnectCoordinator.Validity,
    ) async -> Bool {
        guard isCurrent(),
              let socket = candidate as? ReconnectSocketCandidate else {
            return false
        }

        installConnection(socket.connection)
        guard isCurrent() else {
            await discardStaleReconnect(socket)
            return false
        }

        activeEndpoint = route
        lastError = nil
        connectionError = nil
        linkFailure = nil
        log.add(.connection, "reconnected after \(attempt + 1) attempt(s)")
        await startInteractionPoll()
        phase = .ready

        if case .relay(let baseURL) = route, host.baseURL != baseURL {
            await rememberRelayBaseURL(baseURL)
            guard isCurrent() else {
                await discardStaleReconnect(socket)
                return false
            }
        }
        await syncRelayTier(validity: isCurrent)
        guard isCurrent() else {
            await discardStaleReconnect(socket)
            return false
        }
        return true
    }

    private func discardStaleReconnect(_ candidate: ReconnectSocketCandidate) async {
        if clearConnection(ifMatching: candidate.connection) {
            interactionPoll?.cancel()
            activeEndpoint = nil
            if phase == .ready {
                phase = .connecting
            }
        }
        await candidate.disconnect()
    }

    /// Fetch the page before the oldest one held, and fold it in.
    ///
    /// What scrolling to the top of a conversation asks for. The host pages by
    /// `beforeSeq`, so the position to ask for is the oldest log entry the phone
    /// already has -- and when it has none, there is nothing to page from.
    ///
    /// - Parameter sessionId: the session to extend.
    /// - Returns: how many new items arrived, `0` when the host was asked and
    ///   has nothing older, or `nil` when the question could not be asked at
    ///   all. The caller must not treat `nil` as the end of the conversation:
    ///   every early exit here is a condition that can clear on its own.
    @discardableResult
    func loadOlder(
        sessionId: String,
        force: Bool = false,
        cache suppliedCache: (any ConversationCache)? = nil,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Int? {
        guard historyValidity?() ?? true else { return nil }
        guard !isHistoricalSession(sessionId) else { return nil }
        guard connection != nil else { return nil }
        guard let cache = suppliedCache ?? conversationCache(for: sessionId),
              let cached = await cache.load(sessionId: sessionId),
              let before = cached.historyCursor ?? cached.oldestSeq
        else { return nil }
        guard historyValidity?() ?? true else { return nil }
        // Nothing older to ask for. Without this the scroll-to-top would fire a
        // request on every appearance for a page that cannot change. This one is
        // definitive: the host said so, not a transient failure of ours.
        // `force` exists for a manual refresh after a compaction: the stored
        // `hasMore` was written by an older host that answered from a short
        // cache, and only a read can replace that stale false with the truth.
        guard cached.hasMore || force else { return 0 }
        // The revision this request is being made under. Captured before the
        // round trip: if a verified replacement lands while the page is in
        // flight, this page is from before it, and the atomic write below sees
        // a different token and drops it.
        let baseline = Self.literalRevision(cached.contentRevision)

        do {
            let result = try await messages(
                sessionId: sessionId,
                beforeSeq: before,
                historyValidity: historyValidity,
            )
            guard historyValidity?() ?? true else { return nil }
            let fresh = result.conversationItems()
            // The host answers with the tail before `beforeSeq`, so the same
            // raw cursor coming back means there is nothing further; stopping
            // is what keeps a scroll at the top from looping.
            //
            // The visible cursor is deliberately not used here. A page can
            // project to no visible item while still moving the raw cursor
            // backwards; that is progress, not the end of history.
            // The host's own cursor when it sent one; otherwise the oldest
            // event on the page. A fixture (and an older plugin) omits
            // `oldestRawSeq` while the records still carry `seq`. Treating
            // that omission as "nothing older" dropped the page, so the next
            // session never showed the history the host had just returned.
            let reached = result.oldestRawSeq ?? result.oldestSeq
            if reached == nil || reached == before { return 0 }

            // Folded in as one step, so a reload landing at the same moment
            // cannot have its write undone by this one.
            guard historyValidity?() ?? true else { return nil }
            let admission = PageAdmission()
            let stored = await cache.update(sessionId: sessionId) { current in
                // `current` rather than the `cached` read before the request:
                // that one is several round trips old by now, and anything the
                // time it took fetched would be thrown away.
                guard let current else {
                    // Nothing is stored now, so there is no revision to defend.
                    // Fold into the copy read before the request, as before.
                    return Self.folded(older: result, into: cached, sessionId: sessionId)
                }
                guard let admitted = Self.adoptingOlderPage(
                    result,
                    into: current,
                    baseline: baseline,
                    sessionId: sessionId,
                ) else {
                    admission.refuse()
                    return current
                }
                return admitted
            }
            guard historyValidity?() ?? true else { return nil }
            guard !admission.isRefused else {
                log.add(
                    .cache,
                    "session \(sessionId): dropped an older page read before the verified revision",
                )
                return nil
            }
            lastError = nil
            log.add(
                .cache,
                "session \(sessionId): paged back, \(stored.items.count) items now held",
            )
            let added = stored.items.count - cached.items.count
            // Returning zero for a tool-only page made `backfillHistory` stop
            // before the user prompt several pages back. The raw cursor moving
            // is what says there is more to read.
            return added > 0 ? added : 1
        } catch {
            guard historyValidity?() ?? true else { return nil }
            let message = Self.describe(error, authority: host?.authority ?? host?.baseURL)
            if !message.isEmpty { lastError = message }
            return nil
        }
    }

    /// A manual refresh also walks one page back when the cache has no
    /// compaction marker yet.
    ///
    /// `hasMore` can be a stale false written after a short cached page from an
    /// older host. A forced read is the only way to replace it and reach the
    /// `command/done` divider. One page is enough for the usual case: the
    /// compaction command sits immediately before the current history cursor.
    ///
    /// - Parameter sessionId: the conversation on screen.
    /// - Returns: whether the cache changed.
    @discardableResult
    func refreshCompactionHistory(for sessionId: String) async -> Bool {
        guard let cache = conversationCache(for: sessionId),
              let cached = await cache.load(sessionId: sessionId),
              !cached.items.contains(where: { item in
                  if case .notice(_, let text, _) = item {
                      return ConversationNoticeClassifier.kind(of: text) == .compacted
                          || text.lowercased().contains("compacted")
                          || text.contains("压缩")
                  }
                  return false
              }),
              let before = cached.historyCursor ?? cached.oldestSeq,
              before > 0
        else { return false }
        guard let changed = await loadOlder(
            sessionId: sessionId,
            force: true,
            cache: cache,
        ) else { return false }
        return changed > 0
    }

    /// Fold a page fetched with `beforeSeq` into a stored conversation.
    ///
    /// Backwards pages are read by two callers that must agree on what they
    /// mean: the operator scrolling up (``loadOlder(sessionId:)``) and the
    /// repair that fills a window a forward read stepped over
    /// (``repairStaleRunningTurns(for:)``). They differ only in where the page
    /// starts, so the fold is one rule with one home.
    ///
    /// The delivery cursor is **carried forward untouched**: older records
    /// cannot raise the highest position this phone has been given, and moving
    /// it would make the next forward read skip whatever lies between. The
    /// page's cut and `hasMore` describe the older end, which is this page's
    /// whole subject.
    ///
    /// The revision is the admission. A page read before a verified replacement
    /// echoes the older token; folding it in would restore corrected same-id
    /// rows to their stale text while carrying the verified marker, so the
    /// corruption would look verified. Refusing returns `known` byte for byte:
    /// no item, turn, cursor, stat or marker changes.
    ///
    /// - Parameters:
    ///   - page: one page the host returned for `beforeSeq`.
    ///   - known: what the phone holds for the session.
    ///   - baseline: the revision the cache held before the page was requested,
    ///     when one was held.
    ///   - sessionId: the session the page belongs to.
    /// - Returns: the conversation with the page folded in, or `known` unchanged
    ///   when the page was read before the revision this copy was verified at.
    nonisolated static func folding(
        older page: SessionMessagesResult,
        into known: CachedConversation,
        baseline: String? = nil,
        sessionId: String,
    ) -> CachedConversation {
        adoptingOlderPage(
            page,
            into: known,
            baseline: baseline,
            sessionId: sessionId,
        ) ?? known
    }

    /// Fold an older page in, or `nil` when the whole page must be dropped.
    ///
    /// `nil` is the caller's "no progress": ``loadOlder(sessionId:force:cache:historyValidity:)``
    /// returns `nil` for it, and backfill therefore stops instead of claiming a
    /// page it did not take.
    ///
    /// - Parameters:
    ///   - page: one page the host returned for `beforeSeq`.
    ///   - known: the stored copy the deciding write read.
    ///   - baseline: the revision held before the request, when one was held.
    ///   - sessionId: the session the page belongs to.
    /// - Returns: the conversation to store, or `nil` when the page was refused.
    nonisolated static func adoptingOlderPage(
        _ page: SessionMessagesResult,
        into known: CachedConversation,
        baseline: String?,
        sessionId: String,
    ) -> CachedConversation? {
        switch pageVerdict(page, over: known, baseline: baseline) {
        case .refused:
            return nil
        case .fresh:
            return folded(older: page, into: known, sessionId: sessionId)
        case .unknown:
            return folded(
                older: page,
                into: known,
                sessionId: sessionId,
                preservingKnownItems: true,
            )
        }
    }

    /// The merge itself, once the page has been admitted.
    ///
    /// - Parameter preservingKnownItems: `true` for a page that echoes no
    ///   revision: its same-id items cannot win, only ids the cache lacks are
    ///   added.
    private nonisolated static func folded(
        older page: SessionMessagesResult,
        into known: CachedConversation,
        sessionId: String,
        preservingKnownItems: Bool = false,
    ) -> CachedConversation {
        let fresh = page.conversationItems()
        return CachedConversation(
            sessionId: sessionId,
            items: preservingKnownItems
                ? mergingUnknownEcho(cached: known.items, fresh: fresh)
                : mergeConversations(cached: known.items, fresh: fresh),
            throughSeq: known.throughSeq,
            hasMore: page.hasMore,
            turns: preservingKnownItems
                ? mergeTurns(
                    cached: known.turns ?? [],
                    fresh: page.conversationTurns(),
                    preservingKnownItems: true,
                )
                : mergeTurns(cached: known.turns ?? [], fresh: page.conversationTurns()),
            oldestSeq: [known.oldestSeq, page.oldestSeq].compactMap { $0 }.min(),
            historyCursor: [known.historyCursor, page.oldestRawSeq ?? page.oldestSeq]
                .compactMap { $0 }
                .min(),
            stats: statsFrame(carrying: page.context, over: known.stats),
            deliveredSeq: known.deliveredSeq,
            contentRevision: known.contentRevision,
            narratives: NarrativeFlow.union(known.narratives, page.narratives),
            provenance: page.provenance ?? known.provenance,
            seqPrecisionFixed: known.seqPrecisionFixed,
        )
    }

    /// The stored usage frame with a page's context figure folded in.
    ///
    /// The page carries the context window and its breakdown on every refresh,
    /// full and incremental alike (see ``SessionMessagesResult/context``), and
    /// the composer reads the figure from the cached frame -- so the page's
    /// figure has to land there or it is thrown away with the reply.
    ///
    /// The rest of the frame is the previous one, field for field: a page says
    /// nothing about token usage, title or model, and replacing it with a frame
    /// that only carries `context` would blank the figures the screen already
    /// had. A page without a figure (an older plugin) leaves the frame alone:
    /// absent is unknown, not zero.
    ///
    /// - Parameters:
    ///   - context: the context figure the page carried, when it carried one.
    ///   - previous: the frame the cache already held.
    /// - Returns: the frame to store, or `nil` when there is nothing to store.
    private nonisolated static func statsFrame(
        carrying context: ContextPressure?,
        over previous: SessionStatsFrame?,
    ) -> SessionStatsFrame? {
        guard let context else { return previous }
        return SessionStatsFrame(context: context).merging(previous)
    }

    /// Read a session's conversation from the phone's own storage.
    ///
    /// - Parameter sessionId: the session.
    /// - Returns: the cached conversation, or `nil` when none is stored.
    func cachedConversation(for sessionId: String) async -> CachedConversation? {
        await loadScopedConversation(sessionId)
    }

    // MARK: - Trusted content revisions

    /// One exact body re-stage: this directory, this session, this revision.
    ///
    /// The revision is part of the identity on purpose. A newer token is a
    /// different piece of work, not a retry of the older one, so a task still
    /// staging revision A can never swallow revision B.
    private struct ContentRevisionSyncKey: Hashable, Sendable {
        let directory: SessionDirectoryIdentity
        let sessionId: String
        let revision: String
    }

    /// How many revision re-stages may run at once.
    ///
    /// Three: each one is a whole conversation of pages, and this runs behind
    /// the catalog, not on a screen the operator is waiting for.
    private static let contentRevisionSyncConcurrency = 3

    /// The directory whose tokens are in ``observedContentRevisionTokens``.
    @ObservationIgnored private var contentRevisionSyncDirectory: SessionDirectoryIdentity?
    /// The last catalog token each active session showed in this scope, so a
    /// tick that changed nothing schedules nothing.
    @ObservationIgnored private var observedContentRevisionTokens: [String: String] = [:]
    /// Bodies a catalog answer asked for and no checked commit has proven yet.
    @ObservationIgnored private var pendingContentRevisionSyncs: Set<ContentRevisionSyncKey> = []
    /// Pending keys in discovery order, so the pump has a stable queue.
    @ObservationIgnored private var contentRevisionSyncOrder: [ContentRevisionSyncKey] = []
    /// Keys currently staging. A second schedule for one of these coalesces.
    @ObservationIgnored private var activeContentRevisionSyncs: Set<ContentRevisionSyncKey> = []
    @ObservationIgnored private var isDrainingContentRevisionSyncs = false

    /// A revision is a token only when it has text. Whitespace is the host
    /// saying "no revision", never a revision of blanks.
    private nonisolated static func verifiedContentRevision(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Whether a returned page may be folded into what the cache holds now, and
    /// how much of it may win.
    ///
    /// Three answers, and each is load-bearing:
    ///
    /// - A stored token with a page that names the same token: the page belongs
    ///   to the revision this cache was verified at, so it is folded in with the
    ///   ordinary fresh-wins merge, whichever revision the request started from.
    /// - A stored token with a page that names a different one: the page was
    ///   read before a verified replacement, and folding it in would restore
    ///   corrected same-id rows to their stale text while the verified marker
    ///   kept saying the result is trustworthy. Refused whole.
    /// - A stored token with a page that names nothing: an older host, or a read
    ///   with no revision to echo. It is admitted only when the token captured
    ///   before the request is still the stored one -- otherwise it is exactly
    ///   the stale page above, just quieter. An admitted nil echo still cannot
    ///   prove it is newer than a verified copy, so it only contributes item ids
    ///   the cache does not already hold.
    ///
    /// No stored token is an older host, or a cache no verified commit has
    /// touched: there is no proven revision to defend, so every page is admitted
    /// with the legacy fresh-wins merge.
    ///
    /// Matching is literal. The only normalisation is trimming to decide whether
    /// a value names a revision at all: tokens are compared as strings, with no
    /// case folding and no other rewriting.
    ///
    /// - Parameters:
    ///   - page: the page the host returned.
    ///   - known: the stored copy the deciding write read, never an older one.
    ///   - baseline: the token the request started from, when one was held.
    /// - Returns: the merge rule the page earns.
    private nonisolated static func pageVerdict(
        _ page: SessionMessagesResult,
        over known: CachedConversation?,
        baseline: String?,
    ) -> PageRevisionVerdict {
        guard let current = literalRevision(known?.contentRevision) else { return .fresh }
        guard let echoed = literalRevision(page.contentRevision) else {
            return literalRevision(baseline) == current ? .unknown : .refused
        }
        return echoed == current ? .fresh : .refused
    }

    /// A revision token with whitespace removed from the decision, not the value.
    ///
    /// `nil` (or all whitespace) means the host named no revision. Anything with
    /// text is returned byte for byte, so two tokens are equal only when they
    /// are the same string.
    private nonisolated static func literalRevision(_ value: String?) -> String? {
        guard let value,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return value
    }

    /// How a page stands against the verified revision stored now.
    private enum PageRevisionVerdict: Sendable, Equatable {
        /// Fold in with the ordinary fresh-wins merge.
        case fresh
        /// Fold in only the item ids the cache does not already hold.
        case unknown
        /// Drop the whole page; nothing it carries may change.
        case refused
    }

    /// Fold a page that echoes no revision without letting it overwrite proof.
    ///
    /// The cache's same-id value wins: an echoed copy cannot demonstrate it is
    /// newer than the verified one, so only ids the phone does not already hold
    /// are appended. Turns still use ``mergeTurns(cached:fresh:)``: a turn is a
    /// union by id, and a still-open turn may legitimately gain events from a
    /// page even when its items are held back.
    private nonisolated static func mergingUnknownEcho(
        cached: [ConversationItem],
        fresh: [ConversationItem],
    ) -> [ConversationItem] {
        var byId: [String: ConversationItem] = [:]
        for item in cached { byId[item.id] = item }
        for item in fresh where byId[item.id] == nil { byId[item.id] = item }
        return byId.values.sorted(by: ConversationItem.precedes)
    }

    /// Records one page's refusal from inside a synchronous cache transform.
    ///
    /// The transform cannot return a decision beside its value, and a captured
    /// mutable `var` is not sendable. The lock makes the hand-off honest: the
    /// transform runs once, and the caller reads this after its `await`.
    private final class PageAdmission: @unchecked Sendable {
        private let lock = NSLock()
        private var refused = false

        var isRefused: Bool {
            lock.lock()
            defer { lock.unlock() }
            return refused
        }

        func refuse() {
            lock.lock()
            refused = true
            lock.unlock()
        }
    }

    /// Schedule the body re-stages one checked catalog write proves.
    ///
    /// Called only for an answer that is already adopted and sequenced, so the
    /// rows and the identity are the ones this phone will actually draw. The
    /// first answer for a scope enqueues every nonblank token it carries --
    /// that is how a cold launch discovers revisions the directory already
    /// persisted, including an answer whose delta added no rows.
    ///
    /// - Parameters:
    ///   - directory: the exact directory identity of the committed answer.
    ///   - activeRows: the active rows adopted from it.
    private func scheduleContentRevisionSyncs(
        directory: SessionDirectoryIdentity,
        activeRows: [SessionRow],
    ) {
        // A different directory is a different world. Nothing queued for the
        // old one may read this one's bodies, and its tokens say nothing here.
        if contentRevisionSyncDirectory != directory {
            contentRevisionSyncDirectory = directory
            observedContentRevisionTokens.removeAll()
            pendingContentRevisionSyncs.removeAll()
            contentRevisionSyncOrder.removeAll()
            // A proof belongs to the directory it was read in. Keeping it
            // across a switch would let the next directory's page draw it.
            contentRevisionCompletions.removeAll()
        }
        let previous = observedContentRevisionTokens
        let firstObservation = previous.isEmpty
        var observed = previous
        var live: Set<String> = []
        for row in activeRows where !row.isSubagent {
            live.insert(row.sessionId)
            guard let revision = Self.verifiedContentRevision(row.contentRevision) else {
                observed.removeValue(forKey: row.sessionId)
                continue
            }
            let changed = firstObservation || observed[row.sessionId] != revision
            observed[row.sessionId] = revision
            guard changed else { continue }
            let key = ContentRevisionSyncKey(
                directory: directory,
                sessionId: row.sessionId,
                revision: revision,
            )
            // Already staging this exact triple: the refresh coalesces into it.
            guard !activeContentRevisionSyncs.contains(key) else { continue }
            if pendingContentRevisionSyncs.insert(key).inserted {
                contentRevisionSyncOrder.append(key)
            }
        }
        observed = observed.filter { live.contains($0.key) }
        observedContentRevisionTokens = observed
        // A failed or conflicted attempt stays pending. It is not a token
        // change, so the loop above cannot reach it; this same-scope refresh is
        // its next chance.
        var queued = Set(contentRevisionSyncOrder)
        for key in pendingContentRevisionSyncs.sorted(by: {
            ($0.sessionId, $0.revision) < ($1.sessionId, $1.revision)
        }) {
            guard key.directory == directory,
                  !queued.contains(key),
                  !activeContentRevisionSyncs.contains(key)
            else { continue }
            contentRevisionSyncOrder.append(key)
            queued.insert(key)
        }
        startContentRevisionSyncsIfNeeded()
    }

    private func startContentRevisionSyncsIfNeeded() {
        guard !isDrainingContentRevisionSyncs, !contentRevisionSyncOrder.isEmpty else {
            return
        }
        isDrainingContentRevisionSyncs = true
        Task { [weak self] in
            guard let self else { return }
            await self.drainContentRevisionSyncs()
            self.isDrainingContentRevisionSyncs = false
            // A catalog answer can land while the last task finishes. Its queue
            // entry must not wait for the next answer.
            self.startContentRevisionSyncsIfNeeded()
        }
    }

    private func drainContentRevisionSyncs() async {
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            while !Task.isCancelled {
                if running >= Self.contentRevisionSyncConcurrency {
                    _ = await group.next()
                    running -= 1
                    continue
                }
                guard let key = nextContentRevisionSync() else {
                    guard running > 0 else { break }
                    _ = await group.next()
                    running -= 1
                    continue
                }
                activeContentRevisionSyncs.insert(key)
                group.addTask { [weak self] in
                    guard let self else { return }
                    await self.runContentRevisionSync(key)
                }
                running += 1
            }
        }
    }

    private func nextContentRevisionSync() -> ContentRevisionSyncKey? {
        while !contentRevisionSyncOrder.isEmpty {
            let key = contentRevisionSyncOrder.removeFirst()
            guard pendingContentRevisionSyncs.contains(key),
                  !activeContentRevisionSyncs.contains(key)
            else { continue }
            return key
        }
        return nil
    }

    /// Re-stage one body for one exact catalog revision.
    ///
    /// The directory identity and the row token are checked before any blob is
    /// read and again after every await, so a task that outlives its catalog
    /// answer discards itself instead of writing a body from another scope.
    private func runContentRevisionSync(_ key: ContentRevisionSyncKey) async {
        defer { activeContentRevisionSyncs.remove(key) }
        guard pendingContentRevisionSyncs.contains(key),
              contentRevisionSyncRow(for: key) != nil,
              let cache = conversationCache(for: key.sessionId)
        else {
            pendingContentRevisionSyncs.remove(key)
            return
        }
        guard let cached = await cache.load(sessionId: key.sessionId) else {
            // The row is active but this phone has no body for it yet. Keep the
            // token queued: a later catalog refresh re-stages it once the
            // ordinary history pass has persisted a body.
            return
        }
        guard pendingContentRevisionSyncs.contains(key),
              let currentRow = contentRevisionSyncRow(for: key)
        else {
            pendingContentRevisionSyncs.remove(key)
            return
        }
        guard !cached.items.isEmpty || cached.throughSeq != nil else { return }
        guard cached.contentRevision != key.revision else {
            // An earlier pass already proved this exact revision into the body;
            // there is nothing to fetch, and the visible page can draw it from
            // the local copy alone.
            pendingContentRevisionSyncs.remove(key)
            publishContentRevisionCompletion(for: key)
            return
        }
        _ = await replaceConversationStaged(
            row: currentRow,
            in: nil,
            validity: { [weak self] in self?.contentRevisionSyncRow(for: key) != nil },
        )
        // Only the body itself can prove the step: reload what the checked
        // commit left on disk and believe its revision, not the outcome value.
        guard pendingContentRevisionSyncs.contains(key),
              let persisted = await cache.load(sessionId: key.sessionId),
              persisted.contentRevision == key.revision
        else { return }
        pendingContentRevisionSyncs.remove(key)
        publishContentRevisionCompletion(for: key)
        log.add(
            .sync,
            "history revision: session \(key.sessionId) verified at its catalog revision",
        )
    }

    /// The active row for this key, when the catalog still says exactly what
    /// the task was scheduled for.
    private func contentRevisionSyncRow(
        for key: ContentRevisionSyncKey,
    ) -> SessionRow? {
        guard sessionDirectoryIdentity(for: key.directory.hostId) == key.directory,
              !isHistoricalSession(key.sessionId),
              let row = hostSessions.first(where: { $0.sessionId == key.sessionId }),
              !row.isSubagent,
              Self.verifiedContentRevision(row.contentRevision) == key.revision
        else { return nil }
        return row
    }

    // MARK: - Proven content revisions

    /// A durable proof that one session's stored body carries one exact
    /// catalog revision.
    ///
    /// `sequence` makes two proofs of the same revision distinct: a body that
    /// was corrected to a token the page already drew still has to be read
    /// back, and the page watches this value rather than the revision string.
    struct ContentRevisionCompletion: Equatable, Sendable {
        let revision: String
        let sequence: UInt64
    }

    /// The exact directory and session a completion belongs to.
    private struct ContentRevisionCompletionKey: Hashable, Sendable {
        let directory: SessionDirectoryIdentity
        let sessionId: String
    }

    /// Proofs read back from the durable body cache, for the directory whose
    /// catalog was last adopted.
    ///
    /// Observable on purpose: this is the only thing a visible page watches to
    /// learn that a corrected body can be drawn without a request. It is
    /// cleared with the scope in ``scheduleContentRevisionSyncs(directory:activeRows:)``,
    /// and a lookup is answered only for the adopted directory, so a proof from
    /// another host, account or agent cannot refresh the wrong page.
    private var contentRevisionCompletions: [ContentRevisionCompletionKey: ContentRevisionCompletion] = [:]
    /// Monotonic order of published proofs. Never reset: a proof left over from
    /// another directory must not compare equal to a later one.
    @ObservationIgnored private var contentRevisionCompletionSequence: UInt64 = 0

    /// The durable correction proven for one session in the adopted directory.
    ///
    /// Reading this from a view registers the observation; a session from
    /// another directory simply has no completion to return.
    ///
    /// - Parameter sessionId: the session whose page is asking.
    /// - Returns: the proven revision and its sequence, or `nil`.
    func contentRevisionCompletion(for sessionId: String) -> ContentRevisionCompletion? {
        // Read once even before a directory or a proof exists. A page that
        // asked during launch must observe the later catalog commit and the
        // first proof, or it would never be told when the durable correction
        // finally lands.
        let completions = contentRevisionCompletions
        guard let directory = contentRevisionSyncDirectory,
              sessionDirectoryIdentity(for: directory.hostId) == directory
        else { return nil }
        return completions[
            ContentRevisionCompletionKey(directory: directory, sessionId: sessionId)
        ]
    }

    /// Publish a completion only for the exact directory and row still adopted.
    ///
    /// The checks repeat after the staging awaits because a catalog answer may
    /// have replaced either one while the body was being read or written.
    ///
    /// - Parameter key: the exact revision whose marker was read back.
    private func publishContentRevisionCompletion(for key: ContentRevisionSyncKey) {
        guard key.directory == contentRevisionSyncDirectory,
              contentRevisionSyncRow(for: key) != nil
        else { return }
        contentRevisionCompletionSequence &+= 1
        contentRevisionCompletions[
            ContentRevisionCompletionKey(directory: key.directory, sessionId: key.sessionId)
        ] = ContentRevisionCompletion(
            revision: key.revision,
            sequence: contentRevisionCompletionSequence,
        )
    }

    /// How many conversation pages a history sync may have in flight.
    ///
    /// Six, not sixty. The bound is what keeps a fan-out from turning one
    /// operator's refresh into a burst the relay or the computer has to queue:
    /// each request becomes a frame on one socket and a task on the host, and
    /// the host answers each by reading a page of a log. Six keeps the round
    /// trip overlapped (the point) while the link still carries the desktop's
    /// own traffic and a page's bytes arrive before the next six are asked for.
    /// The relay's per-frame request bucket no longer prices these frames --
    /// only the day's bytes do -- so this is a courtesy bound, not a limit.
    private static let conversationFetchConcurrency = 6

    /// What a session's cache says the next read should ask for.
    ///
    /// Extracted so the history sync's batch and the single read in
    /// ``syncConversation(for:page:)`` cannot disagree about what "what this
    /// phone already holds" means. Three answers, and each is load-bearing:
    /// a position to read after, an explicit "nothing here" for a reinstalled
    /// phone, and no claim at all for a cache written before positions existed.
    ///
    /// - Parameter known: the cached conversation, when one is stored.
    /// - Returns: the cursor to send.
    private static func nextCursor(for known: CachedConversation?) -> SessionMessagesCursor {
        .resolving(known)
    }

    /// Sync every session's history to this phone.
    ///
    /// Run on first pairing and from the refresh button. Paging rather than
    /// asking for everything at once: a page that does not arrive costs the
    /// freshness of one screen, which is the lesson the two-megabyte page
    /// taught.
    func syncAllConversations() async {
        let scopedConversations = conversationCacheForCurrentAgent()
        let operations = ConversationSyncCoordinator.Operations(
            identity: { [weak self] in self?.currentHistorySyncIdentity },
            initialTotal: { [weak self] in self?.sessions.count ?? 0 },
            isConnected: { [weak self] in self?.connection != nil },
            preflight: { [weak self] identity in
                guard let self, self.historySyncIsCurrent(identity) else { return .stale }
                await self.scanForLocalNetwork(historyValidity: { self.historySyncIsCurrent(identity) })
                guard !Task.isCancelled, self.historySyncIsCurrent(identity) else { return .stale }
                await self.refreshSessions(historyValidity: { self.historySyncIsCurrent(identity) })
                guard !Task.isCancelled, self.historySyncIsCurrent(identity) else { return .stale }
                guard self.connection != nil else {
                    return .disconnected(self.connectionError ?? self.lastError ?? "Not connected to the computer.")
                }
                guard !self.sessions.isEmpty else {
                    return .empty(self.connectionError ?? self.lastError ?? "The computer listed no sessions.")
                }
                return .ready(self.sessions)
            },
            load: { sessionId in
                guard !Task.isCancelled else { return nil }
                return await scopedConversations?.load(sessionId: sessionId)
            },
            nextCursor: Self.nextCursor(for:),
            batch: { [weak self] identity, entries in
                guard let self else { return .failed("not connected") }
                return await self.requestSyncBatch(entries, historyValidity: {
                    self.historySyncIsCurrent(identity)
                })
            },
            fallback: { [weak self] identity, entries in
                guard let self, !Task.isCancelled, self.historySyncIsCurrent(identity),
                      let connection = self.connection else { return [:] }
                return await self.fetchConversationPages(entries, over: connection, historyValidity: {
                    !Task.isCancelled && self.historySyncIsCurrent(identity)
                })
            },
            applyPage: { [weak self] entry, page, valid in
                guard let self, valid() else { return }
                await self.applySyncedPage(page, for: entry, historyValidity: valid)
            },
            markUnchanged: { [weak self] entry, valid in
                guard let self, valid() else { return }
                await self.markConversationSynced(
                    entry.session.sessionId,
                    updatedAt: entry.session.updatedAt,
                    historyValidity: valid,
                )
            },
            finish: { [weak self] identity, valid in
                guard let self, valid() else { return nil }
                await self.persistIndex()
                guard valid() else { return nil }
                await self.refreshLiveActivity()
                guard valid() else { return nil }
                return self.connectionError ?? self.lastError
            },
            log: { [weak self] message in self?.log.add(.sync, message) },
        )
        await conversationSyncCoordinator.sync(using: operations)
    }

    /// Fetch one window of conversation pages at once.
    ///
    /// The requests are built from the same payload helper the serial read uses,
    /// then issued through ``MizarConnection/requestAll(_:concurrency:)`` so the
    /// round trips overlap. A page that failed is simply absent from the result:
    /// the caller's serial fold then retries it through the path that knows how
    /// to reconnect, which is better than one failed session discarding the
    /// window.
    ///
    /// - Parameters:
    ///   - entries: the sessions in this window, with the cursor each needs.
    ///   - connection: the socket to ask. Read per window by the caller.
    /// - Returns: the pages that arrived, keyed by session id.
    private func fetchConversationPages(
        _ entries: [ConversationSyncCoordinator.Entry],
        over connection: MizarConnection,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> [String: SessionMessagesResult] {
        guard historyValidity?() ?? true else { return [:] }
        let requests = entries.map { entry in
            (
                id: entry.session.sessionId,
                method: "session.messages",
                payload: JSONValue.object(
                    messagesFields(
                        sessionId: entry.session.sessionId,
                        afterSeq: entry.cursor,
                        maxMessages: 200,
                    ),
                ),
            )
        }
        let outcomes = await connection.requestAll(
            requests,
            concurrency: Self.conversationFetchConcurrency,
        )
        guard historyValidity?() ?? true else { return [:] }
        var pages: [String: SessionMessagesResult] = [:]
        pages.reserveCapacity(outcomes.count)
        for (sessionId, outcome) in outcomes {
            switch outcome {
            case .value(let value):
                guard let value, let page = try? value.decoded(as: SessionMessagesResult.self) else {
                    continue
                }
                pages[sessionId] = page
            case .failure(let error):
                log.add(.sync, "history sync: \(sessionId) fetch failed: \(error.message)")
            }
        }
        return pages
    }

    /// Ask the host for a whole window of conversation pages in one frame.
    ///
    /// - Parameters:
    ///   - entries: the sessions in this window, each with the cursor its cache
    ///     justified and the instant that cache actually covers.
    ///   - connection: the socket to ask.
    /// - Returns: the answer, or why there is none.
    private func requestSyncBatch(
        _ entries: [ConversationSyncCoordinator.Entry],
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> ConversationSyncCoordinator.Batch {
        guard historyValidity?() ?? true else { return .failed("history pass expired") }
        var items: [JSONValue] = []
        items.reserveCapacity(entries.count)
        for entry in entries {
            // The same payload the single read builds, plus the coverage
            // instant the host's skip decision needs.
            var fields = messagesFields(
                sessionId: entry.session.sessionId,
                afterSeq: entry.cursor,
                maxMessages: 200,
            )
            fields["updatedAt"] = .number(entry.coveredAt)
            items.append(.object(fields))
        }
        do {
            let result = try await call(
                "session.sync",
                payload: .object([
                    "items": .array(items),
                    // Under the relay's 900 KiB frame cap; the host also clamps
                    // this, so a client that asks for more does not get a frame
                    // the phone would drop.
                    "maxBytes": .number(Double(ConversationSyncCoordinator.maxBytes)),
                    "maxItems": .number(Double(ConversationSyncCoordinator.windowSize)),
                ]),
                as: SessionSyncResult.self,
                historyValidity: historyValidity,
            )
            return .answered(result)
        } catch let error as MizarError where error.code == "NOT_IMPLEMENTED" {
            return .unsupported
        } catch {
            return .failed(Self.describe(error, authority: host?.authority ?? host?.baseURL))
        }
    }

    /// Merge one page into the cache and record that the row instant is covered.
    ///
    /// - Parameters:
    ///   - page: the page, or `nil` to read it one request at a time.
    ///   - entry: the row and cursor this session was asked with.
    /// - Returns: whether the read landed (and the watermark advanced).
    @discardableResult
    private func applySyncedPage(
        _ page: SessionMessagesResult?,
        for entry: ConversationSyncCoordinator.Entry,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard historyValidity?() ?? true else { return false }
        let synced = await syncConversation(
            for: entry.session.sessionId,
            page: page,
            delta: entry.cursor.isDelta,
            baseline: entry.baselineRevision,
            historyValidity: historyValidity,
        )
        guard historyValidity?() ?? true else { return false }
        // The title rides on the session row now. `adoptTitles` already took it
        // from the fresh list; writing it again only when it actually differs
        // keeps an observed dictionary from notifying the sidebar once per
        // session.
        if let title = entry.session.title, !title.isEmpty, titles[entry.session.sessionId] != title {
            titles[entry.session.sessionId] = title
        }
        if synced.succeeded {
            return await markConversationSynced(
                entry.session.sessionId,
                updatedAt: entry.session.updatedAt,
                historyValidity: historyValidity,
            )
        }
        return false
    }

    /// One forward page read, and the usage frame it left in the cache.
    ///
    /// The screen reads the context figure from its `stats` state, and the page
    /// is what carries the fresh one -- so the read hands both halves back in
    /// one answer rather than making the caller re-read the cache it just
    /// wrote.
    struct SyncedConversation {
        /// The items now known, oldest first.
        let items: [ConversationItem]
        /// The cached usage frame after the page's context figure was folded
        /// in, or `nil` when nothing is known yet.
        let stats: SessionStatsFrame?
        /// Whether the read actually landed. A cancelled or failed read must
        /// not advance the session's sync watermark, or the next pass would
        /// skip the records it never received.
        let succeeded: Bool
    }

    /// Remember which session-row instant this conversation covers.
    @discardableResult
    private func markConversationSynced(
        _ sessionId: String,
        updatedAt: Double,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard historyValidity?() ?? true else { return false }
        guard let cache = conversationCache(for: sessionId),
              let stored = await cache.load(sessionId: sessionId) else { return false }
        guard historyValidity?() ?? true else { return false }
        await cache.update(sessionId: sessionId) { current in
            let base = current ?? stored
            return CachedConversation(
                sessionId: base.sessionId,
                items: base.items,
                throughSeq: base.throughSeq,
                syncedAt: Date(),
                hasMore: base.hasMore,
                turns: base.turns,
                oldestSeq: base.oldestSeq,
                stats: base.stats,
                deliveredSeq: base.deliveredSeq,
                syncedUpdatedAt: updatedAt,
                contentRevision: base.contentRevision,
                narratives: base.narratives,
                provenance: base.provenance,
                seqPrecisionFixed: base.seqPrecisionFixed,
            )
        }
        return historyValidity?() ?? true
    }

    /// Walk the page window back until the history reaches its start or the
    /// page budget runs out.
    ///
    /// The host trims a page to a window of the newest records. An incremental
    /// read that starts after a gap therefore returns only the newest window,
    /// and the turns before the gap are not on screen at all. The cache's
    /// `hasMore` is the host's own statement that an older page exists; asking
    /// for it is the same read scrolling to the top would make, just without
    /// requiring the operator to discover the missing history.
    ///
    /// Bounded per pass: a conversation with years of history should become
    /// complete over a few passes, not hold a request loop for minutes.
    @discardableResult
    private func backfillHistory(
        for sessionId: String,
        maxPages: Int = 16,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Int {
        guard let cache = conversationCache(for: sessionId) else { return 0 }
        var added = 0
        for _ in 0..<maxPages {
            guard historyValidity?() ?? true else { break }
            guard let cached = await cache.load(sessionId: sessionId), cached.hasMore else {
                break
            }
            guard historyValidity?() ?? true else { break }
            guard let count = await loadOlder(
                sessionId: sessionId,
                cache: cache,
                historyValidity: historyValidity,
            ), count > 0 else { break }
            guard historyValidity?() ?? true else { break }
            added += count
        }
        return added
    }

    /// Fetch one session's page and fold it into the cache.
    ///
    /// - Parameters:
    ///   - sessionId: the session to sync.
    ///   - page: a page already fetched by the batch pass, or `nil` to read one.
    ///   - delta: whether `page` came from a delta read.
    ///   - baseline: the verified revision the batch captured when it chose the
    ///     cursor. Ignored when `page` is `nil`, where the pre-request load below
    ///     is the capture.
    ///   - historyValidity: whether the request that asked for this still stands.
    /// - Returns: the items now known and the usage frame the cache holds after
    ///   the page's context figure was folded in.
    @discardableResult
    func syncConversation(
        for sessionId: String,
        page: SessionMessagesResult? = nil,
        delta: Bool? = nil,
        baseline: String? = nil,
        historyValidity: (@MainActor () -> Bool)? = nil,
        newestRunRewind: Bool = false,
        forceRead: Bool = false,
    ) async -> SyncedConversation {
        guard let cache = conversationCache(for: sessionId) else {
            return SyncedConversation(items: [], stats: nil, succeeded: false)
        }
        // A retained row is an offline reading surface. Its scope is still the
        // exact one that wrote the body, which is what makes this cache lookup
        // safe, but its archived state must not turn the page into a live sync
        // or a send target.
        if isHistoricalSession(sessionId), !forceRead {
            let cached = await cache.load(sessionId: sessionId)
            return SyncedConversation(
                items: cached?.items ?? [],
                stats: cached?.stats,
                succeeded: cached != nil,
            )
        }
        // The page's own read is the other publish point: every refresh of the
        // conversation folds the page's context figure into the frame (see
        // `statsFrame(carrying:over:)`), and that fresher context must reach the
        // drawer too, without a second `session.stats` call.
        let infoTicket = sessionInfo.ticket()
        do {
            guard historyValidity?() ?? true else { throw CancellationError() }
            // A page already in hand -- the history sync fetched a batch of them
            // together -- is used as it is. Asking again would put back the round
            // trip the fan-out just removed.
            let result: SessionMessagesResult
            let isDelta: Bool
            // What the request was read under, captured before it was issued.
            // A nil echo is admitted only while this is still the stored token
            // at write time; a verified replacement landing mid-flight changes
            // the stored token and makes the page stale.
            let baselineRevision: String?
            if let page {
                result = page
                isDelta = delta ?? false
                baselineRevision = Self.literalRevision(baseline)
            } else {
                // What this phone holds decides what the host sends. A refresh
                // used to download the whole tail every time -- the phone already
                // had every record and paid for them again on every pull,
                // reconnect and poll.
                let known = await cache.load(sessionId: sessionId)
                guard historyValidity?() ?? true else { throw CancellationError() }
                // A rewind deliberately drops the delivered high-water mark.
                // When the host's own list says the session stopped while the
                // newest cached turn still counts, the ending may sit at or
                // below the watermark the phone already claimed. See
                // ``recoverNewestRunningTurnIfHostStopped(for:historyValidity:)``.
                let cursor = newestRunRewind ? .empty : Self.nextCursor(for: known)
                isDelta = cursor.isDelta
                baselineRevision = Self.literalRevision(known?.contentRevision)
                result = try await messages(sessionId: sessionId, afterSeq: cursor, historyValidity: historyValidity)
            }
            guard historyValidity?() ?? true else { throw CancellationError() }
            let fresh = result.conversationItems()
            let freshTurns = result.conversationTurns()
            let older = result.oldestSeq
            // Read, merged and written as one step. Loading here and saving
            // three lines later is two, and the automatic paging at the top of
            // this conversation runs against a returning-to-foreground reload --
            // two overlapping read-modify-writes of one file lose one of them,
            // and what is lost is a page somebody just asked for.
            guard historyValidity?() ?? true else { throw CancellationError() }
            let admission = PageAdmission()
            let stored = await cache.update(sessionId: sessionId) { cached in
                // The latest value this write read, not the copy loaded before
                // the request: a verified replacement may have landed while the
                // page was in flight. A page from before that revision is
                // refused rather than folded over the corrected body.
                let verdict = Self.pageVerdict(result, over: cached, baseline: baselineRevision)
                if verdict == .refused, let cached {
                    admission.refuse()
                    return cached
                }
                // A Double-rounded OpenCode watermark cannot be merged: the old
                // ids never collide with the exact ones, so both copies would
                // stay, and `max` would keep the rounded position that skips
                // the real records. Replace the page once, then mark it fixed.
                let repairing = cached?.needsSeqPrecisionRepair == true && !fresh.isEmpty
                let preserveEcho = verdict == .unknown && !repairing
                let markFixed = !result.records.isEmpty
                    && (repairing || cached?.needsSeqPrecisionRepair != true)
                return CachedConversation(
                    sessionId: sessionId,
                    // A nil echo that can only prove it is a copy of the
                    // revision stored now adds item ids the phone lacks; it
                    // never rewrites a same-id value.
                    items: repairing
                        ? fresh
                        : (preserveEcho
                            ? Self.mergingUnknownEcho(cached: cached?.items ?? [], fresh: fresh)
                            : mergeConversations(cached: cached?.items ?? [], fresh: fresh)),
                    throughSeq: result.asOfSeq,
                    // A delta read does not get to say whether older history
                    // exists: it asked for new records, and the host answers
                    // `false` for a delta by design. Keeping the cached flag is
                    // what stops one incremental sync from clearing a backfill
                    // that has not finished, or from starting one that has.
                    hasMore: repairing
                        ? result.hasMore
                        : (isDelta ? (cached?.hasMore ?? false) : result.hasMore),
                    // Grouped on the fresh page and kept beside it, because a
                    // page is where the turn boundaries are -- they are in the
                    // records, and the merged item list has already lost which
                    // step belonged to what. An unknown echo preserves same-id
                    // prompt and step values in the turns the screen draws too.
                    turns: repairing
                        ? freshTurns
                        : (preserveEcho
                            ? mergeTurns(
                                cached: cached?.turns ?? [],
                                fresh: freshTurns,
                                preservingKnownItems: true,
                            )
                            : mergeTurns(cached: cached?.turns ?? [], fresh: freshTurns)),
                    // The older of the two: this page may not reach as far back as
                    // what is already stored, and paging from the wrong end would
                    // re-fetch what is already here. A precision repair drops the
                    // rounded cursor and starts from the page that just arrived.
                    oldestSeq: repairing
                        ? older
                        : [cached?.oldestSeq, older].compactMap { $0 }.min(),
                    historyCursor: repairing
                        ? result.oldestRawSeq
                        : [cached?.historyCursor, result.oldestRawSeq].compactMap { $0 }.min(),
                    // The page's context figure, folded into the frame the
                    // composer draws from: every refresh carries one, so the
                    // occupancy ring moves with the turn instead of waiting for
                    // the next full load. A page without one leaves the frame
                    // alone -- see `statsFrame(carrying:over:)`.
                    stats: Self.statsFrame(carrying: result.context, over: cached?.stats),
                    // Advanced, never replaced: the page starts at a position
                    // newer than what is stored, and the highest position this
                    // phone has seen is the only thing it may claim next time.
                    // The repair must not keep a rounded watermark that is
                    // numerically above every exact seq in the page.
                    deliveredSeq: repairing
                        ? result.newestDeliveredSeq
                        : [cached?.deliveredSeq, result.newestDeliveredSeq].compactMap { $0 }.max(),
                    // Carried, never written from this page: an ordinary or
                    // stale delta cannot prove a revision. Only the staged
                    // verified commit may advance it.
                    contentRevision: cached?.contentRevision,
                    narratives: NarrativeFlow.union(cached?.narratives, result.narratives),
                    provenance: result.provenance ?? cached?.provenance,
                    seqPrecisionFixed: markFixed ? true : cached?.seqPrecisionFixed,
                )
            }
            guard historyValidity?() ?? true else { throw CancellationError() }
            guard !admission.isRefused else {
                // Not an answer: the cache already holds the verified body, and
                // the caller must not record this page as covered history.
                log.add(.cache, "session \(sessionId): dropped a page read before the verified revision")
                return SyncedConversation(items: stored.items, stats: stored.stats, succeeded: false)
            }
            lastError = nil
            conversationError = nil
            log.add(.cache, "session \(sessionId): stored \(stored.items.count) items")
            publishSessionInfo(stored.stats, ticket: infoTicket, asOfSeq: stored.throughSeq.map(Double.init))
            // The host's page is a window over the newest records. If it says
            // older records exist, walk back now: a phone that was away while
            // several turns ran would otherwise see only the newest window, and
            // no later incremental read would ever ask for the skipped history.
            // This is the read scrolling to the top makes, without making the
            // operator discover that the history is missing.
            let backfilled = await backfillHistory(for: sessionId, historyValidity: historyValidity)
            guard historyValidity?() ?? true else { throw CancellationError() }
            if backfilled > 0 {
                log.add(
                    .cache,
                    "session \(sessionId): paged back \(backfilled) older items after an incremental window",
                )
            }
            // A page can begin after records this phone never received -- the
            // host trims a page to its newest few hundred messages -- and a
            // `turn/end` among the skipped ones leaves a turn the screen draws
            // as still running above turns that finished. See
            // ``repairStaleRunningTurns(for:)``.
            let repaired = await repairStaleRunningTurns(for: sessionId, historyValidity: historyValidity)
            guard historyValidity?() ?? true else { throw CancellationError() }
            // A newest turn has no later turn to prove it ended, so the stale
            // repair above leaves it alone. The host's own session list is the
            // other witness: when it says this session is not running while
            // the newest cached turn still counts, rewind once and, if the log
            // still has no ending, settle the row from that host answer.
            let recoveredNewest = newestRunRewind
                ? false
                : await recoverNewestRunningTurnIfHostStopped(
                    for: sessionId,
                    historyValidity: historyValidity,
                )
            guard historyValidity?() ?? true else { throw CancellationError() }
            // The other half of what the island shows just arrived: the running
            // turn's own clock and the instruction it is working on. Refreshed
            // here rather than at the end of a full pass so that the first page
            // fetched -- normally the session the operator opened -- is enough to
            // put a real figure on the card instead of a clock started at zero.
            if historyValidity?() ?? true { await refreshLiveActivity() }
            guard historyValidity?() ?? true else { throw CancellationError() }
            // A repair folded older records in, and the screen draws the cache:
            // return what is on disk now rather than the page before the repair,
            // so "what is on screen and what is stored" stay the same answer.
            let refreshed = backfilled > 0 || repaired || recoveredNewest
                ? await cache.load(sessionId: sessionId)
                : nil
            guard historyValidity?() ?? true else { throw CancellationError() }
            return SyncedConversation(
                items: refreshed?.items ?? stored.items,
                stats: refreshed?.stats ?? stored.stats,
                succeeded: true,
            )
        } catch {
            // A cancelled read is not a failure to report. It is a phone being
            // suspended -- or, now, a background sync that ran out of its
            // assertion -- and the screen it would draw the error on is not on
            // screen. Left in, the operator coming back would find "The computer did
            // not answer" waiting for a computer that answered perfectly well the
            // moment the app could ask again.
            if Task.isCancelled || !(historyValidity?() ?? true) {
                log.add(.cache, "session \(sessionId): read cancelled; nothing changed")
                return SyncedConversation(items: [], stats: nil, succeeded: false)
            }
            let message = Self.describe(error, authority: host?.authority ?? host?.baseURL)
            if !message.isEmpty { lastError = message }
            // A read that fails with no message -- `describe` filters the ones
            // that are not the operator's fault -- would fall through to "this
            // session has no messages", which is a claim about their session
            // made from the absence of an answer. Cancellation is handled above;
            // this is every other silent failure.
            conversationError = message.isEmpty
                ? "The computer did not answer. Pull down to try again."
                : message
            return SyncedConversation(
                items: await cache.load(sessionId: sessionId)?.items ?? [],
                stats: nil,
                succeeded: false,
            )
        }
    }

    /// How many backward pages one repair will read for one missing end.
    ///
    /// A page holds the newest few hundred raw messages before the position it
    /// was asked for, so one page covers a page-window's worth of gap and four
    /// covers a phone that was away for several turns. The bound matters
    /// because this runs inside a refresh: a repair that walked a whole history
    /// back, over a relay, would be a refresh that never returns.
    private static let staleRunRepairPages = 4

    /// How many stale runs one refresh will try to repair.
    ///
    /// The shape is impossible for the agent, so in practice it is zero or one.
    /// More than a couple means something other than a skipped window is wrong
    /// with this phone's history; the rest are settled rather than repaired.
    private static let staleRunRepairRounds = 2

    /// How long a newest run may already be running before the host's
    /// "stopped" list row is allowed to settle it. A prompt this phone has just
    /// sent can have a list row that predates its turn; this grace keeps that
    /// race from ending a turn that is genuinely running.
    private static let newestRunRecoveryGrace: TimeInterval = 10

    /// How often one session may re-confirm the same contradiction.
    private static let newestRunRecoveryRetry: TimeInterval = 15

    /// Fetch the records an incremental page stepped over, when the merge proves
    /// one of them held a `turn/end`.
    ///
    /// The report this answers: "后面的对话都成功执行完毕结束了，前面还有会话显示
    /// 正在执行" -- every later turn finished, and a row above them still counted
    /// "深度求索中". The agent ends a turn before starting the next, so the
    /// agent's own log cannot show that; a copy of it can, when it is missing the
    /// `turn/end` that ended the turn. This phone's copy is the one that loses
    /// records, because its reads are incremental: a page is a window over the
    /// log, trimmed to its newest few hundred messages, and the phone asks only
    /// for records after the position it holds. When a whole window of activity
    /// happens between two reads -- a long turn, or a phone away long enough for
    /// several turns to pass -- the page begins after records that were never
    /// delivered, and the highest position it then claims steps over them **for
    /// good**: no later read asks for them again. A `turn/end` inside the skipped
    /// range is how that becomes a row that never stops counting, while the turns
    /// after it arrived finished.
    ///
    /// The repair is the read the operator's scroll-up already uses: a page of
    /// older records, asked for by `beforeSeq`. It starts at the earliest
    /// position of the first turn after the stale one -- the exclusive upper
    /// bound of the range the missing end can be in -- and walks back until the
    /// end arrives, the range is exhausted, or ``staleRunRepairPages`` is
    /// reached. What it folds in is kept: those records were conversation the
    /// operator owns, and the content around the missing end is worth having.
    ///
    /// If the record cannot be fetched -- the phone is offline, or the host's
    /// page budget keeps cutting it away -- the stale turns are **settled** by
    /// ``settlingStaleRuns(in:)`` and the settlement is written down, so the
    /// screen says "已结束" rather than counting a turn that is over. Writing it
    /// down also stops every later refresh from paying for this repair again;
    /// a cache written before this policy existed is settled at draw time by the
    /// same rule, so opening the conversation offline tells the same truth.
    ///
    /// - Parameter sessionId: the session whose merge produced the shape.
    /// - Returns: whether the conversation on disk changed. The caller re-reads
    ///   it then, because the page needed to repair an end is also older
    ///   conversation the screen should now hold.
    @discardableResult
    private func repairStaleRunningTurns(
        for sessionId: String,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard let cache = conversationCache(for: sessionId) else { return false }
        var changed = false
        for _ in 0..<Self.staleRunRepairRounds {
            guard historyValidity?() ?? true else { return changed }
            guard let cached = await cache.load(sessionId: sessionId),
                  let stale = staleRunningTurn(in: cached.turns ?? [])
            else { return changed }
            guard historyValidity?() ?? true else { return changed }
            if let before = stale.beforeSeq {
                var ceiling = before
                var repaired = false
                for _ in 0..<Self.staleRunRepairPages {
                    // Without a socket the next round trip cannot land, and the
                    // turns below are settled rather than left counting.
                    guard historyValidity?() ?? true, connection != nil else { break }
                    // A background refresh is spending an assertion it must not
                    // outlive; the page below is a request like any other.
                    if let deadline = backgroundDeadline,
                       !BackgroundSync.mayStartRequest(now: Date(), expiresAt: deadline) {
                        break
                    }
                    // The revision the repair request is made under. Captured
                    // before the round trip, for the same reason as in
                    // `loadOlder`: a replacement landing mid-flight makes this
                    // page stale, and the atomic write must see that.
                    let baseline = Self.literalRevision(cached.contentRevision)
                    do {
                        let page = try await messages(
                            sessionId: sessionId,
                            beforeSeq: ceiling,
                            historyValidity: historyValidity,
                        )
                        guard historyValidity?() ?? true else { return changed }
                        // A page with nothing in it, or one that did not move
                        // back, is the host saying there is nothing older here;
                        // asking again would loop.
                        guard !page.records.isEmpty,
                              let oldest = page.oldestSeq,
                              oldest < ceiling
                        else { break }
                        guard historyValidity?() ?? true else { return changed }
                        let stored = await cache.update(sessionId: sessionId) { existing in
                            let known = existing ?? CachedConversation(
                                sessionId: sessionId,
                                items: [],
                                throughSeq: nil,
                                turns: [],
                            )
                            return Self.folding(
                                older: page,
                                into: known,
                                baseline: baseline,
                                sessionId: sessionId,
                            )
                        }
                        guard historyValidity?() ?? true else { return changed }
                        if staleRunningTurn(in: stored.turns ?? []) == nil {
                            repaired = true
                            break
                        }
                        // The missing end is above the stale turn's own start:
                        // once a page reaches back past that, the whole range
                        // has been read and the record is not in the log this
                        // host serves.
                        if let start = stale.turn.orderSeq, oldest <= start { break }
                        ceiling = oldest
                    } catch {
                        if !Task.isCancelled, historyValidity?() ?? true {
                            log.add(
                                .cache,
                                "session \(sessionId): could not repair a turn end a page stepped over",
                            )
                        }
                        break
                    }
                }
                if repaired {
                    changed = true
                    log.add(
                        .cache,
                        "session \(sessionId): recovered the end of turn \(stale.turn.turn.map(String.init) ?? "?")",
                    )
                    continue
                }
            }
            // A cancelled task is a screen going away or a background assertion
            // running out; it must not keep doing disk work, and a settlement
            // logged as a decision nobody made would be the same mistake in the
            // log. The draw-time rule still settles it on screen.
            if Task.isCancelled || !(historyValidity?() ?? true) { return changed }
            await settleStaleRunningTurns(
                for: sessionId,
                cache: cache,
                historyValidity: historyValidity,
            )
            guard historyValidity?() ?? true else { return changed }
            log.add(
                .cache,
                "session \(sessionId): settled a turn a later turn proved is over; its end record is missing",
            )
            return true
        }
        // The bound was reached with a stale run still held: one skipped window
        // lost more endings than the rounds allow. Settle what is left rather
        // than leave the screen counting it.
        if !Task.isCancelled, historyValidity?() ?? true,
           let cached = await cache.load(sessionId: sessionId),
           staleRunningTurn(in: cached.turns ?? []) != nil {
            guard historyValidity?() ?? true else { return changed }
            await settleStaleRunningTurns(
                for: sessionId,
                cache: cache,
                historyValidity: historyValidity,
            )
            guard historyValidity?() ?? true else { return changed }
            log.add(
                .cache,
                "session \(sessionId): settled the turns a later turn proved are over; their end records are missing",
            )
            changed = true
        }
        return changed
    }

    /// Write the settled turns down, so no later screen counts a turn that is
    /// over. See ``repairStaleRunningTurns(for:)``.
    ///
    /// - Parameter sessionId: the session to settle.
    private func settleStaleRunningTurns(
        for sessionId: String,
        cache: (any ConversationCache)? = nil,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async {
        let cache = cache ?? conversationCache(for: sessionId)
        // Nothing to settle into a cache that no longer exists: the update would
        // write an empty conversation back, which is the opposite of what the
        // operator asked for when the cache went away.
        guard let cache,
              await cache.load(sessionId: sessionId) != nil,
              historyValidity?() ?? true else { return }
        await cache.update(sessionId: sessionId) { known in
            CachedConversation(
                sessionId: sessionId,
                items: known?.items ?? [],
                throughSeq: known?.throughSeq,
                syncedAt: known?.syncedAt ?? Date(),
                hasMore: known?.hasMore ?? false,
                turns: settlingStaleRuns(in: known?.turns ?? []),
                oldestSeq: known?.oldestSeq,
                stats: known?.stats,
                deliveredSeq: known?.deliveredSeq,
                contentRevision: known?.contentRevision,
                narratives: known?.narratives,
                provenance: known?.provenance,
                seqPrecisionFixed: known?.seqPrecisionFixed,
            )
        }
    }

    /// Whether the host's own session list says this session stopped.
    ///
    /// Only an explicit row counts. A missing row (archived, or another scope)
    /// and a failed list read are not evidence about a turn.
    private func hostSaysSessionStopped(_ sessionId: String) -> Bool {
        hostSessions.first(where: { $0.sessionId == sessionId })?.running == false
    }

    /// Reconcile a newest cached turn that still counts with the host's own
    /// "this session is not running" answer.
    ///
    /// The stale repair above needs a later turn to prove a run is over; the
    /// newest turn has none, so it is left alone. The host's list is the other
    /// witness. When it says the session stopped while the newest cached turn
    /// still counts, the ending record may sit at or below the phone's
    /// `deliveredSeq`: a page received while the turn was running moved that
    /// watermark to the last record it carried, a later `turn/end` became
    /// "nothing new", and every refresh since has asked only for records after
    /// it. This is what keeps that shape from counting for ever.
    ///
    /// The answer is tried in order: confirm the stop with a fresh list read
    /// (the row can be older than a prompt this phone has just sent), re-read
    /// the head without the delivered watermark so the ending can come back,
    /// and only if the log cannot produce it, settle the newest turn as an
    /// inferred end from the host's own answer. Nothing is settled from a list
    /// that was not just read or from a turn younger than
    /// ``newestRunRecoveryGrace``.
    ///
    /// - Parameter sessionId: the session whose newest turn still counts.
    /// - Returns: whether the conversation on disk changed; the caller re-reads
    ///   it then.
    @discardableResult
    private func recoverNewestRunningTurnIfHostStopped(
        for sessionId: String,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async -> Bool {
        guard !isHistoricalSession(sessionId),
              hostSaysSessionStopped(sessionId),
              let cache = conversationCache(for: sessionId),
              let cached = await cache.load(sessionId: sessionId),
              let newest = cached.turns?.last(where: \.isRunning)
        else { return false }
        guard historyValidity?() ?? true else { return false }

        let now = Date()
        if let attempted = newestRunRecoveryAttemptedAt[sessionId],
           now.timeIntervalSince(attempted) < Self.newestRunRecoveryRetry {
            return false
        }
        // A turn younger than the grace may be one this phone has just sent
        // while the list is still the answer from before it. Do not spend a
        // rewind on that race.
        if let began = newest.beganAt,
           now.timeIntervalSince(began) < Self.newestRunRecoveryGrace {
            return false
        }
        // A background refresh is spending an assertion it must not outlive.
        if let deadline = backgroundDeadline,
           !BackgroundSync.mayStartRequest(now: now, expiresAt: deadline) {
            return false
        }
        newestRunRecoveryAttemptedAt[sessionId] = now

        // Ask the host again instead of trusting a list row that may predate
        // the turn. Only a fresh, complete "stopped" is enough to act on.
        let confirmed = await refreshSessions(
            reconnectingIfNeeded: false,
            historyValidity: historyValidity,
        )
        guard historyValidity?() ?? true else { return false }
        guard confirmed, hostSaysSessionStopped(sessionId) else {
            log.add(.cache, "session \(sessionId): host did not confirm the newest turn stopped")
            return false
        }
        if let deadline = backgroundDeadline,
           !BackgroundSync.mayStartRequest(now: Date(), expiresAt: deadline) {
            return false
        }
        log.add(
            .cache,
            "session \(sessionId): host says stopped while the newest cached turn still runs; re-reading the head without the watermark",
        )
        _ = await syncConversation(
            for: sessionId,
            historyValidity: historyValidity,
            newestRunRewind: true,
        )
        guard historyValidity?() ?? true else { return false }

        guard let after = await cache.load(sessionId: sessionId),
              after.turns?.contains(where: \.isRunning) == true
        else {
            newestRunRecoveryAttemptedAt.removeValue(forKey: sessionId)
            log.add(.cache, "session \(sessionId): re-read recovered the newest turn's ending")
            return true
        }
        // The host has now said "stopped" in a complete list read after the
        // turn began, and the un-watermarked head page still has no ending.
        // Trust the host over a log that cannot produce the record: an inferred
        // end stops the clock without claiming a duration or an outcome.
        let endedAt = Date()
        let stored = await cache.update(sessionId: sessionId) { current in
            guard let current, let turns = current.turns else { return current ?? after }
            let settled = settlingConfirmedRuns(in: turns, at: endedAt)
            return settled == turns ? current : current.replacingTurns(settled)
        }
        newestRunRecoveryAttemptedAt.removeValue(forKey: sessionId)
        guard stored != after else { return false }
        log.add(
            .cache,
            "session \(sessionId): settled the newest running turn from the host's stopped row",
        )
        return true
    }

    /// The last usage frame stored on this phone, if any.
    /// - Parameter sessionId: the session.
    /// - Returns: the frame, or `nil` when nothing is stored.
    func cachedStats(for sessionId: String) async -> SessionStatsFrame? {
        await loadScopedConversation(sessionId)?.stats
    }

    /// Keep a usage frame beside the session's conversation.
    ///
    /// Read-modify-write, because the file holds both: replacing it with just
    /// the frame would throw the history away.
    ///
    /// - Parameters:
    ///   - frame: what the host sent.
    ///   - sessionId: the session it belongs to.
    private func storeStats(_ frame: SessionStatsFrame, for sessionId: String) async {
        // One step, for the same reason: this runs from the usage read while a
        // page may be being folded in beside it, and the file holds both.
        _ = await updateScopedConversation(sessionId) { existing in
            CachedConversation(
                sessionId: sessionId,
                items: existing?.items ?? [],
                throughSeq: existing?.throughSeq,
                syncedAt: existing?.syncedAt ?? Date(),
                hasMore: existing?.hasMore ?? false,
                turns: existing?.turns,
                oldestSeq: existing?.oldestSeq,
                stats: frame,
                deliveredSeq: existing?.deliveredSeq,
                contentRevision: existing?.contentRevision,
                narratives: existing?.narratives,
                provenance: existing?.provenance,
                seqPrecisionFixed: existing?.seqPrecisionFixed,
            )
        }
        if let scope = sessionSettingsScope(for: sessionId) {
            await sessionSettings.updateStats(scope: scope, stats: frame)
        }
    }

    /// Read a session's recent log, as items a view can draw.
    ///
    /// - Parameter sessionId: the session to read.
    /// - Returns: the items, oldest first.
    func conversation(for sessionId: String) async -> [ConversationItem] {
        guard connection != nil else { return [] }
        do {
            // A full tail on purpose: this returns items to draw without folding
            // them into the cache, so it holds nothing to make an incremental
            // claim from. `.empty` keeps it that way even when the host has
            // already delivered a page to this device for a cache this path does
            // not read.
            let result = try await messages(sessionId: sessionId, afterSeq: .empty)
            lastError = nil
            return result.conversationItems()
        } catch {
            // Said out loud. This used to return an empty array, which drew the
            // same "no messages" screen as a session that genuinely has none --
            // so a broken read looked like an empty conversation, and there was
            // nothing on screen to say which it was.
            let message = Self.describe(error, authority: host?.authority ?? host?.baseURL)
            if !message.isEmpty { lastError = message }
            return []
        }
    }

    /// Read one page of a session's log.
    ///
    /// `RESPONSE_TOO_LARGE` is the one host failure whose answer is a *different*
    /// request rather than a retry of the same one: the page was real and the
    /// transport could not carry it, so re-sending it asks for the same refusal.
    /// A quarter of the size usually fits, and the alternative -- reporting
    /// failure -- puts nothing on the screen for a conversation that exists and
    /// that the host is willing to summarise.
    ///
    /// A delegated child's page is read through the same call, and the parent
    /// travels with it. The host does not address a child as a session -- it
    /// answers `session/agent-busy` ("subagent Sessions require their durable
    /// parent address") and refuses the read before touching the log -- so a
    /// request that named only the child's id could never page it at all. The
    /// lineage is on the row this phone was already given, so it is resolved
    /// here rather than at each of the three call sites that read a page.
    ///
    /// - Parameters:
    ///   - sessionId: the session to read.
    ///   - beforeSeq: the log position to page back from, when paging.
    ///   - afterSeq: what this phone already holds; only newer records travel.
    ///   - maxMessages: how much to ask for first.
    /// - Returns: the page.
    /// - Throws: the host's failure, when asking for less did not help either.
    private func messages(
        sessionId: String,
        beforeSeq: Int? = nil,
        afterSeq: SessionMessagesCursor = .unstated,
        maxMessages: Int = 200,
        historyValidity: (@MainActor () -> Bool)? = nil,
    ) async throws -> SessionMessagesResult {
        var ask = maxMessages
        while true {
            guard historyValidity?() ?? true else { throw CancellationError() }
            let fields = messagesFields(
                sessionId: sessionId,
                beforeSeq: beforeSeq,
                afterSeq: afterSeq,
                maxMessages: ask,
            )
            do {
                return try await call(
                    "session.messages",
                    payload: .object(fields),
                    as: SessionMessagesResult.self,
                    historyValidity: historyValidity,
                )
            } catch let error as MizarError {
                guard let smaller = error.smallerPage(than: ask) else { throw error }
                log.add(
                    .request,
                    "session \(sessionId): the answer was too large for \(ask) messages; asking for \(smaller)",
                )
                ask = smaller
            }
        }
    }

    /// The payload one `session.messages` read sends.
    ///
    /// Split out of ``messages`` because the history sync now builds the same
    /// payload for a batch of concurrent reads: one description of the request
    /// means the serial path and the fan-out cannot drift into asking for
    /// different pages.
    ///
    /// - Parameters:
    ///   - sessionId: the session to read.
    ///   - beforeSeq: the log position to page back from, when paging.
    ///   - afterSeq: what this phone already holds; only newer records travel.
    ///   - maxMessages: how many records to ask for.
    /// - Returns: the object to send as the frame's payload.
    private func messagesFields(
        sessionId: String,
        beforeSeq: Int? = nil,
        afterSeq: SessionMessagesCursor,
        maxMessages: Int,
    ) -> [String: JSONValue] {
        // Only a delegated child has one. A fork carries a parent and is not a
        // subagent -- it is the operator's own conversation, addressable as a
        // session like any other, and sending a parent for it would be a claim
        // about a log that is not a child's.
        let parentSessionId: String? = sessions
            .first { $0.sessionId == sessionId && $0.isSubagent }?
            .parentSessionId
        var fields: [String: JSONValue] = [
            "sessionId": .string(sessionId),
            // The host trims the page to what the transport can carry; asking
            // for more only costs a bigger request.
            "maxMessages": .number(Double(maxMessages)),
        ]
        if let parentSessionId { fields["parentSessionId"] = .string(parentSessionId) }
        if let beforeSeq { fields["beforeSeq"] = .integer(Int64(beforeSeq)) }
        // `.unstated` leaves the key out on purpose: the host may then answer
        // from what it has already delivered to this device.
        if let cursor = afterSeq.fieldValue { fields["afterSeq"] = cursor }
        return fields
    }

    /// Sessions whose context compaction is still in flight.
    ///
    /// The context popover is a view; closing it must not reset the button to
    /// "Compact context" while the host is still compacting. The request is
    /// owned by the model, not by the popover's @State.
    private(set) var compactingSessions: Set<String> = []

    /// Whether this session is still compacting.
    func isCompacting(_ sessionId: String) -> Bool {
        compactingSessions.contains(sessionId)
    }

    private struct CompactSessionResult: Decodable, Sendable {
        let compacted: Bool?
    }

    /// Ask the host to compact this session's context.
    ///
    /// The host owns the per-agent mechanism: DSH executes its compaction
    /// command, Claude Code runs the same local `/compact` command a person
    /// would type in its own window, Codex asks its app server to start a
    /// compaction thread. This method deliberately does not type `/compact`
    /// into the conversation.
    func compactSession(_ sessionId: String) async throws {
        guard connection != nil else {
            throw MizarError(code: "NO_CONNECTION", message: "not connected to the computer")
        }
        guard !compactingSessions.contains(sessionId) else { return }
        compactingSessions.insert(sessionId)
        defer { compactingSessions.remove(sessionId) }
        _ = try await call(
            "session.compact",
            payload: JSONValue.object(["sessionId": .string(sessionId)]),
            as: CompactSessionResult.self,
        )
    }

    // MARK: - The drawer's session info

    /// The read-only projection the right drawer's session-info page draws.
    ///
    /// Owned here rather than by the page because the page is a different
    /// hosting root from the conversation card, and because there must be one
    /// writer of "the stats for the conversation on screen" -- this model, which
    /// already owns the merged frame and its cache. See ``SessionInfoCenter``.
    let sessionInfo = SessionInfoCenter()

    /// Re-aim the projection at the current selection, withdrawing the previous
    /// conversation's frame.
    ///
    /// Called when the selection or the computer changes. Cached figures are
    /// then read from disk so the page can draw something before the host
    /// answers -- one local read, no request.
    private func focusSessionInfo() {
        guard let host, let sessionId = selectedSessionId, !sessionId.isEmpty else {
            sessionInfo.focus(nil)
            Task { [weak self] in
                await self?.sessionSettings.focus(scope: nil)
            }
            return
        }
        let settingsScope = sessionSettingsScope(for: sessionId)
        let catalogTag = currentTag
        let knownModelCatalog = modelCatalogState.value(for: catalogTag)
        let knownPermissionCatalog = permissionCatalogState.value(for: catalogTag)
        let identity = SessionInfoIdentity(hostId: host.hostId, sessionId: sessionId)
        sessionInfo.focus(identity)
        let ticket = sessionInfo.ticket()
        Task { [weak self] in
            guard let self else { return }
            let frame = await cachedStats(for: sessionId)
            await sessionSettings.focus(
                scope: settingsScope,
                stats: frame,
                modelCatalog: knownModelCatalog,
                permissionCatalog: knownPermissionCatalog,
            )
            await self.refreshOpenSessionAuthority()
            self.startSessionQueuePump()
            // The frame came off disk after a focus: publish only if the screen
            // is still the one it was read for.
            sessionInfo.publish(frame, for: ticket)
        }
    }

    /// Hand the drawer a merged frame, if the read still describes the screen.
    ///
    /// - Parameters:
    ///   - frame: the frame the answer merged into.
    ///   - ticket: the ticket taken when the read started.
    ///   - asOfSeq: the log cursor the answer carried, when it did.
    private func publishSessionInfo(
        _ frame: SessionStatsFrame?,
        ticket: SessionInfoCenter.Ticket,
        asOfSeq: Double? = nil,
    ) {
        // The identity in the ticket already carries the host; the model's own
        // selection check is what refuses a read whose conversation was left
        // while its answer was in flight. `focus` bumps the epoch in that case,
        // so this is belt and braces on purpose: a wrong publish is invisible
        // until the operator notices the numbers are somebody else's.
        guard ticket.identity?.sessionId == selectedSessionId,
              ticket.identity?.hostId == host?.hostId else { return }
        sessionInfo.publish(frame, for: ticket, asOfSeq: asOfSeq)
    }

    /// Read one session's usage frame.
    /// - Parameter sessionId: the session to read.
    /// - Returns: the frame, or `nil` when it could not be read.
    func stats(for sessionId: String) async -> SessionStatsFrame? {
        // Captured before the first `await`: the ticket names the screen this
        // read was started for, and every publish below is measured against it.
        let ticket = sessionInfo.ticket()
        guard connection != nil else {
            statsError = "Not connected to the computer."
            sessionInfo.noteFailure(for: ticket)
            return nil
        }
        do {
            let payload = JSONValue.object(["sessionId": .string(sessionId)])
            let result = try await call(
                "session.stats",
                payload: payload,
                as: SessionStatsResult.self,
            )
            statsError = nil
            // Merged, not replaced, and returned merged. The host answers each
            // field from its own projection, so a reply from a session whose
            // agent is cold carries no title, no model and no context pressure
            // -- and assigning that over the frame the phone already had is what
            // took those three off the screen a moment after drawing them.
            let known = await cachedStats(for: sessionId)
            guard let frame = result.stats else {
                // An answer with no frame at all. Same rule: it says nothing, so
                // it changes nothing.
                publishSessionInfo(known, ticket: ticket, asOfSeq: result.asOfSeq)
                return known
            }
            let merged = frame.merging(known)
            // A permission switch just accepted here is confirmed by the host's
            // projection arriving in this frame. Once it has, the local override
            // has nothing left to say -- and keeping it would let a session id
            // reused by a later session read somebody else's answer as true.
            if let override = appliedPermissions[sessionId], override == merged.permissionPreset {
                appliedPermissions.removeValue(forKey: sessionId)
            }
            // Written down as well as returned. The figures above the composer
            // are read from this, and a session screen that has to wait for the
            // network before it can say which model is answering says nothing at
            // all when the network does not come back -- which on a phone is the
            // ordinary case.
            await storeStats(merged, for: sessionId)
            publishSessionInfo(merged, ticket: ticket, asOfSeq: result.asOfSeq)
            return merged
        } catch {
            // Reported rather than swallowed. This returned `nil` for every
            // failure, so a decode problem and a session with no usage looked
            // the same on screen -- which is how "the usage screen never loads"
            // stayed unexplained through several rounds.
            sessionInfo.noteFailure(for: ticket)
            let message = Self.describe(error, authority: host?.authority ?? host?.baseURL)
            if !message.isEmpty { lastError = message }
            statsError = message.isEmpty ? "The computer did not answer." : message
            return nil
        }
    }

    /// Read one session's goal and plan.
    ///
    /// Deliberately shaped like ``stats(for:)``: one read, a decoded frame or
    /// `nil`, and the reason kept beside it for the debug readout. It is
    /// separate from the conversation read because the goal and the plan belong
    /// to the session, not to the page, and a page that failed to sync can still
    /// have a goal to draw.
    ///
    /// Not reported through `lastError`. A computer from before the method
    /// existed answers `NOT_IMPLEMENTED`, which is the ordinary case for most
    /// paired machines and not something the conversation should announce; the
    /// cards simply stay empty.
    ///
    /// - Parameter sessionId: the session to read.
    /// - Returns: the frame, or `nil` when it could not be read.
    func fetchGoalPlan(for sessionId: String) async -> SessionGoalPlanFrame? {
        guard let connection else {
            goalPlanError = "Not connected to the computer."
            return nil
        }
        do {
            // `loggedCall`, not `call`. This read is optional: an older computer
            // answers `NOT_IMPLEMENTED`, and a body this build cannot decode is
            // the same news — there is no goal to draw. `call` treats a decode
            // failure as a broken socket and opens another one, so opening a
            // conversation rebuilt the connection before the operator did
            // anything. A dropped socket comes back as `nil`; the next refresh
            // asks again.
            let frame = try await loggedCall(
                "session.goalPlan",
                payload: .object(["sessionId": .string(sessionId)]),
                on: connection,
                as: SessionGoalPlanFrame.self,
            )
            // An answer about another session is not this session's goal. The
            // host echoes the id, and a mis-routed frame must not put somebody
            // else's objective under this conversation.
            guard frame.sessionId.isEmpty || frame.sessionId == sessionId else {
                goalPlanError = nil
                return nil
            }
            goalPlanError = nil
            return frame
        } catch {
            goalPlanError = Self.describe(error, authority: host?.authority ?? host?.baseURL)
            return nil
        }
    }

    /// Read one session's background tasks.
    ///
    /// Quiet on purpose. An older computer answers `NOT_IMPLEMENTED`,
    /// `UNKNOWN_METHOD` or `UNSUPPORTED`, and a socket can drop between polls.
    /// None of those is a conversation error, and none of them erases a list
    /// the screen is already showing. A historical page is not asked: its
    /// tasks are not live.
    func fetchBackgroundTasks(for sessionId: String) async {
        guard isConnected, !isHistoricalSession(sessionId), let connection else { return }
        do {
            let frame = try await loggedCall(
                "session.backgroundTasks",
                payload: .object(["sessionId": .string(sessionId)]),
                on: connection,
                as: SessionBackgroundTasksFrame.self,
            )
            guard frame.sessionId.isEmpty || frame.sessionId == sessionId else { return }
            backgroundTasksBySession[sessionId] = frame.tasks
        } catch {
            // Keep the list already shown. A missing method and a dropped
            // socket are ordinary; neither is the conversation's `lastError`.
            if !Self.isQuietBackgroundTasksFailure(error) {
                log.add(.request, "background tasks unavailable for \(sessionId)")
            }
        }
    }

    /// Remember a model or effort switch this phone just had accepted.
    ///
    /// The first choice has nothing to compare with, so it draws no rule.
    /// A host that later echoes the same change is deduped by the fold.
    private func recordLocalModelNotice(
        sessionId: String,
        previous: ModelSelection?,
        model: String,
        effort: String?,
    ) {
        guard let previous else { return }
        let modelChanged = previous.model != model
        let effortChanged = previous.reasoningEffort != effort
        guard modelChanged || effortChanged else { return }
        let text: String
        if modelChanged, effortChanged {
            text = "mizar:model-effort:\(model)|\(effort ?? "none")"
        } else if modelChanged {
            text = "mizar:model:\(model)"
        } else {
            text = "mizar:effort:\(effort ?? "none")"
        }
        var rows = localSessionNotices[sessionId] ?? []
        rows.append(.notice(
            id: "local-notice-\(UUID().uuidString)",
            text: text,
            at: Date(),
        ))
        localSessionNotices[sessionId] = rows
    }

    /// An optional background-task read that should leave the screen alone.
    private static func isQuietBackgroundTasksFailure(_ error: Error) -> Bool {
        if let failure = error as? MizarError {
            switch failure.code {
            case "NOT_IMPLEMENTED", "UNKNOWN_METHOD", "UNSUPPORTED":
                return true
            default:
                return failure.retryable
            }
        }
        if error is URLError { return true }
        if error is CancellationError { return true }
        return false
    }

    /// Read one session's working-tree figures for the composer's Git capsule.
    ///
    /// Deliberately quieter than ``stats(for:)``: a Git read has no screen of
    /// its own, and a machine with no repository, an older computer and a
    /// dropped socket are all ordinary ways for it to answer nothing. None of
    /// them belongs in `lastError` -- the conversation is still working, and the
    /// capsule simply is not there.
    ///
    /// The on-device agent is not asked at all: its sessions are phone-local,
    /// so there is no working tree on the computer to describe.
    ///
    /// - Parameter sessionId: the session whose directory to read.
    /// - Returns: an answer, or why there is no answer.
    func workspaceGit(for sessionId: String) async -> WorkspaceGitRead {
        guard !isLocalAgentMode, let connection else { return .failed }
        do {
            let result = try await connection.sessionWorkspaceGit(sessionId: sessionId)
            return .status(result.git)
        } catch {
            if let failure = error as? MizarError, failure.known == .notImplemented {
                return .unsupported
            }
            return .failed
        }
    }

    /// Read one session's detailed Git change list for the workspace card.
    ///
    /// The entitlement check runs before the connection is touched: on the
    /// free official relay this returns ``WorkspaceGitDetailRead/locked`` with
    /// no network I/O at all.
    func workspaceGitDetail(for sessionId: String) async -> WorkspaceGitDetailRead {
        guard workspaceGitDetailUnlocked else { return .locked }
        guard let connection else { return .failed }
        do {
            let result = try await connection.sessionWorkspaceGitDetail(sessionId: sessionId)
            return .detail(result.detail)
        } catch {
            if let failure = error as? MizarError, failure.known == .notImplemented {
                return .unsupported
            }
            return .failed
        }
    }

    /// Read one file's unified diff for the native diff sheet.
    ///
    /// The entitlement check runs before the connection is touched: on the
    /// free official relay this returns ``WorkspaceGitDiffRead/locked`` with
    /// no network I/O at all.
    func workspaceGitDiff(for sessionId: String, path: String) async -> WorkspaceGitDiffRead {
        guard workspaceGitDetailUnlocked else { return .locked }
        guard let connection else { return .failed }
        do {
            let result = try await connection.sessionWorkspaceGitDiff(sessionId: sessionId, path: path)
            return .diff(result.diff)
        } catch {
            if let failure = error as? MizarError, failure.known == .notImplemented {
                return .unsupported
            }
            return .failed
        }
    }

    /// Ask the desktop to rewrite a draft with the session's model.
    ///
    /// The model is the one the session is already using: the phone's own
    /// choice when it has one, otherwise the model the host reports for the
    /// session. The instructions come from the same function the on-device
    /// path uses, so the two paths ask for the same rewrite in the same words.
    ///
    /// - Parameters:
    ///   - sessionId: the session whose model does the rewrite.
    ///   - intent: what "improve" means this time.
    ///   - draft: the whole draft.
    /// - Returns: the rewritten draft, unvalidated.
    /// - Throws: ``MizarError`` when the host refuses or no model is known.
    func enhancePrompt(
        sessionId: String,
        intent: ComposerEnhanceIntent,
        draft: String,
    ) async throws -> String {
        guard let connection else {
            throw MizarError(code: "NOT_CONNECTED", message: "the desktop is not connected")
        }
        guard let selection = await enhancementSelection(for: sessionId) else {
            throw MizarError(code: "NO_MODEL", message: "the session has no model to ask")
        }
        return try await connection.sessionEnhancePrompt(
            sessionId: sessionId,
            provider: selection.provider,
            model: selection.model,
            system: ComposerEnhancement.instructions(for: intent),
            draft: draft,
            maxTokens: ComposerEnhancement.responseTokenBudget,
        )
    }

    /// Which model a desktop rewrite would use: the phone's choice, or the
    /// model the host reports the session is on.
    private func enhancementSelection(for sessionId: String) async -> ModelSelection? {
        if let chosen = chosenModelSelection(for: sessionId) { return chosen }
        guard let stats = await cachedStats(for: sessionId) else { return nil }
        return stats.model?.lastUsed ?? stats.model?.next
    }

    /// The relay's silent end push woke the app to take the card down.
    ///
    /// A version 2 end is the aggregate: the relay only sends it when every
    /// authorized host reported an empty snapshot, so the one shared card may
    /// come down locally. That matters most for a push-to-start card whose
    /// activity token never reached the relay -- this wake is then the only end
    /// address there is, and a round trip to the host can fail from the same
    /// background wake that delivered the push. Older payloads describe one
    /// desktop; confirm the aggregate rather than dismissing another
    /// computer's work.
    ///
    /// - Parameter snapshotVersion: the version carried outside `aps`, or
    ///   `nil` for an older desktop.
    func endLiveActivitiesFromPush(snapshotVersion: Int? = nil) async {
        guard Self.remoteEndIsAuthoritative(snapshotVersion: snapshotVersion) else {
            await refreshMultiHostLiveActivity()
            return
        }
        aggregateLiveActivityState = .init()
        await liveActivity.endForRemoteFinish()
    }

    /// Whether a silent end describes the whole aggregate rather than one host.
    nonisolated static func remoteEndIsAuthoritative(snapshotVersion: Int?) -> Bool {
        snapshotVersion == 2
    }

    /// The appearance the shell's scene last reported.
    ///
    /// Stored so a `push.register` can hand the widget its one clue about a
    /// phone it cannot otherwise see: a Lock Screen Live Activity is drawn in
    /// WidgetKit's vibrant presentation, so the widget's own `colorScheme` says
    /// dark on a light phone. See ``LiveActivityDeviceAppearanceStore``.
    private(set) var sceneAppearance: LiveActivityAppearance = .dark

    /// Report the scene's real appearance.
    ///
    /// Called from the shell, which is the only place that knows it
    /// (`@Environment(\.colorScheme)`). Idempotent: the controller writes the App
    /// Group record and asks a card that is already up to redraw once, and only
    /// when the value actually changed.
    ///
    /// - Parameter appearance: the appearance the scene is in now.
    func noteSceneAppearance(_ appearance: LiveActivityAppearance) {
        sceneAppearance = appearance
        Task { await liveActivity.noteSceneAppearance(appearance, appState: "foreground") }
    }

    /// Tell the host where to reach this phone, and whether it is on screen.
    ///
    /// Called on every connection, every time iOS issues a device token, and every
    /// time the Live Activity's push token changes. All three are needed: the
    /// tokens arrive once and the connection is rebuilt constantly, and a
    /// registration sent on a socket that has since been replaced is a
    /// registration the host never saw.
    ///
    /// The payload carries the Live Activity's token as optional
    /// `"liveActivityToken"`, and its absence is the contract's way of saying "no
    /// card is up": the host clears whatever it held, so the relay stops sending
    /// end pushes to an address whose activity is gone. That is why the field is
    /// omitted rather than sent as null -- the frozen wire contract says absent
    /// means clear, and one rule is easier to keep than two.
    ///
    /// Best-effort throughout. A phone that cannot be notified is a worse app,
    /// not a broken one, and an error here would be a failure screen over a
    /// feature the operator may not even want.
    func syncPushRegistration() async {
        // The kernel answers `push.register` with `{registered: false}` -- it has
        // no push channel -- so registering is a round trip that can only say
        // no. Skipped here rather than left to the kernel's polite refusal.
        guard !isUnpairing,
              let host,
              !forgottenLiveActivityHosts.contains(host.hostId) else { return }
        guard !isLocalAgentMode else { return }
        guard !isSelfHosted else { return }
        guard PushRegistration.isMobile else { return }
        guard let connection, let token = PushRegistration.storedToken else { return }
        let registrationHostId = host.hostId
        directPushRegistrations[registrationHostId, default: 0] += 1
        defer { finishDirectPushRegistration(hostId: registrationHostId) }
        var fields: [String: JSONValue] = [
            "token": .string(token),
            "liveActivityVersion": .number(2),
            "liveActivityTokenObservedAt": .number(LiveActivityPushTokenStore.observedAt),
            "environment": .string(PushRegistration.environment),
            "locale": .string(PushRegistration.locale),
            "deviceClass": .string(PushRegistration.deviceClass),
        ]
        // Read at the moment of sending rather than remembered from when the app
        // started: an activity's token can be issued or forgotten while this
        // process is running, and a copy taken at launch would be either missing
        // or already dead.
        let liveActivityToken = LiveActivityPushTokenStore.stored()
        if let liveActivityToken { fields["liveActivityToken"] = .string(liveActivityToken) }
        // The address that can start a card rather than end one. Carried even
        // when no card is up: that is exactly the state it is for, and unlike
        // `liveActivityToken` its absence does not mean anything has ended.
        let liveActivityStartToken = LiveActivityStartTokenStore.stored()
        if let liveActivityStartToken { fields["liveActivityStartToken"] = .string(liveActivityStartToken) }
        // The switches in the host's own names, so a type the operator turned
        // off is never sent in the first place. This is the half of the bug this
        // field fixes: while the app is on screen `willPresent` can drop a push
        // the operator does not want, but a background push is drawn by iOS and
        // never asks -- so the only place left to stop it is the host.
        //
        // Read at the moment of sending, like the tokens below: a registration
        // that was already in flight when the switch moved must still carry the
        // switch's newest answer, and this is the same value the next
        // `push.register` would have read anyway.
        //
        // Absent rather than `[]` when nothing is off. The two mean the same
        // thing, and leaving the key out is what an older host -- which has no
        // such field -- already accepts, plus a smaller frame on the common
        // path where the operator has changed nothing.
        let activePushEngine = engineScope?.rawValue ?? host.engine ?? AgentEngine.dsh.rawValue
        let mutedKinds = settings.effectiveMutedKinds(for: activePushEngine)
        if !mutedKinds.isEmpty {
            fields["mutedKinds"] = .array(mutedKinds.map { JSONValue.string($0) })
        }
        let payload = JSONValue.object(fields)
        // Before registering: the widget's only way to know a light phone is
        // light is this record, and the register is what tells the relay to send
        // a push-to-start card. Writing it here means the very first card the
        // relay creates already has the right appearance.
        LiveActivityDeviceAppearanceStore.write(sceneAppearance)
        do {
            _ = try await loggedCall("push.register", payload: payload, on: connection, as: PushRegistrationResult.self)
            // How long the tokens are, never the tokens: see ``ActivityLog``. A
            // Live Activity token is an address for one card on this phone, and
            // the relay can end that card with it; this log is exportable.
            log.add(
                .push,
                "registered with the host: \(token.count) characters, \(PushRegistration.environment), \(PushRegistration.locale)"
                    + "; live activity token "
                    + (liveActivityToken.map { "held (\($0.count) characters)" } ?? "none")
                    + "; start token "
                    + (liveActivityStartToken.map { "held (\($0.count) characters)" } ?? "none")
                    // What the host was told to drop, because the answer to
                    // "the switch is off, why did it arrive" is often that the
                    // registration was made before the switch moved and the
                    // only way to see that from a log is to say what went out.
                    + "; muted: "
                    + (mutedKinds.isEmpty ? "none" : mutedKinds.joined(separator: ", ")),
            )
        } catch {
            // Nothing to show: a phone that cannot be notified is a worse app,
            // not a broken one. Worth a line in the log all the same, because
            // "notifications never arrive" is otherwise indistinguishable from
            // "the host was never told where to send them".
            log.add(.push, "registration failed: \(Self.describe(error))")
        }
        await sendPresence()
    }

    /// Report whether this app is on screen.
    ///
    /// Its own method rather than folded into the registration, because it runs
    /// on every app switch and the registration tells the relay where the phone
    /// is. Together they would put an HTTP request to the relay behind every
    /// switch away from the app.
    ///
    /// Coming back to the foreground is also one of the moments the Live Activity
    /// is decided at, and the most important one: the operator is looking, so a
    /// card left over from a finish nobody's local end reached -- a relay end push
    /// that did not land, an activity from an older build -- comes down for good;
    /// and a session that started while the phone was in a pocket gets its
    /// activity now, because a start is only documented to work from here.
    ///
    /// - Parameter foreground: whether the app is in the foreground.
    func setPresence(foreground: Bool) async {
        self.foreground = foreground
        if foreground {
            liveActivity.appOpened()
            await refreshLiveActivity()
        }
        await sendPresence()
    }

    /// Whether the app last told the host it was on screen.
    private var foreground = true

    private func sendPresence() async {
        guard let connection else { return }
        let payload = JSONValue.object(["foreground": .bool(foreground)])
        _ = try? await loggedCall("push.presence", payload: payload, on: connection, as: AcceptanceResult.self)
    }

    /// Forget this phone's notification endpoint.
    ///
    /// Called when the operator unpairs, so a phone that has been detached stops
    /// being woken for a machine it no longer knows about.
    func forgetPushRegistration() async {
        guard let connection else { return }
        _ = try? await loggedCall("push.unregister", on: connection, as: PushUnregisterResult.self)
        log.add(.push, "asked the host to forget this phone's notification endpoint")
    }

    /// Register for remote notifications if the operator has already agreed.
    ///
    /// Runs on every launch. The prompts above deliberately happen once, and iOS
    /// only offers each permission once anyway -- so somebody who tapped "Don't
    /// Allow" and then changed their mind in iOS Settings would otherwise have
    /// to reinstall the app before a single notification could arrive. Asking
    /// Apple for a token when permission is already granted costs nothing and
    /// closes that hole.
    func ensurePushRegistration() async {
        // APNs is the official relay's push channel. A self-hosted deployment
        // has no APNs key -- the contract says so -- and a token registered
        // against a server that cannot send is a registration into nothing.
        guard !isSelfHosted else {
            PushRegistration.storedToken = nil
            return
        }
        guard PushRegistration.isMobile else {
            // A Mac Catalyst / Designed-for-iPad / simulator build shares the
            // Mac's notification centre. It must not register as a phone, and
            // a registration left by an earlier build should be retired.
            PushRegistration.storedToken = nil
            if let connection {
                _ = try? await loggedCall(
                    "push.unregister",
                    on: connection,
                    as: PushUnregisterResult.self,
                )
            }
            log.add(.push, "not a mobile install; no push registration kept")
            return
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
        else {
            // Forgets a token from a previous grant. The operator can revoke
            // permission in iOS Settings at any time, and a token that outlives
            // the permission is a row on the computer's roster that pushes into
            // nothing.
            PushRegistration.storedToken = nil
            log.add(.push, "no notification permission (\(settings.authorizationStatus.rawValue)); no token kept")
            return
        }
        log.add(.push, "notification permission is in place; asking Apple for a token")
        await Permissions.registerForRemoteNotifications()
    }

    /// Ask for what the app cannot do without, on the first launch after install.
    ///
    /// Two prompts and no more. Notifications, because a phone that cannot be
    /// told anything is a phone the operator has to keep opening; and the local
    /// network, because the direct route to a computer on the same Wi-Fi is refused
    /// silently without it -- which is the worst kind of failure, since the app
    /// looks connected and never is.
    ///
    /// Asked here rather than where each is first needed, because both arrive as
    /// system alerts and an alert during pairing reads as the pairing failing.
    ///
    /// The camera is asked for where it is used -- on the scan button -- and that
    /// is the whole reason this file has a comment about what it leaves out.
    ///
    /// Once ever, tracked in `UserDefaults`: iOS only offers each of these once
    /// anyway, and re-requesting a permission the operator already refused does
    /// nothing but burn a turn.
    func requestFirstRunPermissions() async {
        guard !Self.launchSkipsPermissions else { return }
        guard !UserDefaults.standard.bool(forKey: Self.permissionsAskedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.permissionsAskedKey)
        log.add(.app, "first launch: asking for the permissions the chosen features need")
        // The onboarding page is the place these are decided; only ask for what
        // the operator left switched on. A notification prompt for notifications
        // they just switched off is a prompt that trains them to dismiss prompts.
        if !isSelfHosted, PushRegistration.isMobile, settings.values.notifications.suppressed.isEmpty {
            await Permissions.requestNotifications()
            // Only if the answer was yes. Registering regardless gave a phone that
            // tapped "Don't Allow" a token anyway, which it then handed to the computer --
            // so the host logged a healthy registration for a phone that could never
            // show the notification it was being sent.
            await ensurePushRegistration()
        }
        // The LAN switch is asked where it is used. Off means no prompt at launch;
        // turning it on in the guide or Settings asks once, then.
        if settings.values.localNetworkFirst {
            await Permissions.requestLocalNetwork()
        }
    }

    /// Whether this launch should skip the system prompts.
    ///
    /// For UI tests, which run against a fresh install and would otherwise be
    /// answered by a system alert instead of by the app.
    private static var launchSkipsPermissions: Bool {
        ProcessInfo.processInfo.arguments.contains("-mizarSkipPermissionPrompts")
    }

    /// Where "the operator has been asked" is remembered.
    private static let permissionsAskedKey = "mizar.permissionsAsked"

    /// Download everything once, with the whole screen reporting how it is going.
    ///
    /// `defer`, not a happy-path assignment: a cancelled load -- and a phone
    /// switching away mid-download is the ordinary case -- must not leave the
    /// full-screen progress view up for good.
    private func runFirstLoad() async {
        firstLoad = true
        defer { firstLoad = false }
        // The cache first, so the palette has content from the first frame; the
        // delta is a background read and a computer that cannot answer it must
        // not delay or fail the download. `finishAdopting` has already done the
        // same load for its own reasons, and this one is a no-op then.
        if let hostId = host?.hostId {
            loadCachedAgentSkills(for: hostId)
        }
        Task { await syncAgentSkills(force: false) }
        await syncAllConversations()
    }

    /// Complete pairing with a scanned target.
    ///
    /// A QR from plugin 0.8.5 on carries two routes to the same computer: the
    /// direct address it is listening on, and the relay its room is reachable
    /// through. Only one of them can answer for a given phone -- cellular, a
    /// Wi-Fi that isolates clients, and a refused local-network permission all
    /// rule out the direct one -- so pairing tries the whole plan and fails only
    /// when no route gets an answer. ``PairingClient`` owns the fallback rule;
    /// this method logs each route that failed, then opens the first socket over
    /// the route that worked.
    ///
    /// - Parameters:
    ///   - target: the decoded QR payload.
    ///   - deviceName: what to call this device in the host's roster.
    /// - Returns: the stored pairing, or `nil` when it failed. The failure is
    ///   also on `phase` and in the log, which is where the screens read it;
    ///   this return is for callers that need to know *that* it failed (the
    ///   self-hosted guide, whose page keeps the operator on the code field).
    @discardableResult
    func pair(with target: PairingTarget, deviceName: String) async -> PairedHost? {
        guard !isUnpairing else { return nil }
        let authorizationAtStart = liveActivityAuthorizationRevision
        let unpairAtStart = liveActivityUnpairRevision
        phase = .connecting
        // A naming prompt for a *previous* machine must not survive into this
        // pairing. It is presented over the main screen, and when the machine
        // underneath it is replaced its content looks up the host and finds
        // either the wrong one or none -- an empty sheet that does not draw a
        // skip button and quietly keeps the next sheet from being presented.
        // The operator cannot see it and cannot dismiss it, and the model picker
        // then does nothing when tapped. Clearing the request dismisses it; the
        // new machine asks for its own name after it has connected.
        pendingNameHostId = nil
        do {
            guard let prepared = try await preparePairing(
                target: target,
                deviceName: deviceName,
                authorizationAtStart: authorizationAtStart,
                unpairAtStart: unpairAtStart,
            ) else {
                return nil
            }
            let paired = prepared.host
            let storedHosts = try await credentials.loadAll()
            guard !isUnpairing,
                  liveActivityUnpairRevision == unpairAtStart,
                  !forgottenLiveActivityHosts.contains(paired.hostId) else { return nil }
            hosts = storedHosts.sorted { $0.pairedAt < $1.pairedAt }
            // A pairing is the operator saying "this is my computer, on this
            // network". Both transport switches default to off, and the route
            // planner gates a direct endpoint on `localNetworkFirst` -- so the
            // first connect after scanning the code on the computer's own screen
            // was refused with "The transport switches are off, so there is no
            // route to this computer", on a phone that had just been shown that
            // address. The switches the pairing implies are turned on for it; the
            // operator can still turn either back off in settings.
            if paired.authority != nil {
                if !settings.values.localNetworkFirst {
                    settings.values.localNetworkFirst = true
                }
                if !settings.values.directConnection {
                    settings.values.directConnection = true
                }
            }
            // Pairing a second machine is a change of machine like any other, and
            // it used to leave the first one's socket open: the new connection
            // replaced the reference without closing what it replaced, and every
            // value scoped to the old host stayed in memory. Dropping the
            // connection first makes "what belongs to one computer" the same rule on
            // the launch-pairing path as it is on the host list.
            reconnectInvalidation &+= 1
            disconnectCurrent()
            modelChoice = [:]
            host = paired
            LastOpenedHostStore.store(paired.hostId)
            // The initializing screen takes over here, not at the download:
            // between the pairing and the download there is a connect, and the
            // shell it would briefly expose has nothing to draw yet. From the
            // operator's side the scan landed straight into "Setting up".
            firstLoad = true
            // Offered once, now, while the operator still knows which machine
            // they just scanned. The connection is opened first so the name is
            // asked for over a working screen rather than a spinner, and over the
            // route that just paired so a working pairing does not spend the
            // other route's timeout before using the one that answered.
            try await connect(using: paired, preferring: prepared.endpoint)
            // The history comes down before anything else, and this time it is
            // the whole screen.
            //
            // It used to be a background task with a spinner in a toolbar, on
            // the reasoning that the operator should see the app working rather
            // than a dialog. Measured against a real pairing, the opposite is
            // true: until this has run, every screen is empty -- no sessions, no
            // titles, no figures -- and an empty app is indistinguishable from a
            // broken one. A first pairing is the one moment where a progress
            // dialog is the honest thing to show.
            //
            // Also before the naming prompt: that prompt belongs to the session
            // screen, and the session screen is not in the hierarchy while this
            // is.
            await runFirstLoad()
            // And a beat before the prompt. The download screen is replaced by
            // the session screen right here, and the session screen may still be
            // closing its sidebar or arriving in its place: a window hung off a
            // layout that is still moving is dismissed by the movement, and the
            // prompt that was meant to be asked once is gone before it can be
            // answered. Short enough that nobody notices, long enough that the
            // screen is still.
            try? await Task.sleep(for: .milliseconds(700))
            if !Self.skipNaming { pendingNameHostId = paired.hostId }
            return paired
        } catch {
            if error is CancellationError || Task.isCancelled {
                // The task that started this pairing went away (a view rebuilt
                // while the handshake was in flight). The pairing did not fail;
                // the next start will try again. Showing "Cannot reach the
                // computer" here is what made a first launch look broken when
                // nothing was.
                log.add(.connection, "pairing cancelled before it finished")
                firstLoad = false
                hasStarted = false
                return nil
            }
            // One line per route that was tried, then the answer to act on. A
            // pairing that fell through the LAN to the relay and then failed
            // there is a different problem from one that never left the phone,
            // and the log is the only place that difference is visible.
            let failure = error as? PairingFailure
            for attempt in failure?.attempts ?? [] {
                log.add(
                    .connection,
                    "pairing route \(Self.routeName(attempt.route.endpoint)) failed: "
                        + Self.describe(
                            attempt.error,
                            authority: attempt.route.address,
                            throughServer: attempt.route.isRelay,
                        ),
                )
            }
            // The error itself, not its `finalError`: `describe` ranks the plan
            // and knows which route each reason came from.
            let message = Self.describe(
                error,
                authority: failure?.attempts.last?.route.address
                    ?? target.authority ?? target.baseURL,
            )
            log.add(.connection, "pairing failed: \(message)")
            // A pairing that died on the way in must not leave the initializing
            // screen up: the failure screen behind it is the one that answers.
            firstLoad = false
            phase = .failed(message)
            return nil
        }
    }

    /// Authorize and persist a self-hosted pairing without adopting it as the
    /// current connection or starting its history download.
    ///
    /// The existing ``pair(with:deviceName:)`` keeps its default behavior. This
    /// entry is for onboarding preparation, where a row must be verified before
    /// the operator chooses which ready computer opens first.
    func prepareOnboardingPairing(
        with target: PairingTarget,
        deviceName: String,
    ) async -> PairedHost? {
        guard !isUnpairing else { return nil }
        let authorizationAtStart = liveActivityAuthorizationRevision
        let unpairAtStart = liveActivityUnpairRevision
        do {
            guard let prepared = try await preparePairing(
                target: target,
                deviceName: deviceName,
                authorizationAtStart: authorizationAtStart,
                unpairAtStart: unpairAtStart,
            ) else { return nil }
            let stored = try await credentials.loadAll()
            guard !isUnpairing,
                  liveActivityUnpairRevision == unpairAtStart,
                  !forgottenLiveActivityHosts.contains(prepared.host.hostId)
            else { return nil }
            hosts = stored.sorted { $0.pairedAt < $1.pairedAt }
            return prepared.host
        } catch {
            log.add(.connection, "onboarding pairing failed: \(Self.describe(error))")
            return nil
        }
    }

    private struct PreparedPairing {
        let host: PairedHost
        let endpoint: PairedHost.Endpoint
    }

    /// Perform the pairing handshake and persist its credential. Adoption and
    /// first-load side effects stay with the caller.
    private func preparePairing(
        target: PairingTarget,
        deviceName: String,
        authorizationAtStart: UInt64,
        unpairAtStart: UInt64,
    ) async throws -> PreparedPairing? {
        // The handshake may go through the developer relay, but the stored record
        // keeps the route the code carried.
        let dialTarget = DeveloperRelay.rewriting(target)
        log.add(
            .connection,
            "pairing with \(dialTarget.authority ?? dialTarget.baseURL ?? "unknown address") as \(deviceName)",
        )
        let client = PairingClient(
            makeTransport: { URLSessionHTTPTransport(timeout: $0.timeout) },
            headers: pairingHeaders,
        )
        let outcome = try await client.pair(
            target: dialTarget,
            deviceName: deviceName,
            deviceModel: Self.deviceModel,
        )
        let paired = outcome.host.recordingRoutes(
            authority: target.authority,
            baseURL: target.baseURL,
        )
        guard pairingStillAuthorized(
            hostId: paired.hostId,
            authorizationAtStart: authorizationAtStart,
            unpairAtStart: unpairAtStart,
        ) else { return nil }
        try await credentials.save(paired)
        guard pairingStillAuthorized(
            hostId: paired.hostId,
            authorizationAtStart: authorizationAtStart,
            unpairAtStart: unpairAtStart,
        ) else {
            try? await credentials.remove(paired)
            return nil
        }
        authorizeLiveActivityHost(paired.hostId)
        log.add(
            .connection,
            "paired with \(paired.hostName) (\(paired.hostId)) over "
                + Self.routeName(outcome.route.endpoint),
        )
        log.add(.connection, "pairing saved: token \(paired.deviceToken.count) chars")
        return PreparedPairing(host: paired, endpoint: outcome.route.endpoint)
    }

    /// The identity headers a pairing attempt carries.
    ///
    /// The relay's own traffic bookkeeping: the install id, and the account
    /// hash when there is one. A self-hosted relay is somebody else's server
    /// with no account store, so it gets the install id alone -- never the
    /// account hash, and (see ``AccountController/identity``) never the session
    /// token.
    private var pairingHeaders: [String: String] {
        if isSelfHosted {
            return RelayIdentity.guest(clientId: account.installId).headers
        }
        return account.identity.headers
    }

    private typealias Answered = ConnectionCoordinator.Answered
    private typealias LaunchFailure = ConnectionCoordinator.Failure

    /// Put a connection failure on screen, and keep it apart from request errors.
    ///
    /// The two are shown by one banner (``problem``) but they are not the same
    /// fact, and a request that fails because the socket is gone must not
    /// overwrite the sentence that says why the socket is gone.
    ///
    /// - Parameters:
    ///   - error: what the dial failed with.
    ///   - authority: the address that was being dialled, when known.
    private func failConnection(_ error: any Error, authority: String? = nil) {
        scheduleLiveActivityDisconnectSweep()
        if connection == nil {
            connectionLostAt = Date()
            refreshHostLiveness()
        }
        let message = Self.describe(error, authority: authority)
        connectionError = message.isEmpty ? nil : message
        linkFailure = linkStatus(for: error, authority: authority)
        phase = .failed(message)
    }

    /// The link bar's reading of a dial that failed.
    ///
    /// The same ranking the sentence uses: a plan of routes is represented by
    /// the attempt that proves the most, so the cross and the words agree about
    /// which half of the trip is being described.
    ///
    /// - Parameters:
    ///   - error: what the dial threw.
    ///   - authority: the address it was dialling, when known.
    /// - Returns: the bar's status, or `nil` when the error says nothing about a
    ///   link (a cancelled task, for one).
    private func linkStatus(for error: any Error, authority: String?) -> LinkStatus? {
        if let failure = error as? LaunchFailure {
            let attempts = failure.attempts.map {
                RouteFailure(
                    isRelay: ReconnectPlan.isRelay($0.route),
                    address: Self.routeDescription($0.route).address,
                    error: $0.error,
                )
            }
            guard let best = Self.best(of: attempts) else { return nil }
            return LinkStatus.failure(best.error, authority: best.address, isRelay: best.isRelay)
        }
        if error is MizarError {
            // The guard inside ``connect(using:preferring:)``: no address to
            // dial, or every route the pairing has is switched off. Nothing was
            // dialled, so the cross sits on the phone's own side of the picture.
            let topology = LinkStatus.plannedTopology(for: host)
            return LinkStatus(
                topology: topology,
                connected: false,
                broken: topology == .relay ? .phoneToRelay : .phoneToComputer,
                label: .computerUnreachable,
            )
        }
        guard let authority else { return nil }
        return LinkStatus.failure(error, authority: authority, isRelay: false)
    }

    /// Which picture a live route draws.
    ///
    /// Only the relay adds a device: a LAN address, a tailnet one and a punched
    /// path all end at the computer itself, and drawing the relay beside them
    /// would claim a hop the frames do not take.
    private static func topology(of endpoint: PairedHost.Endpoint) -> LinkStatus.Topology {
        if case .relay = endpoint { return .relay }
        return .direct
    }

    /// Open the socket, then adopt the first route that answers.
    ///
    /// Three things happen in order: the cached index is loaded before any
    /// switch is read, so the first screen has a list as soon as a link exists;
    /// the route list, with each route's wait, is
    /// ``ConnectionCoordinator/launchPlan(endpoints:active:allowingLocalNetwork:allowingDirectPath:p2pOnly:)``'s
    /// decision; and the winner is installed only after the race resolves.
    ///
    /// - Parameters:
    ///   - host: the pairing to connect with.
    ///   - preferred: the route that just answered, when this connect follows a
    ///     pairing; `nil` opens the pairing's own order.
    @discardableResult
    private func connect(
        using host: PairedHost,
        preferring preferred: PairedHost.Endpoint? = nil,
    ) async throws -> Bool {
        phase = .connecting
        // A new dial is not the last one: the bar goes back to "connecting"
        // rather than keeping the cross from the attempt before it.
        linkFailure = nil
        // The agent this connection is for, before anything reads a list. Every
        // dial comes through here -- a launch, a tap on the computer list, a
        // reconnect after the relay moved -- and the choice belongs to the
        // pairing, so deriving it here is what keeps a relaunch from falling
        // back to "all agents" and drawing three agents' folders under one name.
        engineScope = host.engine.flatMap(AgentEngine.init(rawValue:))
            ?? Self.defaultEngine(for: host)
        surfaceScope = Self.storedSurface(for: host.hostId, engine: engineScope)
        // Before the first request, not after it. Everything below waits on a
        // machine that may be asleep, and a session list that is empty until a
        // round trip lands is empty for as long as the round trip takes -- which
        // on a phone is how the operator spends the first several seconds of
        // every launch.
        await loadIndex(for: host.hostId)
        // The pairing's order when nothing is preferred; the route that just
        // answered in front of it when something is. Which routes may be dialled
        // and in what order is the coordinator's decision, so a launch, an open
        // and a reconnect cannot disagree about it.
        log.add(.connection, "connecting with token \(host.deviceToken.count) chars")
        let launch = connectionCoordinator.launchPlan(
            endpoints: host.endpoints,
            active: preferred,
            allowingLocalNetwork: settings.localNetworkFirst,
            allowingDirectPath: settings.directConnection,
            p2pOnly: Self.p2pOnlyDialRequested,
        )
        log.add(
            .connection,
            "connect: routes \(launch.isEmpty ? "none" : launch.routes.map(Self.routeName).joined(separator: ","))"
                + " · switches lan \(settings.localNetworkFirst ? "on" : "off")"
                + " p2p \(settings.directConnection ? "on" : "off")"
                + " · key \(host.netEndpointId == nil ? "none" : "present")",
        )
        guard !launch.isEmpty else {
            // Two different silences, told apart: a pairing with no address at
            // all, and one whose every address the operator has switched off.
            // The second is fixable from the settings screen and says so.
            let error = host.endpoints.isEmpty
                ? MizarError(code: "NO_ENDPOINT", message: "this pairing has no address to dial")
                : MizarError(
                    code: "ROUTE_NOT_ALLOWED",
                    message: String(
                        localized: "The transport switches are off, so there is no route to this computer. Turn on the local network or the direct connection to reconnect.",
                    ),
                )
            phase = .failed(Self.displayMessage(for: error))
            throw error
        }

        // The waits themselves are the coordinator's schedule; this only says
        // them out loud. One line for the whole race, listing the plan's routes
        // in list order -- which is not always start order: a preferred relay
        // leads the list and still waits behind a direct address later in it.
        // The log used to carry a "dialling" line per attempt; with the attempts
        // overlapping that is now a plan rather than a sequence. `makeConnection`
        // neither awaits nor logs, so opening the sockets after this line does
        // not move anything visible.
        let dialPlan = launch.dials.map { dial in
            dial.delay > .zero
                ? "\(Self.routeName(dial.endpoint)) after \(dial.delay)"
                : Self.routeName(dial.endpoint)
        }
        log.add(.connection, "dialling " + dialPlan.joined(separator: " and "))

        let answer: Answered
        do {
            // The coordinator owns the race; the transport policy stays here, so
            // it receives nothing but a way to make one socket per route.
            answer = try await connectionCoordinator.launch(
                launch,
                makeConnection: { endpoint in
                    makeConnection(host: host, endpoint: endpoint)
                },
                onFailure: { endpoint, error in
                    self.log.add(
                        .connection,
                        "route \(Self.routeName(endpoint)) failed: "
                            + Self.describe(
                                error,
                                authority: Self.routeDescription(endpoint).address,
                                throughServer: ReconnectPlan.isRelay(endpoint),
                            ),
                    )
                },
            )
        } catch let failure as LaunchFailure {
            log.add(.connection, "no route reached \(host.hostName); \(launch.dials.count) tried")
            // The failure is thrown rather than its last error: the caller may
            // have to describe it again, and only the plan knows which route
            // each reason came from.
            let message = Self.describe(failure)
            connectionError = message.isEmpty ? nil : message
            linkFailure = linkStatus(for: failure, authority: nil)
            phase = .failed(message)
            throw failure
        }
        return await adopt(answer, host: host)
    }

    /// Whether a cable-attached test asked for the punched route alone.
    ///
    /// Read here because the launch argument is a condition of this process,
    /// applied by the coordinator because it filters the route plan. Keeping the
    /// read out of the coordinator is what lets the plan be tested with the flag
    /// passed in rather than mutated globally.
    private static var p2pOnlyDialRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-mizarP2POnly")
        #else
        false
        #endif
    }

    /// Make an answered route the app's connection, and load the first screen.
    ///
    /// Everything that follows a handshake, in the order the screens need it:
    /// the socket becomes the app's, the route becomes the one the footer and
    /// the next reconnect read, and only then is the first data asked for.
    ///
    /// - Parameters:
    ///   - answer: the route that answered, with its open connection.
    ///   - host: the pairing it belongs to.
    private func adopt(_ answer: Answered, host: PairedHost) async -> Bool {
        browsingOfflineAgent = false
        // A new subject, before the state below rather than after it:
        // everything here reads and writes host-scoped state, and the epoch is
        // what says which socket that state belongs to.
        installConnection(answer.connection)
        welcome = answer.welcome
        rememberVerifiedCanonicalHost(host, welcome: answer.welcome)
        log.add(
            .connection,
            "connected to \(answer.welcome.hostName), protocol "
                + "\(answer.welcome.protocolVersion), over \(Self.routeName(answer.endpoint))",
        )
        activeEndpoint = answer.endpoint
        // A connection that landed on the alternate relay is the repair for a
        // stale stored URL: remember the one that actually answered before the
        // next reconnect starts from the old address again.
        if case .relay(let baseURL) = answer.endpoint, host.baseURL != baseURL {
            await rememberRelayBaseURL(baseURL)
        }
        let directoryLoaded = await finishAdopting()
        // A launch that lands on the relay should ask the LAN question in the
        // same second, not thirty seconds later. On a phone whose computer is on
        // the same hotspot, the resident watch was the difference between a
        // 1.4 s relay link and a 20 ms direct one -- and a user who opened the
        // app right after launch saw "via relay" and concluded LAN was broken.
        if case .relay = answer.endpoint, settings.values.localNetworkFirst {
            Task { [weak self] in await self?.scanForLocalNetwork() }
        }
        return directoryLoaded
    }

    /// The on-device agent's handshake has completed: the same tail as a computer.
    private func adoptLocal(_ started: LocalAgentController.Started) async {
        // A new subject, exactly as a socket is: the epoch is what says whose
        // answers the host-scoped state belongs to.
        installConnection(started.connection)
        welcome = started.welcome
        log.add(
            .connection,
            "connected to the on-device agent (\(started.welcome.hostName)), protocol "
                + "\(started.welcome.protocolVersion), in process",
        )
        // No route: the frames never leave the process, so there is no address
        // to name and nothing to switch between.
        activeEndpoint = nil
        _ = await finishAdopting()
    }

    /// Everything a freshly handshaken connection needs, whoever it is to.
    ///
    /// Split out so the two adopters cannot drift: the session list, the poll
    /// and the ready phase are the same facts whether the frames came off a
    /// socket or out of this process.
    private func finishAdopting() async -> Bool {
        // Register before the first snapshot read. Events emitted while
        // host.info is in flight are merged by the presence ordering state.
        await startEventListening()
        // A link is open, so whatever the last dial failed with is no longer
        // what is wrong.
        connectionError = nil
        linkFailure = nil
        cancelLiveActivityDisconnectSweep()
        phase = .ready
        // What this machine last said about its skills, before the session list
        // is read: the palette can open on the cache while the network is still
        // working. Host-scoped, so a switch never draws the old machine's list.
        if let hostId = currentTag?.hostId {
            loadCachedAgentSkills(for: hostId)
        }
        // A launch's first read, and a reconnect's -- both automatic. The button
        // that a person would have tapped instead shows itself working; see
        // ``autoRefreshing``.
        beginAutomaticRefresh()
        let directoryLoaded = await refreshSessions(reconnectingIfNeeded: false)
        endAutomaticRefresh()
        // Both are about reaching the phone from a computer: the push
        // registration that wakes this app, and the relay tier the host's
        // tunnel should use. The on-device agent has neither -- the kernel
        // answers `push.register` with `{registered: false}` and has no tunnel --
        // so this is one place the two hosts genuinely differ.
        if !isLocalAgentMode {
            // After the session list, so the first screen is not waiting on a
            // registration the operator never asked for. A round trip, not a
            // dependency: the app works identically whether or not it lands.
            await syncPushRegistration()
            // The plan may have changed while the app was unpaired or offline;
            // the first live socket is the first chance to align the tunnel's
            // relay.
            await syncRelayTier()
        }
        await startInteractionPoll(skipFirstCatalogRead: directoryLoaded)
        // The cold-launch half of "refresh on entering the app": the return path
        // has its own call in ``refreshAfterReturning()``, and the throttle makes
        // the two harmless when both fire for one launch. Background, because
        // the screen is already usable and a skill list is never worth a wait.
        Task { await syncAgentSkills(force: false) }

        if let requested = Self.launchSelectedSession {
            selectedSessionId = requested == "first" ? sessions.first?.sessionId : requested
        }
        await recoverSubmittedSessionCreates()
        await refreshOpenSessionAuthority()
        // The home page's figures are about the computer we just reached; load
        // them now rather than waiting for the home screen to appear.
        Task { await loadUsageOverview() }
        return directoryLoaded
    }

    /// Build a connection for one route, not yet opened.
    ///
    /// The leash is per route, and it is what bounds a launch that has only one
    /// way in: the direct address gets six seconds because a local network that
    /// is going to answer at all answers quickly, and the relay gets twenty
    /// because a relay that is reachable but slow is still worth waiting for.
    /// When both are racing, the losing route is cancelled rather than timed
    /// out, so these numbers decide the lone-route case and the winner's
    /// patience -- not how long a fallback takes.
    ///
    /// - Parameters:
    ///   - host: the pairing to connect with.
    ///   - endpoint: which route to take.
    /// - Returns: the connection.
    private func makeConnection(
        host: PairedHost,
        endpoint: PairedHost.Endpoint,
    ) -> MizarConnection {
        // Developer mode is applied here and nowhere else in the dial path:
        // every foreground socket -- a launch, a reconnect, a pairing's first
        // connect -- is built by this function, after the pairing was read from
        // the credential store and before the transport exists. The stored
        // record is untouched, so turning the hidden switch off restores the
        // online relay on the next dial. See ``DeveloperRelay``.
        let host = DeveloperRelay.rewriting(host)
        let endpoint = DeveloperRelay.rewriting(endpoint)
        // Only the direct attempt gets a short leash. A relay that is reachable
        // but slow should be waited for rather than abandoned for a route that
        // has already been ruled out.
        let timeout: TimeInterval
        switch endpoint {
        case .direct: timeout = 6
        case .relay: timeout = 20
        // The punch budget the kernel enforces is three seconds; five here leaves
        // room for a signaling channel that has to open first, and still bounds
        // the attempt to something shorter than the relay it may fall back to.
        case .p2p: timeout = 5
        }

        // The relay meters traffic by the two identity headers on the upgrade.
        // A direct connection goes to the operator's own computer over their own
        // network and is metered by nobody, so it carries none: sending an
        // account hash to a host that does not need it would be a credential
        // derivative leaving the phone for no reason.
        //
        // The paid relay is the one host that also needs proof: it refuses to
        // carry a session unless the account behind it is paying, and only the
        // token can answer that. So the token goes there and nowhere else — a
        // free relay would have nothing to verify it against.
        let relayHeaders: [String: String]
        switch endpoint {
        case .direct, .p2p:
            // A punched connection's bytes never reach the relay: it carries the
            // candidates and then gets out of the way. Sending it the account
            // hash on a socket it does not carry would be a credential
            // derivative leaving the phone for nothing.
            relayHeaders = [:]
        case .relay(let baseURL):
            // A self-hosted relay has no account store: the install id is the
            // whole identity it may be given, and no session token is sent.
            var headers = isSelfHosted
                ? RelayIdentity.guest(clientId: account.installId).headers
                : account.identity.headers
            if !isSelfHosted, AccountClient.isAccountHost(baseURL) {
                headers.merge(account.identity.sessionHeaders) { _, new in new }
            }
            relayHeaders = headers
        }

        // The punched route's bytes skip the relay, but its *signaling* channel
        // goes through the relay's room -- and the relay's paywall applies to
        // that path exactly as it does to the data socket. Without these
        // headers the signal upgrade is refused with 401 before the desktop
        // ever sees a hello, which looks exactly like "the punch does not work".
        // The device token is not this: the relay knows nothing about it.
        let signalHeaders: [String: String]
        switch endpoint {
        case .p2p(let relayBaseURL, _):
            var headers = isSelfHosted
                ? RelayIdentity.guest(clientId: account.installId).headers
                : account.identity.headers
            if !isSelfHosted, AccountClient.isAccountHost(relayBaseURL) {
                headers.merge(account.identity.sessionHeaders) { _, new in new }
            }
            signalHeaders = headers
        case .direct, .relay:
            signalHeaders = [:]
        }

        let configuration: MizarConnection.Configuration
        switch endpoint {
        case .direct(let authority):
            configuration = .init(
                authority: authority,
                token: host.deviceToken,
                appVersion: Self.appVersion,
                deviceModel: Self.deviceModel,
                // The agent this pairing was opened for. The computer filters
                // everything it sends by it, and a token the relay scoped wins
                // over it on the computer's side, so this cannot widen anything.
                engine: host.engine,
                // Which account this phone is signed in to, when it is. A
                // computer signed in to another one refuses the socket.
                accountId: isSelfHosted ? nil : account.session?.profile.id,
                // The handshake is given the same leash as the dial. A socket
                // that opens and then says nothing is otherwise a screen stuck
                // on "Connecting…" for as long as the process lives, and this
                // route has already been given its chance by then.
                handshakeTimeout: .seconds(timeout),
                relayHeaders: relayHeaders,
            )
        case .relay(let baseURL):
            configuration = .init(
                authority: nil,
                token: host.deviceToken,
                appVersion: Self.appVersion,
                deviceModel: Self.deviceModel,
                engine: host.engine,
                accountId: isSelfHosted ? nil : account.session?.profile.id,
                baseURL: baseURL,
                handshakeTimeout: .seconds(timeout),
                relayHeaders: relayHeaders,
            )
        case .p2p(let relayBaseURL, let endpointId):
            configuration = .init(
                authority: nil,
                token: host.deviceToken,
                appVersion: Self.appVersion,
                deviceModel: Self.deviceModel,
                engine: host.engine,
                accountId: isSelfHosted ? nil : account.session?.profile.id,
                handshakeTimeout: .seconds(timeout),
                relayHeaders: relayHeaders,
                p2p: P2PRoute(relayBaseURL: relayBaseURL, endpointId: endpointId),
            )
        }

        // Which wire the frames travel on. A punched route is the same Mizar
        // protocol over a UDP stream the kernel negotiated, so the connection
        // above is unchanged and only the transport differs — which is what the
        // kernel's transport seam was for.
        let makeTransport: @Sendable () -> any WebSocketTransport
        switch endpoint {
        case .direct, .relay:
            makeTransport = { URLSessionWebSocketTransport(timeout: timeout) }
        case .p2p(let relayBaseURL, _):
            makeTransport = {
                P2PWebSocketTransport(
                    makeEngine: {
                        // Derived from the device token, so the identity is
                        // stable for the life of the pairing and needs no
                        // storage of its own.
                        MizarNetQUICEngine(identity: .device(forDeviceToken: host.deviceToken))
                    },
                    makeSignaling: {
                        guard let url = PairingURI.relaySignalWebSocketURL(baseURL: relayBaseURL) else {
                            throw MizarNetError.signalingFailed(reason: "the room does not form a URL")
                        }
                        let channel = WebSocketSignalingTransport(
                            socket: URLSessionWebSocketTransport(timeout: timeout),
                        )
                        try await channel.open(url: url, headers: signalHeaders)
                        return channel
                    },
                    // The desktop's signal endpoint says nothing until it
                    // knows whose channel this is, so the same token that
                    // authenticates the Mizar handshake goes first.
                    deviceToken: host.deviceToken,
                )
            }
        }

        return MizarConnection(configuration: configuration, makeTransport: makeTransport)
    }

    /// Why the last usage read failed, when it did.
    ///
    /// Separate from ``lastError`` because the usage screen needs to tell two
    /// things apart that both arrive as "no stats": a session that has never
    /// sent a request, and a read that did not happen. It showed the first for
    /// both, so a failure was reported to the operator as a fact about their
    /// session -- "This session has not sent a request" -- which is untrue and
    /// unfalsifiable from the screen. That is why "the usage query does not
    /// work" could not be diagnosed: the app was asserting the answer.
    private(set) var statsError: String?

    /// Why the last conversation read produced nothing, when it failed.
    ///
    /// The companion of ``statsError`` and for the same reason: "we could not
    /// ask" and "there is nothing there" are different answers, and the screen
    /// was giving the second for both.
    private(set) var conversationError: String?

    /// Why the last goal/plan read failed, when it did.
    ///
    /// Debug-only, and for the same reason as ``statsError``: "this session has
    /// no goal" and "the goal could not be read" look identical once the cards
    /// are absent, and only the second one is worth asking about again. Nothing
    /// in the UI draws this.
    private(set) var goalPlanError: String?

    /// How a route reads in a log line.
    ///
    /// - Parameter endpoint: the route.
    /// - Returns: e.g. `direct 127.0.0.1:19390` or `relay https://…`.
    private static func routeName(_ endpoint: PairedHost.Endpoint) -> String {
        let described = routeDescription(endpoint)
        return "\(described.name) \(described.address)"
    }

    /// A route's kind and address, apart, for the archive.
    ///
    /// Separate from ``routeName(_:)`` because the JSON has somewhere to put each
    /// and a log line does not: `"route": "relay"` beside
    /// `"address": "wss://…"` is queryable, and one string is not.
    ///
    /// - Parameter endpoint: the route.
    /// - Returns: the kind, and the address it dials.
    private static func routeDescription(_ endpoint: PairedHost.Endpoint) -> (name: String, address: String) {
        switch endpoint {
        case .direct(let authority): ("direct", authority)
        // Named for what it is, not for the relay it borrows: `"p2p"` in the
        // archive is the answer to "did the direct path work", and calling it a
        // relay would make that question unanswerable.
        case .p2p(let relayBaseURL, let endpointId):
            ("p2p", "\(endpointId) via \(relayBaseURL)")
        case .relay(let baseURL): ("relay", baseURL)
        }
    }

    /// What the host's device roster calls this install.
    ///
    /// `UIDevice.name` returns the model name ("iPhone" or "iPad") on iOS 16+
    /// unless the app holds the user-assigned-name entitlement, so both an
    /// iPhone and an iPad used to pair as "iPhone" -- the host had two identical
    /// rows and no way to tell which was which. The idiom is what the roster
    /// needs; a name the person actually chose wins over it.
    static var deviceName: String {
        let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        let reported = UIDevice.current.name
        if !reported.isEmpty, reported != "iPhone", reported != "iPad" {
            return reported
        }
        return idiom
    }

    /// The hardware model, for the host's device roster and the log.
    static var deviceModel: String {
        #if targetEnvironment(simulator)
        "iOS Simulator"
        #else
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        let identifier = mirror.children.reduce(into: "") { partial, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            partial.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? "iPhone" : identifier
        #endif
    }

    /// The app's marketing version.
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    /// The build number, which is what tells two builds of one version apart.
    static var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }

    /// Version and build in one line, as the About section and the log show it.
    static var versionLine: String { "\(appVersion) (\(appBuild))" }

    /// The launch flags this process was started with, by name.
    ///
    /// Names, not values. `-mizarPairURI` carries a pairing code, and both this
    /// line and the archive it travels into exist to be read by somebody else.
    /// The scrubber in `MizarKit` would catch the code; not writing it is better
    /// than catching it.
    /// Whether a debug launch asked to skip the one-time computer name prompt.
    ///
    /// The prompt is anchored to the sidebar button and is offered when the
    /// drawer closes on a conversation; the UI suite opens conversations by
    /// tapping rows, so it arrives exactly when a test is looking for the
    /// conversation's toolbar and covers it. The real prompt has its own test.
    static var skipNaming: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-mizarSkipNaming")
        #else
        false
        #endif
    }

    static var launchFlags: [String] {
        ProcessInfo.processInfo.arguments.filter { $0.hasPrefix("-") }
    }

    /// Whether an error is something the operator should be told about.
    ///
    /// A cancelled task is not a failure: it is a screen that went away or a
    /// request that got superseded, and both happen constantly in a list that
    /// reloads as you scroll. Showing them put "未能完成操作。（CancellationError
    /// 错误1。）" on screen for something nobody did wrong.
    ///
    /// - Parameter error: the error to judge.
    /// - Returns: whether to surface it.
    private static func isWorthReporting(_ error: any Error) -> Bool {
        if error is CancellationError { return false }
        if let urlError = error as? URLError, urlError.code == .cancelled { return false }
        return true
    }

    /// Render an error for a human.
    ///
    /// `String(describing:)` on a `URLError` produces the entire `UserInfo`
    /// dictionary, which is what this screen used to show: a page of
    /// `_kCFStreamErrorCodeKey=-2102` that is accurate and useless. A failure to
    /// reach a tailnet address now says so and names the fix.
    ///
    /// A plan of routes is described by the failure worth showing rather than by
    /// whichever error reached this function: see ``describe(failure:)``.
    ///
    /// - Parameters:
    ///   - error: the error to describe.
    ///   - authority: the address that was being reached, when known.
    ///   - throughServer: whether a relay sat between this phone and the computer.
    /// - Returns: text to put in front of the operator.
    private static func describe(
        _ error: any Error,
        authority: String? = nil,
        throughServer: Bool = false,
    ) -> String {
        if !isWorthReporting(error) { return "" }
        // A plan of routes carries its own addresses; the caller's `authority` is
        // one of them at best, and describing a relay's answer against the LAN
        // address is how the wrong sentence used to win.
        if let failure = error as? LaunchFailure {
            return describe(
                failure: failure.attempts.map {
                    RouteFailure(
                        isRelay: ReconnectPlan.isRelay($0.route),
                        address: routeDescription($0.route).address,
                        error: $0.error,
                    )
                },
            )
        }
        if let failure = error as? PairingFailure {
            return describe(
                failure: failure.attempts.map {
                    RouteFailure(isRelay: $0.route.isRelay, address: $0.route.address, error: $0.error)
                },
            )
        }
        if let mizar = error as? MizarError, !throughServer {
            // A host's own refusal is its answer, and the hop cannot improve on
            // it. Over a relay the diagnosis still runs, because a handshake
            // that never completed is the one host-shaped failure that is really
            // about the hop.
            return Self.displayMessage(for: mizar)
        }
        if let refused = error as? WebSocketUpgradeRefused {
            return String(format: String(localized: "The connection was refused with HTTP %lld."), refused.status)
        }
        guard let authority else { return error.localizedDescription }
        return ConnectionDiagnosis.of(
            error,
            authority: authority,
            over: throughServer ? .server : .direct,
        ).message
    }

    /// A host refusal, in the operator's language.
    ///
    /// The wire's ``MizarError/message`` is a log line and is English. For a
    /// code this build knows, the app owns the sentence; an unknown code (a
    /// newer host) keeps the host's detail rather than inventing a meaning.
    static func displayMessage(for error: MizarError) -> String {
        // Codes this app raises itself are not in the host's protocol table.
        // They used to fall into the unknown-code tail, so a Chinese app showed
        // "The computer reported an error: not connected to the computer."
        switch error.code {
        case "NO_CONNECTION", "SOCKET_CLOSED":
            return String(localized: "Not connected to the computer.")
        case "PREVIEW_LOCKED":
            return String(localized: "The file preview is not available right now.")
        case "NO_ENDPOINT":
            return String(localized: "This pairing has no address to dial.")
        default:
            break
        }
        guard let known = error.known else {
            // A newer host's code: keep its detail, inside a sentence the
            // operator can read. The detail itself is the host's English.
            return error.message.isEmpty
                ? String(localized: "The computer reported an error.")
                : String(format: String(localized: "The computer reported an error: %@"), error.message)
        }
        switch known {
        case .protocolVersionMismatch:
            return String(localized: "The computer's Mizar plugin speaks a different protocol version. Update both.")
        case .malformedFrame:
            return String(localized: "The computer sent a frame this app cannot read. Update the plugin.")
        case .unauthenticated:
            return String(localized: "This computer no longer recognises this pairing. Pair again.")
        case .pairingRequired:
            return String(localized: "This computer requires pairing first.")
        case .pairingCodeInvalid:
            return String(localized: "That pairing code is not valid.")
        case .pairingCodeExpired:
            return String(localized: "That pairing code has expired. Refresh it on the computer.")
        case .pairingCodeUnknown:
            return String(localized: "The computer does not know that pairing code. Refresh it on the computer.")
        case .rateLimited:
            return String(localized: "Too many requests. Wait a moment and try again.")
        case .deviceRevoked:
            return String(localized: "This device was removed on the computer. Pair again.")
        case .writerHeld:
            return String(localized: "The desktop is using this session. Try again when it is free.")
        case .modelUnavailable:
            return String(localized: "The computer does not offer that model. Choose another.")
        case .remoteError:
            return String(localized: "The agent on the computer returned an error.")
        case .notImplemented:
            return String(localized: "The computer's plugin is too old for this action. Update it.")
        case .internalError:
            return String(localized: "The computer hit an internal error.")
        case .responseTooLarge:
            return String(localized: "The answer is too large for this connection to carry.")
        }
    }

    /// One route's failure, as the picker below sees it.
    private struct RouteFailure {
        /// Whether this route went through the relay.
        let isRelay: Bool
        /// The address that route dialled.
        let address: String
        /// What it failed with.
        let error: any Error
    }

    /// The sentence for one route's failure.
    ///
    /// - Parameter failure: the route that failed.
    /// - Returns: text for the operator.
    private static func describe(_ failure: RouteFailure) -> String {
        describe(failure: [failure])
    }

    /// The sentence to show for a plan in which every route failed.
    ///
    /// Not the last failure to arrive: with the launch race that is usually the
    /// direct address timing out six seconds after the relay already said the
    /// computer is not connected, and the relay's answer is the one that
    /// explains the screen. So the failures are ranked by what they prove.
    ///
    /// - Parameter attempts: every route's failure.
    /// - Returns: the sentence for the most informative one.
    private static func describe(failure attempts: [RouteFailure]) -> String {
        guard let best = best(of: attempts) else { return "" }
        return describe(best.error, authority: best.address, throughServer: best.isRelay)
    }

    /// The failure worth showing, out of a plan that all failed.
    ///
    /// Split out of ``describe(failure:)`` because the link bar ranks the same
    /// way: the sentence and the cross have to be about the same attempt, or the
    /// words would say the relay was unreachable while the cross sat on the
    /// computer.
    ///
    /// - Parameter attempts: every route's failure.
    /// - Returns: the most informative one, or `nil` for an empty plan.
    private static func best(of attempts: [RouteFailure]) -> RouteFailure? {
        var best: RouteFailure?
        for attempt in attempts {
            if best == nil || weight(attempt) >= weight(best!) { best = attempt }
        }
        return best
    }

    /// How much a failure says about what is wrong.
    ///
    /// Four means the far end answered, which is always the most specific thing
    /// available: the relay saying "this room has no computer", or the computer
    /// itself refusing the token. Two and one are both "nothing answered", and
    /// the relay is ranked above the direct address because it is the route that
    /// is supposed to work from anywhere -- if it cannot be reached, that is the
    /// answer to "why can I not get to my computer".
    ///
    /// A `MizarError` only counts as an answer when its code is one this app
    /// knows. The dial-level ones (`CONNECTION_CLOSED`, `REQUEST_TIMEOUT`) are
    /// this side describing a socket that never got that far, and ranking them
    /// with the answers would let "the host closed the connection" beat a relay
    /// that said the computer is switched off.
    ///
    /// - Parameter failure: one route's failure.
    /// - Returns: its rank.
    private static func weight(_ failure: RouteFailure) -> Int {
        if failure.error is WebSocketUpgradeRefused { return 4 }
        if let mizar = failure.error as? MizarError, mizar.known != nil { return 4 }
        return failure.isRelay ? 2 : 1
    }

    // MARK: - Delegation hops

    /// Where the phone is, so a failed hop can put it back.
    private struct DelegationPlace {
        var local: Bool
        var hostId: String?
        var engine: AgentEngine?
        var surface: AgentSurface?
        var sessionId: String?
        var readonly: Set<String>
    }

    /// Open the session a delegation action names.
    func openDelegatedSession(_ target: DelegationTarget) async {
        await performDelegation(RemoteDelegationPortal.endpoint(from: target))
    }

    /// Open the caller session recorded on a delegated page.
    func returnToDelegationCaller(from sessionId: String) async {
        guard let provenance = narrativeProvenance(for: sessionId) else { return }
        await performDelegation(RemoteDelegationPortal.endpoint(from: provenance))
    }

    /// Put away the hop notice. The pill and the Classic line both call this.
    func dismissDelegationNotice() {
        delegationNotice = nil
    }

    private var delegationCurrentHostId: String? {
        if isLocalAgentMode { return Self.localHostId }
        return host?.hostId
    }

    private var delegationCurrentEngine: String {
        engineScope?.rawValue ?? host?.engine ?? AgentEngine.dsh.rawValue
    }

    private func captureDelegationPlace() -> DelegationPlace {
        DelegationPlace(
            local: isLocalAgentMode,
            hostId: isLocalAgentMode ? Self.localHostId : host?.hostId,
            engine: engineScope,
            surface: surfaceScope,
            sessionId: selectedSessionId,
            readonly: delegationReadonlySessionIds,
        )
    }

    private func performDelegation(_ destination: RemoteDelegationEndpoint) async {
        let sessionId = destination.sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else { return }
        let engine = destination.engine.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedEngine = engine.isEmpty ? delegationCurrentEngine : engine
        let cacheAvailable = await delegationCacheExists(
            hostId: destination.hostId,
            engine: resolvedEngine,
            sessionId: sessionId,
        )
        let trimmedHost = destination.hostId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let online = trimmedHost.flatMap { value -> Bool? in
            value.isEmpty ? nil : delegationHostIsOnline(value)
        } ?? true
        let decision = RemoteDelegationPortal.decide(
            currentHostId: delegationCurrentHostId,
            currentEngine: delegationCurrentEngine,
            destination: destination,
            hostOnline: online,
            cacheAvailable: cacheAvailable,
        )
        switch decision {
        case .selectSession(let sessionId, let archived):
            await landDelegatedSession(
                sessionId: sessionId,
                archived: archived,
                offline: false,
                hostName: "",
                resetReadonly: false,
            )
        case .switchEngine(let engine, let sessionId, let archived):
            await switchDelegationEngine(engine, sessionId: sessionId, archived: archived)
        case .switchHost(let hostId, let engine, let sessionId, let archived):
            await switchDelegationHost(
                hostId: hostId,
                engine: engine,
                sessionId: sessionId,
                archived: archived,
                knownOffline: false,
                hostName: destination.hostName,
            )
        case .openOfflineCache(let hostId, let engine, let sessionId, let hostName):
            await switchDelegationHost(
                hostId: hostId,
                engine: engine,
                sessionId: sessionId,
                archived: true,
                knownOffline: true,
                hostName: hostName,
            )
        case .stayOffline(let hostName):
            delegationNotice = RemoteDelegationPortal.offlineNotice(hostName: hostName)
        }
    }

    private func switchDelegationEngine(
        _ raw: String,
        sessionId: String,
        archived: Bool,
    ) async {
        let place = captureDelegationPlace()
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isLocalAgentMode || host == nil {
            if let engine = AgentEngine(rawValue: key) {
                engineScope = engine
                surfaceScope = engine.hasSurfaces
                    ? Self.storedSurface(for: Self.localHostId, engine: engine)
                    : nil
            }
            await landDelegatedSession(
                sessionId: sessionId,
                archived: archived,
                offline: false,
                hostName: "",
                resetReadonly: false,
            )
            return
        }
        guard let hostId = host?.hostId,
              let target = delegationAgentTarget(engine: raw, hostId: hostId) else { return }
        await chooseAgent(target, for: hostId)
        if engineScope == target.engine {
            await landDelegatedSession(
                sessionId: sessionId,
                archived: archived,
                offline: false,
                hostName: host?.displayName ?? hostId,
                resetReadonly: false,
            )
            return
        }
        if await delegationCacheExists(hostId: hostId, engine: raw, sessionId: sessionId) {
            await landDelegatedSession(
                sessionId: sessionId,
                archived: true,
                offline: true,
                hostName: host?.displayName ?? hostId,
                resetReadonly: false,
            )
            return
        }
        await restoreDelegationPlace(place, failedHostId: nil)
    }

    private func switchDelegationHost(
        hostId: String,
        engine: String,
        sessionId: String,
        archived: Bool,
        knownOffline: Bool,
        hostName: String,
    ) async {
        let place = captureDelegationPlace()
        let display = hostName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? hostId
            : hostName
        if hostId == Self.localHostId {
            await enterLocalAgent()
            if let parsed = AgentEngine(rawValue: engine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                engineScope = parsed
                surfaceScope = parsed.hasSurfaces
                    ? Self.storedSurface(for: hostId, engine: parsed)
                    : nil
            }
            guard isLocalAgentMode else {
                delegationNotice = RemoteDelegationPortal.offlineNotice(hostName: display)
                await restoreDelegationPlace(place, failedHostId: hostId)
                return
            }
            let offline = knownOffline || !isConnected
            if offline {
                let cached = await loadScopedConversation(sessionId) != nil
                guard cached || knownOffline else {
                    delegationNotice = RemoteDelegationPortal.offlineNotice(hostName: display)
                    await restoreDelegationPlace(place, failedHostId: hostId)
                    return
                }
            }
            await landDelegatedSession(
                sessionId: sessionId,
                archived: archived || offline,
                offline: offline,
                hostName: display,
                resetReadonly: place.hostId != hostId,
            )
            return
        }
        if let target = delegationAgentTarget(engine: engine, hostId: hostId) {
            await chooseAgent(target, for: hostId)
        } else if hostsOnCurrentServer.contains(where: { $0.hostId == hostId })
            || hosts.contains(where: { $0.hostId == hostId }) {
            await open(hostId: hostId)
        } else {
            delegationNotice = RemoteDelegationPortal.offlineNotice(hostName: display)
            return
        }
        let landed = isLocalAgentMode ? Self.localHostId : host?.hostId
        guard landed == hostId else {
            delegationNotice = RemoteDelegationPortal.offlineNotice(hostName: display)
            await restoreDelegationPlace(place, failedHostId: hostId)
            return
        }
        let offline = knownOffline || !isConnected
        if offline {
            let cached = await loadScopedConversation(sessionId) != nil
            guard cached else {
                delegationNotice = RemoteDelegationPortal.offlineNotice(hostName: display)
                await restoreDelegationPlace(place, failedHostId: hostId)
                return
            }
        }
        await landDelegatedSession(
            sessionId: sessionId,
            archived: archived || offline,
            offline: offline,
            hostName: display,
            resetReadonly: place.hostId != hostId,
        )
    }

    /// Select the session after the host and engine are already right.
    ///
    /// An online hop fetches before the id is marked read-only, then selects,
    /// so the first paint reads a cache that already has the transcript. An
    /// offline hop marks the id first and selects the saved copy.
    private func landDelegatedSession(
        sessionId: String,
        archived: Bool,
        offline: Bool,
        hostName: String,
        resetReadonly: Bool,
    ) async {
        let clean = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if resetReadonly {
            delegationReadonlySessionIds = []
        }
        if offline {
            delegationReadonlySessionIds.insert(clean)
            await primeNarrative(sessionId: clean)
            let hostId = delegationCurrentHostId ?? ""
            openLiveActivity(.session(hostId: hostId, sessionId: clean))
            delegationNotice = RemoteDelegationPortal.offlineCacheNotice(hostName: hostName)
            return
        }
        guard isConnected else {
            if archived { delegationReadonlySessionIds.insert(clean) }
            await primeNarrative(sessionId: clean)
            delegationNotice = nil
            let hostId = delegationCurrentHostId ?? ""
            openLiveActivity(.session(hostId: hostId, sessionId: clean))
            return
        }
        delegationReadonlySessionIds.remove(clean)
        _ = await syncConversation(for: clean, forceRead: true)
        await alignNarrative(sessionId: clean, force: true)
        delegationNotice = nil
        let live = hostSessions.contains { $0.sessionId == clean }
        if archived, !live {
            delegationReadonlySessionIds.insert(clean)
        }
        let hostId = delegationCurrentHostId ?? ""
        openLiveActivity(.session(hostId: hostId, sessionId: clean))
    }

    private func restoreDelegationPlace(
        _ place: DelegationPlace,
        failedHostId: String?,
    ) async {
        delegationReadonlySessionIds = place.readonly
        if place.local {
            if !isLocalAgentMode {
                await enterLocalAgent()
            }
            if let engine = place.engine {
                engineScope = engine
                surfaceScope = place.surface
            }
            selectedSessionId = place.sessionId
            return
        }
        let current = isLocalAgentMode ? Self.localHostId : host?.hostId
        let canReturn = place.hostId != nil && place.hostId != failedHostId
        if canReturn, current != place.hostId, let hostId = place.hostId {
            if let engine = place.engine {
                let surface = engine.hasSurfaces ? place.surface : nil
                await chooseAgent(AgentTarget(engine: engine, surface: surface), for: hostId)
            } else {
                await open(hostId: hostId)
            }
        } else if canReturn,
                  let engine = place.engine,
                  engineScope != engine,
                  let hostId = place.hostId {
            let surface = engine.hasSurfaces ? place.surface : nil
            await chooseAgent(AgentTarget(engine: engine, surface: surface), for: hostId)
        }
        selectedSessionId = place.sessionId
    }

    private func delegationAgentTarget(engine raw: String, hostId: String) -> AgentTarget? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let engine = AgentEngine(rawValue: key) else { return nil }
        return AgentTarget(
            engine: engine,
            surface: Self.storedSurface(for: hostId, engine: engine),
        )
    }

    /// Account desktops use the tunnel flag. Any other paired computer is
    /// tried. An unknown id is offline, so the hop does not leave the page.
    private func delegationHostIsOnline(_ hostId: String) -> Bool {
        if hostId == Self.localHostId {
            return isLocalAgentMode && isConnected
        }
        if let desktop = account.desktops.first(where: { $0.deviceId == hostId }) {
            return desktop.online
        }
        let paired = hostsOnCurrentServer.contains { $0.hostId == hostId }
            || hosts.contains { $0.hostId == hostId }
        if host?.hostId == hostId { return isConnected }
        return paired
    }

    private func delegationServerScope(hostId: String) -> RemoteServerScope? {
        if hostId == Self.localHostId {
            return RemoteServerScope(
                serverMode: .local,
                canonicalOrigin: RemoteServerScope.localOrigin,
            )
        }
        switch serverSelection.mode {
        case .official:
            guard let accountId = account.session?.profile.id else { return nil }
            return RemoteServerScope(
                serverMode: .official,
                canonicalOrigin: RemoteServerScope.officialOrigin,
                accountId: accountId,
            )
        case .selfHosted:
            guard let origin = selfHostedOrigin else { return nil }
            return RemoteServerScope(serverMode: .selfHosted, canonicalOrigin: origin)
        }
    }

    /// Whether this phone already has that session's transcript.
    ///
    /// The current computer uses the cache the rest of the app reads. Another
    /// computer is looked up by its own scope. An unscoped direct pairing is
    /// only the computer that is open.
    private func delegationCacheExists(
        hostId: String?,
        engine: String,
        sessionId: String,
    ) async -> Bool {
        let cleanSession = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSession.isEmpty else { return false }
        let destination = hostId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = delegationCurrentHostId
        let sameHost = destination == nil || destination?.isEmpty == true || destination == current
        if sameHost {
            return await loadScopedConversation(cleanSession) != nil
        }
        guard let destination, !destination.isEmpty else { return false }
        guard let server = delegationServerScope(hostId: destination),
              let scope = RemoteStorageScope(
                server: server,
                hostId: destination,
                agentId: engine,
              ) else { return false }
        let cache = ScopedConversationCache(
            base: conversations,
            scope: scope,
            legacyIndexStore: isLocalAgentMode ? nil : indexStore,
            legacyBindings: isLocalAgentMode ? [] : legacyHostBindingsForStorage(),
            currentHostEngine: engine,
        )
        return await cache.load(sessionId: cleanSession) != nil
    }

    // MARK: - Narrative

    /// How far a server segment may have started before a local placeholder and still replace it.
    private static let localPendingCoverSlackMs: Int64 = 1_500

    /// The process rows for one session. An unknown session is an empty state, not a crash.
    func narrativeState(for sessionId: String) -> NarrativeState {
        narrativeStates[sessionId] ?? NarrativeState(sessionId: sessionId)
    }

    /// Whether this session still has a process row that should shimmer.
    ///
    /// Without a turn to compare against, any live row counts. Pass the latest
    /// turn when a zombie row from an older turn must not count.
    func narrativeIsLive(_ sessionId: String) -> Bool {
        narrativeIsLive(sessionId, latestTurn: nil)
    }

    /// Whether narrative state is genuine in-flight work for this session.
    func narrativeIsLive(_ sessionId: String, latestTurn: ConversationTurn?) -> Bool {
        NarrativeFlow.isSessionLive(
            narrativeState(for: sessionId),
            latestTurn: latestTurn,
            sessionRunning: sessions.first { $0.sessionId == sessionId }?.running,
        )
    }

    /// Lineage for a delegated session, when the phone has any.
    func narrativeProvenance(for sessionId: String) -> DelegationProvenance? {
        narrativeStates[sessionId]?.provenance
    }

    /// Paint the cached rows immediately. A newer in-memory row wins on the same id.
    func primeNarrative(sessionId: String) async {
        guard !sessionId.isEmpty else { return }
        let cached = await loadScopedConversation(sessionId)
        var current = narrativeStates[sessionId] ?? NarrativeState(sessionId: sessionId)
        let memoryEmpty = current.revision == 0 && current.segments.isEmpty && current.answers.isEmpty
        if memoryEmpty {
            current.segments = cached?.narratives ?? []
            current.provenance = cached?.provenance
            current.segments = current.orderedSegments
            narrativeStates[sessionId] = current
            return
        }
        if let merged = NarrativeFlow.union(cached?.narratives, current.segments) {
            current.segments = NarrativeState(sessionId: sessionId, segments: merged).orderedSegments
        }
        if current.provenance == nil {
            current.provenance = cached?.provenance
        }
        narrativeStates[sessionId] = current
    }

    /// Cache first, then one `session.narrative` snapshot. A historical page stops after the cache.
    ///
    /// `force` still asks the host. A delegation hop uses it to read an archived
    /// session before the page is marked read-only.
    func alignNarrative(sessionId: String, force: Bool = false) async {
        await primeNarrative(sessionId: sessionId)
        guard (force || !isHistoricalSession(sessionId)), isConnected, let connection else { return }
        let snapshot: SessionNarrativeSnapshot
        do {
            snapshot = try await connection.sessionNarrative(sessionId: sessionId)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        absorbNarrative(.snapshot(snapshot))
    }

    /// The sentence under a bubble the moment the operator sends, before the host has answered.
    func beginOptimisticNarrative(sessionId: String) {
        guard !sessionId.isEmpty else { return }
        var state = narrativeStates[sessionId] ?? NarrativeState(sessionId: sessionId)
        let started = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let segment = TurnNarrativeSegment(
            segmentId: "local-pending-\(String(format: "%016lld", started))-\(UUID().uuidString)",
            phase: .starting,
            focus: String(localized: "Understanding your request…"),
            startedAt: started,
        )
        state.segments.append(segment)
        state.segments = state.orderedSegments
        narrativeStates[sessionId] = state
        publishNarrativeFocusIfChanged(sessionId: sessionId)
    }

    /// Fold one push or snapshot into the session it names.
    ///
    /// A brand-new segment replaces the oldest local placeholder. A snapshot
    /// replaces the list, then puts a placeholder back when no server row has
    /// started for that send yet. Answer fragments update the text only.
    func absorbNarrative(_ event: NarrativeEvent) {
        let sessionId = Self.narrativeSessionId(event)
        guard !sessionId.isEmpty else { return }
        var state = narrativeStates[sessionId] ?? NarrativeState(sessionId: sessionId)
        var refreshConversation = false
        switch event {
        case .update(let update):
            let previous = state.segments.first { $0.segmentId == update.segment.segmentId }
            let revisionOK = update.revision >= state.revision
            let reduced = NarrativeReducer.reduce(state, event)
            let applied = reduced.segments.contains { $0.segmentId == update.segment.segmentId }
            state = reduced
            if previous == nil, applied {
                state.segments = Self.droppingOldestLocalPending(state.segments)
            }
            // A new segment is a desktop turn that just opened. A live row that
            // settles is the turn that just finished. Either one should pull
            // the message log now, not on the next 10 s poll.
            if revisionOK, applied {
                if previous == nil {
                    refreshConversation = true
                } else if previous?.isLive == true, !update.segment.isLive {
                    refreshConversation = true
                }
            }
        case .snapshot:
            let locals = state.segments.filter(Self.isLocalPending)
            state = NarrativeReducer.reduce(state, event)
            state.segments = Self.restoringUncoveredLocals(locals, into: state.segments)
            state.segments = state.orderedSegments
        case .answer(let answer):
            state = NarrativeReducer.reduce(state, event)
            if answer.final { refreshConversation = true }
        }
        narrativeStates[sessionId] = state
        if refreshConversation { bumpSessionLiveRefresh(sessionId) }
        switch event {
        case .update, .snapshot:
            scheduleNarrativePersist(sessionId)
        case .answer:
            break
        }
        publishNarrativeFocusIfChanged(sessionId: sessionId)
    }

    /// Put the active segment's sentence on the Live Activity rows that name those sessions.
    ///
    /// A row that already has a focus keeps it when this phone has no sentence:
    /// the poll rebuilds rows without one, and wiping it would blank the island.
    private func applyingNarrativeFocus(_ state: LiveActivityState) -> LiveActivityState {
        var copy = state
        copy.rows = state.rows.map { row in
            guard let focus = liveActivityNarrativeFocus(sessionId: row.id) else { return row }
            return LiveActivityRow(
                id: row.id,
                prompt: row.prompt,
                title: row.title,
                elapsed: row.elapsed,
                countingSince: row.countingSince,
                hostId: row.hostId,
                hostName: row.hostName,
                status: row.status,
                waitingSince: row.waitingSince,
                focus: focus,
            )
        }
        return copy
    }

    private func liveActivityNarrativeFocus(sessionId: String) -> String? {
        guard let state = narrativeStates[sessionId] else { return nil }
        let ordered = state.orderedSegments
        guard let segment = ordered.last(where: \.isLive) ?? ordered.last else { return nil }
        let raw = segment.isLive ? segment.focus : (segment.summary ?? segment.focus)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func publishNarrativeFocusIfChanged(sessionId: String) {
        let focus = liveActivityNarrativeFocus(sessionId: sessionId) ?? ""
        guard narrativeFocusPublished[sessionId] != focus else { return }
        narrativeFocusPublished[sessionId] = focus
        guard var aggregate = aggregateLiveActivityState else { return }
        aggregate = applyingNarrativeFocus(aggregate)
        aggregateLiveActivityState = aggregate
        let published = aggregate
        Task { await liveActivity.refresh(state: published) }
    }

    /// Write the rows beside an existing conversation. A session with no cache file is left alone.
    private func scheduleNarrativePersist(_ sessionId: String) {
        narrativePersistGeneration[sessionId, default: 0] &+= 1
        let generation = narrativePersistGeneration[sessionId] ?? 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let existing = await self.loadScopedConversation(sessionId) else { return }
            guard self.narrativePersistGeneration[sessionId] == generation else { return }
            guard let state = self.narrativeStates[sessionId] else { return }
            guard let cache = self.conversationCache(for: sessionId) else { return }
            let replacement = existing.replacingNarrative(
                segments: state.segments,
                provenance: state.provenance,
            )
            let result = await cache.compareAndWrite(
                sessionId: sessionId,
                expected: existing,
                replacement: replacement,
            )
            guard self.narrativePersistGeneration[sessionId] == generation else { return }
            guard case .changed(let current?) = result,
                  let latest = self.narrativeStates[sessionId] else { return }
            _ = await cache.compareAndWrite(
                sessionId: sessionId,
                expected: current,
                replacement: current.replacingNarrative(
                    segments: latest.segments,
                    provenance: latest.provenance,
                ),
            )
        }
    }

    private static func narrativeSessionId(_ event: NarrativeEvent) -> String {
        switch event {
        case .update(let update): update.sessionId
        case .answer(let answer): answer.sessionId
        case .snapshot(let snapshot): snapshot.sessionId
        }
    }

    private static func isLocalPending(_ segment: TurnNarrativeSegment) -> Bool {
        segment.segmentId.hasPrefix("local-pending-")
    }

    private static func droppingOldestLocalPending(
        _ segments: [TurnNarrativeSegment],
    ) -> [TurnNarrativeSegment] {
        guard let oldest = segments.filter(isLocalPending).min(by: {
            if $0.startedAt != $1.startedAt { return $0.startedAt < $1.startedAt }
            return $0.segmentId < $1.segmentId
        }) else { return segments }
        return segments.filter { $0.segmentId != oldest.segmentId }
    }

    /// Keep a placeholder whose send has no server segment yet.
    ///
    /// A server row covers it when that row started no more than
    /// ``localPendingCoverSlackMs`` before the placeholder, or any time after.
    private static func restoringUncoveredLocals(
        _ locals: [TurnNarrativeSegment],
        into segments: [TurnNarrativeSegment],
    ) -> [TurnNarrativeSegment] {
        var next = segments
        for local in locals {
            let covered = segments.contains { segment in
                !isLocalPending(segment)
                    && segment.startedAt &+ localPendingCoverSlackMs >= local.startedAt
            }
            if !covered, !next.contains(where: { $0.segmentId == local.segmentId }) {
                next.append(local)
            }
        }
        return next
    }
}

@MainActor
private final class ReconnectSocketCandidate: ReconnectCoordinator.Candidate {
    let connection: MizarConnection

    init(connection: MizarConnection) {
        self.connection = connection
    }

    func connect() async throws {
        _ = try await connection.connect()
    }

    func disconnect() async {
        await connection.disconnect()
    }
}

extension MizarConnection: LinkWatchdogCoordinator.Connection {
    /// One ping with a deadline of its own, not the request timeout.
    ///
    /// A dead TCP socket accepts a write and never answers. Racing the call
    /// against a sleep is what turns that silence into a decision. The pending
    /// continuation is cleaned up when the watchdog closes the socket.
    func watchdogPing(within timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    _ = try await self.call("ping", as: AppModel.PingResult.self)
                    return true
                } catch {
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let answered = await group.next() ?? false
            group.cancelAll()
            return answered
        }
    }

    func watchdogDisconnect() async {
        await disconnect()
    }

    func watchdogCloseReason() async -> String? {
        closeReason()
    }
}

private struct SessionRebuildRunIdentity: Equatable, Sendable {
    let history: ConversationSyncCoordinator.RunIdentity
    let directory: AppModel.SessionDirectoryIdentity
    let access: SessionRebuildRunAccess
}

private enum SessionRebuildRunAccess: Equatable, Sendable {
    case scoped(RemoteAgentScope)
    case direct
}

private enum SessionRebuildTargetScope: Equatable, Sendable {
    case scoped(RemoteSessionScope)
    case direct(AppModel.SessionDirectoryIdentity)

    var hostId: String {
        switch self {
        case .scoped(let scope):
            scope.agent.hostId
        case .direct(let directory):
            directory.hostId
        }
    }
}

private struct SessionRebuildTarget: Sendable, Equatable {
    let row: SessionRow
    let targetScope: SessionRebuildTargetScope
    let scopeId: String
}

private struct SessionRebuildPlan: Sendable, Equatable {
    let identity: SessionRebuildRunIdentity
    let targets: [SessionRebuildTarget]
}

@MainActor
private final class SessionRebuildPlanBox {
    var plan: SessionRebuildPlan?
    var completed = 0
}

/// Runs one rebuild of the local session data, phase by phase.
///
/// The page does not own this. A rebuild over a relay is minutes long, and the
/// operator has to be able to leave the settings screen without cancelling it --
/// and come back to the same numbers. `AppModel` holds one of these, gives it
/// the work as closures, and forwards ``progress`` for the page to read.
///
/// Each phase is published *before* the step that does the work, not after:
/// the page should say "reading the session list" while the list is being read.
@MainActor
@Observable
final class SessionRebuildCoordinator {
    /// What the rebuild asks the model to do, in the order it asks.
    struct Steps {
        /// Ask the computer whether it can answer at all, before anything is
        /// read. `false` aborts the run `.failed` with every stored page and
        /// the session index still in place.
        var preflight: @MainActor () async -> Bool
        /// How many sessions the list the preflight read holds.
        var list: @MainActor () async -> Int
        /// Snapshot the active eligible targets after the list proof.
        var prepare: @MainActor () async -> Int
        /// Re-read every conversation page. The report carries the completed
        /// count, the captured total, the session that settled, and any failure
        /// text that should make the run settle `.failed`.
        var rebuild: @MainActor (
            _ report: @MainActor (Int, Int, String?, String?) -> Void
        ) async -> Int
        /// Persist the ordinary list refresh and settle the Live Activity.
        var finish: @MainActor () async -> AppModel.MetadataReload
    }

    /// The run in progress, or the last one.
    private(set) var progress: AppModel.SessionRebuildProgress?

    /// Start a rebuild unless one is already running.
    ///
    /// - Parameters:
    ///   - steps: the work, in the order the phases name it.
    ///   - now: the clock, injectable so a test can pin the elapsed time.
    /// - Returns: the run, or `nil` when one was already running. The second
    ///   request is ignored rather than queued: two rebuilds over one list would
    ///   compete for the same targets, and the first is what the operator waits
    ///   on.
    @discardableResult
    func start(
        _ steps: Steps,
        now: @escaping @Sendable () -> Date = { Date() },
    ) -> Task<Void, Never>? {
        guard progress?.isRunning != true else { return nil }
        // Asking first is the whole contract: the phase order is the order in
        // which the work is safe.
        progress = AppModel.SessionRebuildProgress(phase: .listing, startedAt: now())

        return Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, await steps.preflight() else {
                self.update {
                    $0.phase = .failed
                    $0.finishedAt = now()
                    $0.failure = String(localized: "Your computer did not answer. Your saved sessions are kept.")
                }
                return
            }

            let listed = await steps.list()
            self.update { $0.total = max($0.total, listed) }

            self.update { $0.phase = .preparing }
            let prepared = await steps.prepare()
            self.update {
                $0.total = prepared
                $0.completed = 0
                $0.currentTitle = nil
            }

            guard !Task.isCancelled else {
                self.update {
                    $0.phase = .failed
                    $0.finishedAt = now()
                    $0.failure = String(localized: "Session rebuild was cancelled.")
                }
                return
            }

            self.update { $0.phase = .rebuilding }
            let completed = await steps.rebuild { completed, total, title, failure in
                self.update {
                    $0.completed = completed
                    $0.total = total
                    $0.currentTitle = title
                    if let failure { $0.failure = failure }
                }
            }
            self.update {
                $0.completed = completed
                $0.currentTitle = nil
            }

            self.update { $0.phase = .finishing }
            let result = await steps.finish()

            self.update {
                $0.result = result
                $0.finishedAt = now()
                if result.reached, $0.failure == nil {
                    $0.phase = .done
                } else {
                    $0.phase = .failed
                    $0.failure = $0.failure ?? String(localized: "Your computer did not answer.")
                }
            }
        }
    }

    /// Write one change and publish it.
    ///
    /// One write per change rather than mutating `progress?` in place, so every
    /// screen reading it sees a whole value and not a phase that arrived after
    /// its numbers.
    private func update(_ change: (inout AppModel.SessionRebuildProgress) -> Void) {
        guard var value = progress else { return }
        change(&value)
        progress = value
    }
}
