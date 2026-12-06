//
//  OnboardingNavigation.swift
//  DSH-Mizar
//
//  Pure route selection and Continue rules for the first-run guide.
//

import MizarKit

/// Where the selected agent runs.
enum OnboardingAgentLocation: String, CaseIterable, Identifiable, Codable {
    case computer
    case local

    var id: String { rawValue }
}

/// Every page the guide knows how to render.
///
/// Raw values remain fixed so launch arguments and persisted interrupted steps
/// keep their meaning.
enum OnboardingStep: Int, CaseIterable, Identifiable {
    case welcome = 0
    case location = 1
    case server = 2
    case desktop = 3
    case account = 4
    case connect = 5
    case sync = 6
    case network = 7
    case summary = 8
    case localSetup = 9

    var id: Int { rawValue }
}

/// Everything the server page's verification can be doing.
enum OnboardingServerCheck: Equatable {
    case idle
    case checking
    case success
    case failure(String)
}

enum OnboardingNavigation {
    /// The route after Welcome, derived only from persisted choices.
    static func visibleSteps(
        location: OnboardingAgentLocation,
        serverMode: ServerMode,
    ) -> [OnboardingStep] {
        switch location {
        case .local:
            return [.welcome, .location, .localSetup, .summary]
        case .computer:
            if serverMode == .selfHosted {
                return [.welcome, .location, .server, .desktop, .connect, .sync, .network, .summary]
            }
            return [.welcome, .location, .server, .desktop, .account, .sync, .network, .summary]
        }
    }

    static func progressIndex(for step: OnboardingStep, in visibleSteps: [OnboardingStep]) -> Int {
        visibleSteps.firstIndex(of: step) ?? 0
    }

    static func previousStep(
        before step: OnboardingStep,
        in visibleSteps: [OnboardingStep],
    ) -> OnboardingStep? {
        guard let index = visibleSteps.firstIndex(of: step), index > 0 else { return nil }
        return visibleSteps[index - 1]
    }

    static func nextStep(
        after step: OnboardingStep,
        in visibleSteps: [OnboardingStep],
    ) -> OnboardingStep? {
        guard let index = visibleSteps.firstIndex(of: step), index + 1 < visibleSteps.count else {
            return nil
        }
        return visibleSteps[index + 1]
    }

    /// Reconcile a restored or launch-seeded page against the exact route that
    /// owns the current location and server mode. An invalid private page seed
    /// must never place `.account` inside the self-hosted route.
    static func coherentStep(
        _ requested: OnboardingStep,
        location: OnboardingAgentLocation,
        serverMode: ServerMode,
    ) -> OnboardingStep {
        let steps = visibleSteps(location: location, serverMode: serverMode)
        if steps.contains(requested) { return requested }
        return steps.contains(.location) ? .location : .welcome
    }

    /// The account continues only when a real, usable session exists.
    static func accountContinue(isSignedIn: Bool) -> Bool {
        isSignedIn
    }

    /// Self-hosted onboarding has no skip. At least one pairing under the exact
    /// current origin is required.
    static func connectContinue(pairedComputers: Int) -> Bool {
        pairedComputers > 0
    }

    /// A row is ready only when the coordinator has a durably persisted,
    /// scope-verified first screen for every required row.
    static func syncContinue(
        rosterObservation: OnboardingSyncCoordinator.RosterObservation,
        canContinue: Bool,
    ) -> Bool {
        rosterObservation == .complete && canContinue
    }

    /// The official server needs no probe. A self-hosted server must have
    /// answered at the same normalized origin currently in the draft.
    static func serverContinue(
        choice: ServerMode,
        check: @autoclosure () -> OnboardingServerCheck,
        verifiedOrigin: @autoclosure () -> String?,
        draft: @autoclosure () -> ServerSelection,
    ) -> Bool {
        guard choice == .selfHosted else { return true }
        guard check() == .success else { return false }
        return verifiedOrigin() == draft().normalizedOrigin
    }
}
