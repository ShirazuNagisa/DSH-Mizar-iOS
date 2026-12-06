//
//  OnboardingAdoptionAuthority.swift
//  DSH-Mizar
//
//  Resolves the exact directory row an onboarding entry may adopt.
//
//  The coordinator freezes the candidate order and returns one typed entry.
//  This type is the second half of that contract: it validates the entry's
//  scope and canonical ownership against the exact directory device, and it
//  refuses ambiguous ownership instead of falling back to another row.
//

import Foundation
import MizarKit

enum OnboardingAdoptionAuthority {
    enum Rejection: Error, Equatable, Sendable {
        case scopeMismatch
        case candidateIsNotFirst
        case unknownDirectoryRow
        case canonicalOwnershipMissing
        case canonicalOwnershipAmbiguous
        case canonicalOwnershipConflict
    }

    struct Resolution: Equatable, Sendable {
        let directoryDeviceId: String
        let canonicalHostId: String
    }

    /// Validate one official onboarding entry and name the one directory row it
    /// may adopt.
    ///
    /// - Parameters:
    ///   - entry: the exact frozen selection returned by the coordinator.
    ///   - server: the environment's current server scope.
    ///   - directoryDeviceIds: every device id the account directory currently
    ///     lists, including rows omitted by a successful recheck.
    ///   - canonicalHostIds: the verified directory-device to canonical-host map
    ///     for the exact signed-in account.
    /// - Returns: the exact directory row, or a rejection. A rejection never
    ///   carries another row.
    static func resolveOfficial(
        entry: OnboardingSyncCoordinator.FirstScreenEntry,
        server: RemoteServerScope,
        directoryDeviceIds: Set<String>,
        canonicalHostIds: [String: String],
    ) -> Result<Resolution, Rejection> {
        guard server.serverMode == .official,
              entry.candidate.source == .officialDirectory,
              entry.candidateID == entry.candidate.id,
              entry.candidate.server == server,
              entry.candidateID.server == server,
              entry.verifiedScope.serverScope == server,
              entry.snapshot.scope == entry.verifiedScope,
              entry.snapshot.scope.serverScope == server
        else { return .failure(.scopeMismatch) }

        if let expectedAgentId = entry.candidate.expectedAgentId,
           entry.verifiedScope.agentId != expectedAgentId {
            return .failure(.scopeMismatch)
        }

        let directoryDeviceId = entry.candidate.directoryDeviceId
        guard !directoryDeviceId.isEmpty,
              directoryDeviceIds.contains(directoryDeviceId)
        else { return .failure(.unknownDirectoryRow) }

        let canonicalHostId = entry.verifiedScope.hostId
        guard canonicalHostIds[directoryDeviceId] == canonicalHostId else {
            return .failure(.canonicalOwnershipMissing)
        }

        // The exact row must be the only directory row that claims this
        // canonical host. Zero or several owners means there is no single
        // machine this snapshot can be adopted as, so entry must stop rather
        // than pick one from dictionary order.
        let owners = directoryDeviceIds.filter {
            canonicalHostIds[$0] == canonicalHostId
        }
        guard owners.count == 1, owners.contains(directoryDeviceId) else {
            return .failure(
                owners.count > 1
                    ? .canonicalOwnershipAmbiguous
                    : .canonicalOwnershipConflict,
            )
        }

        return .success(
            Resolution(
                directoryDeviceId: directoryDeviceId,
                canonicalHostId: canonicalHostId,
            ),
        )
    }

    /// Validate one self-hosted entry. The paired origin and host id are the
    /// whole identity here, and the exact directory device is the host id.
    static func resolveSelfHosted(
        entry: OnboardingSyncCoordinator.FirstScreenEntry,
        server: RemoteServerScope,
        knownHostIds: Set<String>,
    ) -> Result<String, Rejection> {
        guard server.serverMode == .selfHosted,
              entry.candidate.source == .selfHostedPairing,
              entry.candidateID == entry.candidate.id,
              entry.candidate.server == server,
              entry.candidateID.server == server,
              entry.candidate.expectedHostId == entry.candidate.directoryDeviceId,
              entry.verifiedScope.serverScope == server,
              entry.snapshot.scope == entry.verifiedScope,
              entry.snapshot.scope.serverScope == server,
              entry.verifiedScope.hostId == entry.candidate.directoryDeviceId,
              knownHostIds.contains(entry.candidate.directoryDeviceId)
        else { return .failure(.scopeMismatch) }

        if let expectedAgentId = entry.candidate.expectedAgentId,
           entry.verifiedScope.agentId != expectedAgentId {
            return .failure(.scopeMismatch)
        }

        return .success(entry.candidate.directoryDeviceId)
    }
}
