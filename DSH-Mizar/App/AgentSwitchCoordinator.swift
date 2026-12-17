import Foundation
import MizarKit

/// Owns the single task ticket behind a full-screen Agent switch.
@MainActor
final class AgentSwitchCoordinator {
    struct Ticket: Equatable, Sendable {
        let id: UInt64
        let target: AgentTarget
    }

    private(set) var active: Ticket?
    private var nextID: UInt64 = 0

    /// Starts one switch unless another one is still running.
    func begin(_ target: AgentTarget) -> Ticket? {
        guard active == nil else { return nil }
        nextID &+= 1
        let ticket = Ticket(id: nextID, target: target)
        active = ticket
        return ticket
    }

    func isCurrent(_ ticket: Ticket) -> Bool {
        active == ticket
    }

    @discardableResult
    func finish(_ ticket: Ticket) -> Bool {
        guard isCurrent(ticket) else { return false }
        active = nil
        return true
    }
}

/// Pure decisions used by the Agent switch path.
enum AgentSwitchPolicy {
    enum Route: Equatable {
        /// A live computer can report an offline agent with local history.
        case cachedDirectory
        /// An account desktop must mint a new engine-scoped credential.
        case accountReconnect
        /// A stored pairing may redial, or open its exact cached directory.
        case storedReconnect
        /// Both surfaces share one socket and one credential.
        case sameEngineSurface
        /// A row that is not open only remembers the choice.
        case storedPreference
    }

    enum EngineConfirmation: Equatable {
        case matches
        case legacyWithoutScope
        case mismatch
    }

    static func isAccountPairing(
        isSelfHosted: Bool,
        deviceId: String,
        hostId: String,
        usesAccountRelay: Bool,
    ) -> Bool {
        !isSelfHosted
            && deviceId == hostId
            && usesAccountRelay
    }

    static func route(
        isOpenHost: Bool,
        isAccountHost: Bool,
        isSelfHosted: Bool,
        currentEngine: AgentEngine?,
        targetEngine: AgentEngine,
        targetAvailable: Bool? = nil,
    ) -> Route {
        guard isOpenHost else { return .storedPreference }
        if currentEngine == targetEngine { return .sameEngineSurface }
        if targetAvailable == false { return .cachedDirectory }
        if isAccountHost, !isSelfHosted { return .accountReconnect }
        return .storedReconnect
    }

    /// A reported scope must match. An older host that omits the field keeps
    /// its compatibility path; the connection tag still proves which read it is.
    static func confirmation(
        engine expected: AgentEngine,
        reported: String?,
    ) -> EngineConfirmation {
        guard let reported else { return .legacyWithoutScope }
        guard let actual = AgentEngine(rawValue: reported) else { return .mismatch }
        return actual == expected ? .matches : .mismatch
    }

}

struct AgentSwitchFailure: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

struct AgentSwitchSuperseded: Error {}
