//
//  RootView.swift
//  DSH-Mizar
//

import SwiftUI
import MizarKit

enum PublicAppealContact {
    static func contact(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              clean.count <= 320,
              !clean.contains(where: \.isWhitespace),
              clean.contains("@") || clean.hasPrefix("https://")
        else { return nil }
        return clean
    }
}

/// Chooses between pairing and the main screen.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(InterfaceTourCoordinator.self) private var interfaceTour: InterfaceTourCoordinator?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OnboardingKeys.done) private var onboardingDone = false
    @AppStorage(OnboardingKeys.started) private var onboardingStarted = false
    @AppStorage(OnboardingKeys.location) private var onboardingLocation: OnboardingAgentLocation = .computer
    @AppStorage(OnboardingKeys.replayRequested) private var replayRequested = false
    /// Whether this phone has been here before, so the guide is a walk-through.
    ///
    /// A phone that walks the guide again -- every phone that came from an
    /// older build -- must not be asked for an account it already has, nor
    /// for settings it already chose.
    @State private var onboardingIsUpdate = false
    /// Whether the launch has decided if this is a new install or a migration.
    @State private var onboardingDecided = false
    /// Whether the app has been to the background since it was last active.
    ///
    /// Kept as a flag rather than read off the previous phase, because the way
    /// back is background -> inactive -> active: by the time the app is active
    /// again its previous phase is `.inactive`, which is also the phase of a
    /// Control Centre pull-down that never left the foreground. This is the one
    /// bit that tells those two apart, and a refresh on every inactive->active
    /// would be a reconnect the operator did not ask for.
    @State private var returningFromBackground = false
    /// Whether the one-time "the on-device agent stops in the background"
    /// notice is up. Asked once per install: see `LocalAgentController`.
    @State private var showingLocalAgentNotice = false
    @State private var showingOfflineDemo = false

    var body: some View {
        Group {
            // Nothing is decided until the stored session has been read: the
            // gate must not flash for somebody who is already signed in.
            if !model.launchResetFinished
                || model.account.phase == .idle
                || !onboardingDecided {
                LaunchingView()
            } else if !Self.skipOnboarding && !onboardingDone {
                OnboardingView(
                    isUpdate: onboardingIsUpdate,
                    onExit: {
                        onboardingStarted = false
                        onboardingDone = true
                    },
                    onShowDemo: { showingOfflineDemo = true },
                )
            } else if requiresLogin {
                WelcomeGateView(onShowDemo: { showingOfflineDemo = true })
            } else {
                phaseContent
            }
        }
        #if DEBUG
        // Present only when this process was given the test's launch
        // arguments. A Live Activity can open the app without them; that
        // process still draws a shell from the stored session, and the
        // welcome gate replaces it after the account refresh fails.
        .overlay(alignment: .topLeading) {
            Text(Self.skipLoginGate ? "Test launch" : "Restored launch")
                .font(.system(size: 1))
                .frame(width: 1, height: 1)
                .accessibilityIdentifier(Self.skipLoginGate ? "launch.skipLogin" : "launch.restored")
        }
        #endif
        .fullScreenCover(isPresented: $showingOfflineDemo) {
            OfflineDemoView()
        }
        .fullScreenCover(isPresented: $replayRequested) {
            OnboardingView(
                isUpdate: true,
                onExit: { replayRequested = false },
                onShowDemo: { showingOfflineDemo = true },
            )
        }
        // The name sheet for an on-device workspace. The button that opens it
        // is inside the drawer's hosting controller, and a sheet attached to
        // that controller does not present. A cover from this root does.
        // The flag is read here, in the body, so a change made from the
        // sidebar's own hosting controller still redraws this one.
        .fullScreenCover(isPresented: Binding(
            get: { model.localWorkspacePresented },
            set: { model.localWorkspacePresented = $0 },
        )) {
            LocalWorkspaceView()
                .environment(model)
        }
        .animation(.mizarSmooth, value: phaseKey)
        .animation(.mizarSmooth, value: requiresLogin)
        .animation(.mizarSmooth, value: onboardingDone)
        .animation(.mizarSmooth, value: onboardingStarted)
        .animation(.mizarSmooth, value: onboardingLocation)
        .animation(.mizarSmooth, value: onboardingDecided)
        .onChange(of: onboardingDone) { wasDone, isDone in
            if wasDone, !isDone, !Self.resetOnboarding, !Self.skipOnboarding {
                onboardingIsUpdate = true
            }
        }
        .onChange(of: onboardingDecided, initial: true) { _, decided in
            guard decided else { return }
            activateDebugReplayIfRequested()
        }
        .onChange(of: model.account.phase, initial: true) { _, phase in
            guard model.launchResetFinished else { return }
            decideOnboarding(for: phase)
        }
        .onChange(of: model.launchResetFinished, initial: true) { _, finished in
            guard finished else { return }
            decideOnboarding(for: model.account.phase)
        }
        // One launch screen only: `LaunchingView` covers the wait, and the
        // shell is the page once the phase is an answer. The old turning-mark
        // window was a second animation after this one.
        // The first connect waits for a signed-in account. Connecting behind the
        // gate would put bytes on the relay as a `guest:` identity, which is the
        // one thing the gate exists to prevent.
        .task {
            #if DEBUG
            if LiveActivityController.suppressedForDebugLaunch {
                await LiveActivityController.suppressIfLaunchArgument()
            }
            #endif
        }
        .task(id: startKey) {
            guard onboardingDone || Self.skipOnboarding else { return }
            // A self-hosted server has no account to wait for: the guide is
            // where the computer gets paired, and the connection follows the
            // stored pairing exactly as it does for a signed-in official user.
            if onboardingLocation == .local {
                await model.enterLocalAgent()
            } else if Self.skipLoginGate || model.account.isLoggedIn || model.isSelfHosted {
                model.scheduleStart()
            }
        }
        .task {
            // The debug wipe has to finish before the account read, because
            // that read is what lets the guide decision run.
            await model.waitForLaunchReset()
            // Self-hosted reads the stored profile without asking the server;
            // the announcement socket stays closed and there is no Apple
            // subscription to report to a server that does not have accounts.
            await model.startAccount()
            model.syncAnnouncements()
            if !model.isSelfHosted {
                // A subscription bought on another device, or before a
                // reinstall, exists only in Apple's records: the relay has to be
                // told what the App Store holds, or the plan lapses at the end
                // of the period.
                await model.subscription.syncEntitlements()
            }
        }
        .task { await model.ensurePushRegistration() }
        .alert(
            Text("This account has been banned"),
            isPresented: Binding(
                get: { model.account.banNotice != nil },
                set: { if !$0 { model.account.clearBanNotice() } },
            ),
            presenting: model.account.banNotice,
        ) { _ in
            Button("OK", role: .cancel) { model.account.clearBanNotice() }
        } message: { notice in
            if let contact = PublicAppealContact.contact(notice.contact) {
                Text(String(
                    format: String(localized: "Contact %@ if you believe this is a mistake."),
                    contact,
                ))
            } else {
                Text(notice.message)
            }
        }
        .alert(
            Text("Traffic allowance spent"),
            isPresented: Binding(
                get: { model.trafficNotice },
                set: { if !$0 { model.trafficNotice = false } },
            ),
        ) {
            Button("OK", role: .cancel) { model.trafficNotice = false }
        } message: {
            Text("This account has carried its whole daily allowance on the relay. It resets at 00:00 UTC; connecting directly over the local network still works.")
        }
        // The one thing the local agent cannot do is what people will assume it
        // can: keep working with the screen off. Said once, at the moment the
        // mode is entered, and remembered.
        .alert(
            Text("The on-device agent stops in the background"),
            isPresented: $showingLocalAgentNotice,
        ) {
            Button("Understood") {
                model.localAgent.noteBackgroundNoticeShown()
                showingLocalAgentNotice = false
            }
        } message: {
            Text("Leaving the app or locking the screen stops it. Its sessions stay on this device.")
        }
        .onChange(of: model.mode) { _, mode in
            guard mode == .local, !model.localAgent.hasShownBackgroundNotice else { return }
            showingLocalAgentNotice = true
        }
        // Initial as well as changes: a launch starts active, and that is the
        // state the running poll needs before the first session list arrives.
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setAppActive(phase == .active)
        }
        .onChange(of: scenePhase) { _, phase in
            // The Live Activity's off-screen half. Called synchronously and
            // before the presence report, because the assertion it takes has to
            // be held while the process still has time: an assertion taken after
            // an `await` is an assertion taken from a process iOS may already
            // have suspended.
            switch phase {
            case .background:
                returningFromBackground = true
                BackgroundRefresh.shared.didEnterBackground()
            case .active:
                BackgroundRefresh.shared.willEnterForeground()
                // A return from the background is the one moment the app has to
                // re-dial by itself: suspending drops the socket and nothing on
                // any screen notices, so the phone sat on "Offline" until
                // Reconnect was tapped. Once per return -- the flag is consumed
                // here and set only on the way into the background -- and before
                // the account read below rather than after it, because the
                // connection is what every other call on this screen needs.
                if returningFromBackground {
                    returningFromBackground = false
                    Task { await model.refreshAfterReturning() }
                }
                // A plan bought on another device, or a refunded subscription,
                // is only true on the server: the cached profile is refreshed
                // when the app comes back rather than when a screen opens. A
                // self-hosted server has no account service to refresh against.
                Task { await model.refreshAccountOnForeground() }
            case .inactive:
                break
            @unknown default:
                break
            }
            // Tell the host whether anybody is looking. It is what stops a
            // notification being pushed about a screen that is already open --
            // and the report has to be sent on the way out as well as the way
            // in, which is why this fires on every change rather than only on
            // becoming active.
            Task { await model.setPresence(foreground: phase == .active) }
        }
        .onChange(of: model.settings.values.liveActivitiesEnabled) { _, _ in
            // The switch, acted on where it is read. Off has to take down an
            // activity that is already up -- a switch that only stops the *next*
            // one from starting is a switch that leaves the thing the operator
            // just turned off on their Lock Screen -- and on has to be able to
            // start one without waiting for the next sync. The change itself is
            // already in the log; see `AppSettings.note(changeFrom:)`.
            Task { await model.refreshLiveActivity() }
        }
        .onChange(of: model.settings.values.localNetworkFirst) { _, _ in
            // A route switch is a rule about the socket that is up, not a hint
            // for the next reconnect: the model closes a link that is using the
            // route that was just switched off, and starts asking the local
            // network again when it is switched on.
            Task { await model.transportPreferenceChanged() }
        }
        .onChange(of: model.settings.values.directConnection) { _, _ in
            Task { await model.transportPreferenceChanged() }
        }
        .onReceive(NotificationCenter.default.publisher(for: PushAppDelegate.tokenReceived)) { _ in
            // iOS has just issued a token, and the host has never heard of it.
            Task { await model.syncPushRegistration() }
        }
        .onReceive(NotificationCenter.default.publisher(for: PushAppDelegate.openSession)) { note in
            // A tap on a notification is a request for one session in
            // particular. Selecting it here rather than in the delegate keeps
            // the delegate free of the app's state -- and it works whether or
            // not the app was already running, because this view is the root of
            // both.
            guard let sessionId = note.object as? String else { return }
            interfaceTour?.suppressForExternalRoute()
            // The delegate stashed the same request before posting it. Taking
            // it here is what keeps a tap that arrived with this view already
            // mounted from being opened twice -- once now, and once by the
            // next launch's `.onAppear`.
            _ = PendingPushSession.take()
            model.selectedSessionId = sessionId
        }
        .onAppear {
            // A tap that arrived before this view existed -- a cold launch from
            // a notification -- left its request with the delegate instead of
            // on the wire, because a post made then had nobody to hear it.
            // Take it now. A tap that arrives after this point is delivered by
            // the publisher above, so this covers the one case the post cannot.
            if let waiting = PendingPushSession.take() {
                interfaceTour?.suppressForExternalRoute()
                model.selectedSessionId = waiting
            }
            AppearanceSync.apply(
                theme: model.settings.values.appearanceTheme,
                tint: model.settings.values.accentTint,
            )
        }
        .onChange(of: model.settings.values.appearanceTheme, initial: true) { _, theme in
            AppearanceSync.apply(theme: theme, tint: model.settings.values.accentTint)
        }
        .onChange(of: model.settings.values.accentTint, initial: true) { _, tint in
            AppearanceSync.apply(theme: model.settings.values.appearanceTheme, tint: tint)
        }
        // Keep the switch above every shell hosted by the root. The opaque
        // cover is owned here so a host change cannot expose an intermediate
        // screen, and the base is inert for both touch and VoiceOver while the
        // model is switching.
        .allowsHitTesting(model.agentSwitchTarget == nil)
        .accessibilityHidden(model.agentSwitchTarget != nil)
        .overlay {
            Group {
                if let target = model.agentSwitchTarget {
                    AgentSwitchLoadingView(
                        target: target,
                        error: model.agentSwitchError,
                        onRetry: model.retryAgentSwitch,
                        onDismiss: model.dismissAgentSwitchError,
                    )
                    // The opaque ground arrives before the first switch frame.
                    // Only the content inside it eases in, then the whole cover
                    // fades away once the model has finished switching.
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .zIndex(100)
                }
            }
            .animation(
                reduceMotion ? .mizarFade : .easeOut(duration: 0.24),
                value: model.agentSwitchTarget,
            )
        }
    }

    #if DEBUG
    /// Writes the login-skip flag before any view appears.
    ///
    /// A system relaunch has no arguments. It only skips the gate if this
    /// process has already flushed the flag, and the view that normally
    /// writes it may not have been drawn yet.
    static func flushDebugLaunchFlags() {
        _ = skipLoginGate
    }
    #endif
}

