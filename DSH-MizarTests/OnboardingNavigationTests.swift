import MizarKit
import Testing
@testable import DSH_Mizar

@Suite("Onboarding navigation")
struct OnboardingNavigationTests {
    @Test("debug step raw values stay stable")
    func debugStepRawValues() {
        #expect(OnboardingStep.allCases.map(\.rawValue) == Array(0...9))
        #expect(OnboardingStep(rawValue: 1) == .location)
        #expect(OnboardingStep(rawValue: 5) == .connect)
        #expect(OnboardingStep(rawValue: 6) == .sync)
        #expect(OnboardingStep(rawValue: 9) == .localSetup)
    }

    @Test("the local route has no remote setup pages")
    func localOrdering() {
        #expect(OnboardingNavigation.visibleSteps(location: .local, serverMode: .official) == [
            .welcome,
            .location,
            .localSetup,
            .summary,
        ])
    }

    @Test("the official route includes account and remote sync")
    func officialOrdering() {
        #expect(OnboardingNavigation.visibleSteps(location: .computer, serverMode: .official) == [
            .welcome,
            .location,
            .server,
            .desktop,
            .account,
            .sync,
            .network,
            .summary,
        ])
    }

    @Test("the self-hosted route requires pairing and remote sync")
    func selfHostedOrdering() {
        #expect(OnboardingNavigation.visibleSteps(location: .computer, serverMode: .selfHosted) == [
            .welcome,
            .location,
            .server,
            .desktop,
            .connect,
            .sync,
            .network,
            .summary,
        ])
    }

    @Test("adjacent navigation stops at the route boundaries")
    func visibleBoundaries() {
        let steps = OnboardingNavigation.visibleSteps(location: .computer, serverMode: .official)
        #expect(OnboardingNavigation.progressIndex(for: .welcome, in: steps) == 0)
        #expect(OnboardingNavigation.previousStep(before: .welcome, in: steps) == nil)
        #expect(OnboardingNavigation.nextStep(after: .welcome, in: steps) == .location)
        #expect(OnboardingNavigation.previousStep(before: .summary, in: steps) == .network)
        #expect(OnboardingNavigation.nextStep(after: .summary, in: steps) == nil)
    }

    @Test("restored and debug pages are reconciled with the selected route")
    func coherentStep() {
        #expect(OnboardingNavigation.coherentStep(
            .account,
            location: .computer,
            serverMode: .official,
        ) == .account)
        #expect(OnboardingNavigation.coherentStep(
            .account,
            location: .computer,
            serverMode: .selfHosted,
        ) == .location)
        #expect(OnboardingNavigation.coherentStep(
            .connect,
            location: .computer,
            serverMode: .official,
        ) == .location)
        #expect(OnboardingNavigation.coherentStep(
            .sync,
            location: .local,
            serverMode: .official,
        ) == .location)
    }

    @Test("account Continue requires a usable sign-in")
    func accountContinue() {
        #expect(OnboardingNavigation.accountContinue(isSignedIn: true))
        #expect(!OnboardingNavigation.accountContinue(isSignedIn: false))
    }

    @Test("self-hosted Continue never offers a skip")
    func connectContinue() {
        #expect(!OnboardingNavigation.connectContinue(pairedComputers: 0))
        #expect(OnboardingNavigation.connectContinue(pairedComputers: 1))
    }

    @Test("sync Continue requires a complete roster and every required first screen")
    func syncContinue() {
        #expect(!OnboardingNavigation.syncContinue(
            rosterObservation: .failed,
            canContinue: true,
        ))
        #expect(!OnboardingNavigation.syncContinue(
            rosterObservation: .complete,
            canContinue: false,
        ))
        #expect(OnboardingNavigation.syncContinue(
            rosterObservation: .complete,
            canContinue: true,
        ))
    }

    @Test("official server ignores verification state")
    func officialServerContinue() {
        #expect(OnboardingNavigation.serverContinue(
            choice: .official,
            check: .failure("unreachable"),
            verifiedOrigin: nil,
            draft: .official,
        ))
    }

    @Test("self-hosted Continue requires the exact normalized origin")
    func selfHostedServerContinue() {
        let draft = ServerSelection(mode: .selfHosted, origin: " Relay.Example.com/ ")
        #expect(!OnboardingNavigation.serverContinue(
            choice: .selfHosted,
            check: .idle,
            verifiedOrigin: "https://relay.example.com",
            draft: draft,
        ))
        #expect(OnboardingNavigation.serverContinue(
            choice: .selfHosted,
            check: .success,
            verifiedOrigin: "https://relay.example.com",
            draft: draft,
        ))
        #expect(!OnboardingNavigation.serverContinue(
            choice: .selfHosted,
            check: .success,
            verifiedOrigin: "https://other.example.com",
            draft: draft,
        ))
    }

    @Test("Root gates every launch entry until onboarding completes")
    func rootLaunchGateIsDocumentedInSource() throws {
        try AppSourceContract.expectFragments(
            [
                "guard onboardingDone || Self.skipOnboarding else { return }",
                "onboardingDone.description",
                "onboardingStarted.description",
                "LastOpenedHostStore.stored() != nil",
            ],
            in: "DSH-Mizar/Views/RootView.swift",
            describing: "the completed-guide launch gate",
        )
    }

    @Test("replay is an overlay and never clears the completed flag")
    func replayDoesNotDismantleTheShell() throws {
        try AppSourceContract.expectFragments(
            [
                "fullScreenCover(isPresented: $replayRequested)",
                "OnboardingView(",
                "isUpdate: true",
            ],
            in: "DSH-Mizar/Views/RootView.swift",
            describing: "the mounted-shell replay overlay",
        )
        let about = try AppSourceContract.text(at: "DSH-Mizar/Views/Settings/AboutSettingsView.swift")
        #expect(about.contains("replayRequested = true"))
        #expect(!about.contains("onboardingDone = false"))
        #expect(!about.contains("onboardingStarted = true"))
    }

    @Test("owned public error surfaces use the structured sanitizer")
    func publicErrorSurfaces() throws {
        try AppSourceContract.expectFragments(
            [
                "PublicErrorPresenter.message(",
                "Saved data is kept.",
                "context: .connection",
            ],
            in: "DSH-Mizar/Views/RootView.swift",
            describing: "the root public-error surface",
        )
        try AppSourceContract.expectFragments(
            [
                "PublicErrorPresenter.message(",
                "The pairing could not be completed.",
                "The computer list could not be loaded.",
                "context: .account",
            ],
            in: "DSH-Mizar/Views/HostListView.swift",
            describing: "the host-list public-error surface",
        )
    }

    @Test("the guide no longer renders plan or legacy refresh pages")
    func legacyPagesAreRemoved() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Onboarding/OnboardingView.swift")
        #expect(!source.contains("onboarding.plan"))
        #expect(!source.contains("runReload"))
        #expect(source.contains("Sync now"))
        #expect(source.contains("readyAgentCount"))
        #expect(source.contains("readySnapshotCount"))
    }

    @Test("onboarding restores through route reconciliation")
    func restoreUsesRouteReconciliation() throws {
        try AppSourceContract.expectFragments(
            [
                "OnboardingNavigation.coherentStep(",
                "serverMode: serverChoice",
                "serverMode: mode",
            ],
            in: "DSH-Mizar/Views/Onboarding/OnboardingView.swift",
            describing: "restored route coherence",
        )
    }
}