/// Which of the root's screens is up, as something an animation can watch.
private extension RootView {
    func activateDebugReplayIfRequested() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-mizarFreshStart"),
           !arguments.contains("-mizarReplayOnboarding") {
            replayRequested = false
            return
        }
        if arguments.contains("-mizarReplayOnboarding") {
            replayRequested = true
        }
        #endif
    }

    /// Decide onboarding once per launch, after the stored account has answered.
    ///
    /// A fresh install is logged out and gets the guide. An install that is
    /// already signed in is an existing user, and marking the guide done here is
    /// the migration: nobody who has used the app before should be shown the
    /// first-run tour after an update. The `started` flag keeps a tour that was
    /// interrupted by a relaunch on screen after its login step.
    func decideOnboarding(for phase: AccountController.Phase) {
        guard !onboardingDecided, phase != .idle else { return }
        onboardingDecided = true

        if Self.skipOnboarding || Self.resetOnboarding {
            onboardingIsUpdate = false
            onboardingDone = Self.skipOnboarding
            onboardingStarted = false
            return
        }
        guard !onboardingStarted else { return }

        // A test can say which guide the phone is carrying: the migration
        // rule is about a version that was walked, and a test has to be able
        // to put one there.
        #if DEBUG
        if let seeded = Self.seededGuideVersion() {
            UserDefaults.standard.set(seeded, forKey: OnboardingKeys.version)
        }
        #endif

        // A completed guide, a proven legacy completion, or any evidence of
        // actual prior use is already migrated. Version comparison only reads
        // that record; it never forces a completed operator through setup again.
        let legacyVersion = UserDefaults.standard.string(forKey: OnboardingKeys.version)
        let priorUse = model.account.isLoggedIn
            || model.isSelfHosted
            || LastOpenedHostStore.stored() != nil
        if onboardingDone
            || OnboardingKeys.isComplete(storedVersion: legacyVersion)
            || priorUse {
            onboardingDone = true
            onboardingStarted = false
            return
        }

        onboardingIsUpdate = false
        onboardingDone = false
        onboardingStarted = true
    }

    /// The UI suite's way past the guide.
    static var skipOnboarding: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-mizarSkipOnboarding")
        #else
        false
        #endif
    }

    /// A debug-only reset, for driving the guide from a clean slate.
    static var resetOnboarding: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-mizarResetOnboarding")
        #else
        false
        #endif
    }

    /// A debug-only seed: the version of the guide the phone is carrying.
    ///
    /// `-mizarOnboardingVersion 0.9.8` makes the app behave like a phone
    /// that walked that guide, which is what the migration rule is about.
    static func seededGuideVersion() -> String? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-mizarOnboardingVersion"),
              arguments.indices.contains(index + 1)
        else { return nil }
        return arguments[index + 1]
        #else
        return nil
        #endif
    }

    /// Whether the login gate is in front of the app.
    ///
    /// A self-hosted server has no accounts at all, so there is nothing to
    /// gate: the welcome gate is an official-server screen.
    var requiresLogin: Bool {
        #if DEBUG
        if Self.skipLoginGate { return false }
        #endif
        if model.isSelfHosted { return false }
        if onboardingLocation == .local { return false }
        return !model.account.isLoggedIn
    }

    /// Changes when the first connect becomes allowed.
    var startKey: String {
        [
            model.account.isLoggedIn.description,
            model.isSelfHosted.description,
            Self.skipLoginGate.description,
            onboardingLocation.rawValue,
            onboardingDone.description,
            onboardingStarted.description,
        ].joined(separator: "-")
    }

    /// Whether a debug build was launched with the gate bypassed.
    ///
    /// The UI suite drives screens behind the gate and has no account to sign in
    /// with; the gate itself is covered by its own tests.
    static var skipLoginGate: Bool {
        #if DEBUG
        let defaults = UserDefaults.standard
        let key = "mizar.debug.skipLoginUntil"
        // A test that is about the gate itself has to see it, even when an
        // earlier test in the same install asked to skip.
        if ProcessInfo.processInfo.arguments.contains("-mizarRequireLoginGate") {
            if defaults.object(forKey: key) != nil {
                defaults.removeObject(forKey: key)
                defaults.synchronize()
            }
            return false
        }
        if ProcessInfo.processInfo.arguments.contains("-mizarSkipLoginGate") {
            // Flushed once. The view reads this on every refresh, and a
            // system relaunch only sees the flag if it has reached disk.
            let now = Date().timeIntervalSince1970
            if now - defaults.double(forKey: key) > 30 {
                defaults.set(now, forKey: key)
                defaults.synchronize()
            }
            return true
        }
        // A Live Activity or a system relaunch opens this app with no
        // arguments. That process would otherwise draw a stored session and
        // replace it with the welcome gate when the account refresh fails.
        // The skip the test just asked for still applies for a short while,
        // long enough for this suite's own relaunch to reach the settings.
        let until = defaults.double(forKey: key)
        return until > 0 && Date().timeIntervalSince1970 - until < 180
        #else
        false
        #endif
    }

    @ViewBuilder
    var phaseContent: some View {
        switch model.phase {
        case .launching:
            LaunchingView()
        case .unpaired:
            // Nothing paired at all: the only useful thing on screen is the
            // way to fix that.
            if onboardingLocation == .local {
                LaunchingView()
            } else {
                UnpairedView()
            }
        case .connecting where model.host == nil:
            LaunchingView()
        case .ready, .connecting:
            // The one-time download covers the app rather than sitting in a
            // sheet. It runs straight after pairing, when every screen
            // behind it would be empty, and an empty screen under a small
            // dialog reads as a broken app.
            if model.firstLoad {
                FirstLoadView(progress: model.syncProgress)
            } else {
                MizarShell()
            }
        case .failed(let message):
            // A phone with something stored shows it, with the failure as a
            // banner over the top. Only a phone that has never synced gets
            // the screen below, because only then is there nothing to look
            // at.
            if model.hasStoredIndex || model.browsingOfflineAgent {
                MizarShell()
            } else {
                UnreachableView(message: message)
            }
        }
    }

    var phaseKey: Int {
        switch model.phase {
        case .launching: 0
        case .unpaired: 1
        case .connecting where model.host == nil: 2
        case .ready, .connecting: model.firstLoad ? 3 : 4
        case .failed: (model.hasStoredIndex || model.browsingOfflineAgent) ? 4 : 5
        }
    }
}

/// The moment between opening the app and knowing which computer it is for.
private struct LaunchingView: View {
    var body: some View {
        VStack(spacing: 20) {
            MizarRing(motion: .running, size: 64)
            Text("Connecting…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The dead end, for a phone that has never synced anything.
///
/// There is nothing behind it to show: no sessions, no titles, no figures. A
/// phone that *has* synced gets its data instead, with the failure as a banner
/// over the top.
///
/// - Parameter message: why the computer could not be reached.
private struct UnreachableView: View {
    let message: String

    @Environment(AppModel.self) private var model
    @State private var showingHosts = false
    @State private var showingPairing = false

    var body: some View {
        ContentUnavailableView {
            Label("Cannot reach the computer", systemImage: "exclamationmark.triangle")
        } description: {
            Text(PublicErrorPresenter.message(
                from: message,
                fallback: String(localized: "The computer could not be reached. Saved data is kept."),
                context: .connection,
            ))
        } actions: {
            // Neither button forgets the pairing, and that is the fix for a bug
            // that cost people their setup: this screen used to offer "Pair
            // again", which called `unpair()` and wiped the stored credential.
            // One dropped request -- a phone changing networks is enough --
            // landed here, and the obvious button made it permanent.
            //
            // The label changes while it works. A retry against a phone that has
            // lost its network takes seconds, and a button that looks identical
            // before, during and after is a button that reads as broken whatever
            // it is doing.
            Button {
                Task {
                    // The list is loaded here rather than inside `reconnect`,
                    // because a refresh that fails calls back into `reconnect`
                    // and doing that while the reconnect flag is held deadlocked
                    // the app.
                    if await model.reconnectFromUser() {
                        await model.refreshSessions()
                    }
                }
            } label: {
                Group {
                    if model.reconnecting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Trying…")
                        }
                    } else {
                        Text("Try again")
                    }
                }
                .foregroundStyle(Theme.onAccent)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.reconnecting)
            .accessibilityIdentifier("failure.retry")
            // Windows out of the buttons, not links: this screen has no
            // navigation stack, so the links it used to carry went nowhere.
            // The list is the only way in now: an on-device agent, and the
            // computers this account owns. There is no code to scan.
            Button("Choose an agent") { showingHosts = true }
                .tint(Theme.accentText)
                .mizarPopover(isPresented: $showingHosts) {
                    HostListView()
                        .frame(width: PopoverSize.compact.width, height: PopoverSize.compact.height)
                }
        }
    }
}

#Preview {
    RootView().environment(AppModel())
}
