//
//  SessionSettingsController.swift
//  DSH-Mizar
//
//  One exact session's last-known settings data, durable pending intent and
//  authoritative host result.
//

import Foundation
import MizarKit
import Observation

/// The state shared by the model and permission controls.
enum SessionSettingsAuthorityPhase: Equatable, Sendable {
    case noScope
    case cacheOnly
    case localPending
    case submitting
    case queryOnly
    case confirmed
    case conflict(SessionOperationConflict)
    case rejected(String)
    case unsupportedHost
    case unavailable(String)
}

enum SessionSettingsErrorKey: Equatable, Sendable {
    case cacheUnreadable
    case intentWriteFailed
    case revisionMissing
    case hostUnsupported
    case protocolFailure
    case responseUnknown
}

enum SessionSettingsSetterRoute: Equatable, Sendable {
    case remote(RemoteSessionScope)
    case localLegacy
    case unavailableRemote

    init(isLocalAgentMode: Bool, scope: RemoteSessionScope?) {
        if isLocalAgentMode {
            self = .localLegacy
        } else if let scope {
            self = .remote(scope)
        } else {
            self = .unavailableRemote
        }
    }
}

struct SessionPermissionReviewProjection: Equatable, Sendable {
    let operationID: SessionOperationID
    let localConfiguration: SessionTurnConfiguration
    let observed: SessionObservedSettings
    let canAdoptObserved: Bool
    let canRetryLocalAtObservedRevision: Bool
    let canCancel: Bool
}

/// One fresh settings receipt bound to the operation a person is reviewing.
struct SessionPermissionObservation: Equatable, Sendable {
    let scope: RemoteSessionScope
    let requestedOperationID: SessionOperationID
    let resolutionOperationID: SessionOperationID
    let observed: SessionObservedSettings
}

/// A request seam for the future settings methods.
///
/// The app's connection layer can adapt this without exposing `MizarConnection`
/// to the controller. The controller sends only the three method names below.
struct SessionSettingsRPC: Sendable {
    typealias Request = @Sendable (
        _ method: String,
        _ payload: JSONValue?,
    ) async throws -> JSONValue?

    let request: Request

    init(request: @escaping Request) {
        self.request = request
    }
}

enum SessionSettingsWireMethod {
    static let get = "session.settings.get"
    static let apply = "session.settings.apply"
    static let status = "session.operation.status"
}

struct SessionOperationReceipt: Decodable, Sendable {
    let operationId: String?
    let sessionId: String?
    let operationKind: String?
    let status: String?
    let state: String?
    let acceptedRevision: String?
    let revision: String?
    let configuration: SessionTurnConfiguration?
    let conflict: SessionOperationConflict?
    let failureCode: String?
    let reason: String?
    let turnId: String?
    let requestId: String?
    let messageId: String?
    let permissionGeneration: String?

    private enum CodingKeys: String, CodingKey {
        case operationId, sessionId, operationKind, status, state
        case acceptedRevision, revision, configuration, conflict
        case failureCode, reason, turnId, requestId, messageId
        case permissionGeneration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operationId = try container.decodeIfPresent(String.self, forKey: .operationId)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
        operationKind = try container.decodeIfPresent(String.self, forKey: .operationKind)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        state = try container.decodeIfPresent(String.self, forKey: .state)
        // A host that still sends the ledger's integer must not fail the
        // whole receipt. One bad field used to leave the queue on
        // "result unknown" after the turn had already finished.
        acceptedRevision = Self.revisionText(container, forKey: .acceptedRevision)
        revision = Self.revisionText(container, forKey: .revision)
        configuration = try container.decodeIfPresent(
            SessionTurnConfiguration.self,
            forKey: .configuration,
        )
        conflict = try container.decodeIfPresent(
            SessionOperationConflict.self,
            forKey: .conflict,
        )
        failureCode = try container.decodeIfPresent(String.self, forKey: .failureCode)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        turnId = try container.decodeIfPresent(String.self, forKey: .turnId)
        requestId = try container.decodeIfPresent(String.self, forKey: .requestId)
        messageId = try container.decodeIfPresent(String.self, forKey: .messageId)
        permissionGeneration = try container.decodeIfPresent(
            String.self,
            forKey: .permissionGeneration,
        )
    }

    /// A revision is a string on the wire. Older hosts echo the ledger's
    /// integer; both have to become the same text.
    private static func revisionText(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys,
    ) -> String? {
        if let text = try? container.decodeIfPresent(String.self, forKey: key) {
            return text
        }
        if let whole = try? container.decodeIfPresent(UInt64.self, forKey: key) {
            return String(whole)
        }
        guard let number = try? container.decodeIfPresent(Double.self, forKey: key),
              number.isFinite,
              number >= 0,
              number.rounded() == number
        else { return nil }
        return String(UInt64(number))
    }

    var effectiveStatus: String? { status ?? state }

    /// A turn id is usable only for a completed operation with an explicit id.
    var confirmedTurnId: String? {
        effectiveStatus == "completed" ? turnId : nil
    }
}

/// The observable settings projection for the selected conversation.
@MainActor
@Observable
final class SessionSettingsController {
    @ObservationIgnored private let outbox: SessionOperationOutbox
    @ObservationIgnored private let cache: ScopedSessionSettingsCache
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let log: ActivityLog

    private(set) var scope: RemoteSessionScope?
    private(set) var modelCatalog: ModelCatalog?
    private(set) var permissionCatalog: PermissionCatalog?
    private(set) var stats: SessionStatsFrame?
    private(set) var settingsCapability: RemoteFeatureCapability = .unknown
    private(set) var queueCapability: RemoteFeatureCapability = .unknown
    private(set) var lastKnownAt: Date?
    private(set) var pendingConfiguration: SessionTurnConfiguration?
    private(set) var confirmedConfiguration: SessionTurnConfiguration?
    private(set) var pendingOperationID: SessionOperationID?
    private(set) var pendingGeneration: Int?
    private(set) var pendingExpectedRevision: String?
    private(set) var confirmedRevision: String?
    private(set) var queuedOperations: [SessionQueuedOperation] = []
    private(set) var phase: SessionSettingsAuthorityPhase = .noScope
    private(set) var lastErrorKey: SessionSettingsErrorKey?
    @ObservationIgnored private(set) var lastDiagnostic: String?
    @ObservationIgnored private var stateEpoch: UInt64 = 0

    init(
        outbox: SessionOperationOutbox = SessionOperationOutbox(),
        cache: ScopedSessionSettingsCache = ScopedSessionSettingsCache(),
        log: ActivityLog = .shared,
        now: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.outbox = outbox
        self.cache = cache
        self.log = log
        self.now = now
    }

    /// Whether the selected session has a local choice not yet confirmed.
    var hasPendingIntent: Bool { pendingConfiguration != nil }
    var enqueueConfiguration: SessionTurnConfiguration? { currentConfiguration() }
    var enqueueExpectedRevision: String? {
        pendingExpectedRevision ?? confirmedRevision
    }

    /// Switch the projection to one exact session and load its last-known data.
    func focus(
        scope: RemoteSessionScope?,
        stats freshStats: SessionStatsFrame? = nil,
        modelCatalog freshModelCatalog: ModelCatalog? = nil,
        permissionCatalog freshPermissionCatalog: PermissionCatalog? = nil,
    ) async {
        if self.scope != scope {
            stateEpoch &+= 1
            self.scope = scope
            modelCatalog = nil
            permissionCatalog = nil
            stats = nil
            settingsCapability = .unknown
            queueCapability = .unknown
            lastKnownAt = nil
            pendingConfiguration = nil
            confirmedConfiguration = nil
            pendingOperationID = nil
            pendingGeneration = nil
            pendingExpectedRevision = nil
            confirmedRevision = nil
            queuedOperations = []
            lastErrorKey = nil
            lastDiagnostic = nil
            phase = scope == nil ? .noScope : .cacheOnly
        }
        guard let scope else { return }

        do {
            if let snapshot = try await cache.snapshot(for: scope) {
                guard self.scope == scope else { return }
                if modelCatalog == nil { modelCatalog = snapshot.modelCatalog }
                if permissionCatalog == nil { permissionCatalog = snapshot.permissionCatalog }
                stats = snapshot.stats?.merging(stats)
                if let capabilities = snapshot.capabilities {
                    settingsCapability = capabilities.settings
                    queueCapability = capabilities.queue
                }
                lastKnownAt = snapshot.updatedAt
            }
        } catch {
            guard self.scope == scope else { return }
            lastErrorKey = .cacheUnreadable
            recordDiagnostic(error, context: "settings cache read")
            phase = .unavailable(Self.message(for: .cacheUnreadable))
        }

        if freshStats != nil || freshModelCatalog != nil || freshPermissionCatalog != nil {
            await updateCache(
                scope: scope,
                stats: freshStats,
                modelCatalog: freshModelCatalog,
                permissionCatalog: freshPermissionCatalog,
            )
        }
        await refreshPending(for: scope)
        await refreshQueue(for: scope)
    }

    /// Cache a fresh complete catalogue answer.
    func updateCatalogs(
        scope: RemoteSessionScope,
        modelCatalog: ModelCatalog? = nil,
        permissionCatalog: PermissionCatalog? = nil,
    ) async {
        await updateCache(
            scope: scope,
            stats: nil,
            modelCatalog: modelCatalog,
            permissionCatalog: permissionCatalog,
        )
    }

    /// Cache a fresh stats answer while keeping fields the answer omitted.
    func updateStats(
        scope: RemoteSessionScope,
        stats: SessionStatsFrame,
    ) async {
        await updateCache(
            scope: scope,
            stats: stats,
            modelCatalog: nil,
            permissionCatalog: nil,
        )
    }

    /// Remember a host.info answer for the open conversation.
    ///
    /// A pairing code has no account scope yet. The composer still has to use
    /// the answer the computer just gave, instead of staying on "unknown" and
    /// locking attachments that the computer can already accept.
    func adoptLiveCapabilities(_ capabilities: SessionFeatureCapabilities) {
        settingsCapability = capabilities.settings
        queueCapability = capabilities.queue
    }

    /// Adopt the capability names read from this exact host and agent.
    func updateCapabilities(
        scope: RemoteSessionScope,
        capabilities: SessionFeatureCapabilities,
    ) async {
        await updateCache(
            scope: scope,
            stats: nil,
            modelCatalog: nil,
            permissionCatalog: nil,
            capabilities: capabilities,
        )
    }

    /// Durably enqueue a send. Nothing is transmitted by this method.
    func enqueueMessage(
        scope: RemoteSessionScope,
        text: String,
        expectedRevision: String,
        expectedTurnConfig: SessionTurnConfiguration,
        attachments: [SessionQueuedAttachment] = [],
        mode: PromptMode = .queue,
    ) async throws -> SessionQueuedMessage {
        await ensureScope(scope)
        try await outbox.restore()
        let message = try await outbox.queueMessage(
            scope: scope,
            text: text,
            expectedRevision: expectedRevision,
            expectedTurnConfig: expectedTurnConfig,
            attachments: attachments,
            mode: mode,
        )
        await refreshQueue(for: scope)
        return message
    }

    func beginSessionDraft(
        agent: RemoteAgentScope,
        text: String,
        configuration: SessionTurnConfiguration,
        expectedRevision: String? = nil,
        workspacePath: String? = nil,
    ) async throws -> SessionDraft {
        try await outbox.restore()
        return try await outbox.beginDraft(
            agent: agent,
            text: text,
            configuration: configuration,
            expectedRevision: expectedRevision,
            workspacePath: workspacePath,
        )
    }

    func sessionDrafts() async throws -> [SessionDraft] {
        try await outbox.restore()
        return try await outbox.drafts()
    }

    func prepareCreateOperation(
        draftScope: RemoteSessionScope,
        operationID: SessionOperationID,
    ) async throws -> SessionQueuedOperation {
        try await outbox.restore()
        return try await outbox.prepareSubmission(
            scope: draftScope,
            operationID: operationID,
        )
    }

    func bindSessionDraft(
        _ draftID: SessionDraftID,
        to scope: RemoteSessionScope,
    ) async throws -> SessionDraft {
        try await outbox.restore()
        return try await outbox.bindDraft(draftID, to: scope)
    }

    func recordCreateResult(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        result: SessionHostResult,
    ) async throws {
        try await outbox.recordHostResult(
            scope: scope,
            operationID: operationID,
            result: result,
        )
    }

    /// Persist `submitting` immediately before an authenticated transport call.
    func prepareQueuedMessage(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
    ) async throws -> SessionQueuedOperation {
        try await outbox.restore()
        let operation = try await outbox.prepareSubmission(
            scope: scope,
            operationID: operationID,
        )
        await refreshQueue(for: scope)
        return operation
    }

    /// Durably record a host receipt for a queued message.
    func recordQueuedMessageResult(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        result: SessionHostResult,
    ) async throws {
        try await outbox.recordHostResult(
            scope: scope,
            operationID: operationID,
            result: result,
        )
        await refreshQueue(for: scope)
    }

    @discardableResult
    func resolvePermissionAction(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        action: SessionPermissionResolutionAction,
        rpc: SessionSettingsRPC? = nil,
    ) async throws -> SessionQueuedOperation {
        let before = try await permissionResolutionOperation(
            scope: scope,
            operationID: operationID,
        )
        if case .cancel = action {
            let operation = try await outbox.resolvePermissionAction(
                scope: scope,
                operationID: before.resolution.id,
                action: action,
            )
            await refreshPending(for: scope)
            await refreshQueue(for: scope)
            return operation
        }

        guard let rpc else {
            throw SessionOperationOutboxError.invalidPermissionVerification
        }
        let observation = try await fetchPendingPermission(
            scope: scope,
            operationID: operationID,
            rpc: rpc,
        )
        guard Self.action(action, matches: observation.observed) else {
            throw SessionOperationOutboxError.invalidPermissionVerification
        }
        let after = try await permissionResolutionOperation(
            scope: scope,
            operationID: operationID,
        )
        guard before.resolution.id == after.resolution.id,
              before.resolution.state == after.resolution.state else {
            throw SessionOperationOutboxError.invalidPermissionVerification
        }

        let operation = try await outbox.resolvePermissionAction(
            scope: scope,
            operationID: observation.resolutionOperationID,
            action: action,
        )
        await refreshPending(for: scope)
        await refreshQueue(for: scope)
        return operation
    }

    func markQueuedAttachmentUploading(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        attachmentID: String,
    ) async throws {
        _ = try await outbox.markAttachmentUploading(
            scope: scope,
            messageID: operationID,
            attachmentID: attachmentID,
        )
        await refreshQueue(for: scope)
    }

    func recordQueuedAttachmentUploaded(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        attachmentID: String,
        ref: AttachmentRef,
    ) async throws {
        _ = try await outbox.recordAttachmentUploaded(
            scope: scope,
            messageID: operationID,
            attachmentID: attachmentID,
            ref: ref,
        )
        await refreshQueue(for: scope)
    }

    func recordQueuedAttachmentUploadFailure(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        attachmentID: String,
        code: String,
    ) async throws {
        _ = try await outbox.recordAttachmentUploadFailure(
            scope: scope,
            messageID: operationID,
            attachmentID: attachmentID,
            code: code,
        )
        await refreshQueue(for: scope)
    }

    /// Cancel an unsubmitted send operation while preserving its draft.
    @discardableResult
    func cancelQueuedMessage(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
    ) async throws -> SessionQueuedOperation {
        try await outbox.restore()
        let operation = try await outbox.cancel(
            scope: scope,
            operationID: operationID,
        )
        await refreshQueue(for: scope)
        return operation
    }

    /// Explicitly resume a message paused only by the 24-hour confirmation.
    @discardableResult
    func resumeQueuedMessage(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
    ) async throws -> SessionQueuedOperation {
        try await outbox.restore()
        let operation = try await outbox.confirmUnsubmitted(
            scope: scope,
            operationID: operationID,
        )
        await refreshQueue(for: scope)
        return operation
    }

    func operation(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
    ) async -> SessionQueuedOperation? {
        do {
            try await outbox.restore()
            return try await outbox.operations(for: scope).first {
                $0.id == operationID
            }
        } catch {
            return nil
        }
    }

    func refreshQueueProjection(scope: RemoteSessionScope) async {
        await refreshQueue(for: scope)
    }

    /// Publish and durably record a model choice without claiming host
    /// confirmation.
    @discardableResult
    func recordModelSelection(
        scope: RemoteSessionScope,
        selection: ModelSelection,
        expectedRevision: String? = nil,
    ) async throws -> SessionSettingIntent {
        await ensureScope(scope)
        let previous = currentConfiguration()
        let configuration = SessionTurnConfiguration(
            model: selection,
            permissionPreset: previous?.permissionPreset,
        )
        return try await record(
            scope: scope,
            configuration: configuration,
            expectedRevision: expectedRevision,
            permissionChange: .unchanged,
        )
    }

    /// Publish and durably record a permission choice without claiming host
    /// confirmation.
    @discardableResult
    func recordPermissionSelection(
        scope: RemoteSessionScope,
        permissionPreset: String,
        expectedRevision: String? = nil,
        permissionChange: SessionPermissionChange? = nil,
    ) async throws -> SessionSettingIntent {
        await ensureScope(scope)
        let previous = currentConfiguration()
        let configuration = SessionTurnConfiguration(
            model: previous?.model,
            permissionPreset: permissionPreset,
        )
        return try await record(
            scope: scope,
            configuration: configuration,
            expectedRevision: expectedRevision,
            permissionChange: Self.permissionChange(
                from: previous?.permissionPreset,
                to: permissionPreset,
                explicit: permissionChange,
            ),
        )
    }

    /// Fetch one exact settings receipt for a queued permission review.
    ///
    /// A receipt without the host's permission generation is not evidence a
    /// person can accept. The paused operation stays paused in that case.
    func observePendingPermission(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        rpc: SessionSettingsRPC,
    ) async -> SessionPermissionObservation? {
        do {
            await ensureScope(scope)
            return try await fetchPendingPermission(
                scope: scope,
                operationID: operationID,
                rpc: rpc,
            )
        } catch {
            recordDiagnostic(error, context: "permission review read")
            return nil
        }
    }

    /// Read the current authority through the future method.
    ///
    /// A host that does not declare `session.settings.v1` is not called.
    @discardableResult
    func refreshFromAuthority(
        scope: RemoteSessionScope,
        rpc: SessionSettingsRPC,
        supportsSettingsV1: Bool,
    ) async -> Bool {
        let epoch = stateEpoch
        guard supportsSettingsV1 else {
            phase = .unsupportedHost
            lastErrorKey = .hostUnsupported
            return false
        }
        do {
            let value = try await rpc.request(
                SessionSettingsWireMethod.get,
                .object(["sessionId": .string(scope.sessionId)]),
            )
            let response = try decodeAuthorityResponse(value)
            return adoptAuthoritySnapshot(
                response,
                requestedScope: scope,
                epoch: epoch,
            )
        } catch {
            await noteRPCCallFailure(
                error,
                requestedScope: scope,
                operationID: nil,
                generation: nil,
                epoch: epoch,
                duringSubmission: false,
            )
            return false
        }
    }

    /// Submit the current durable intent through the future apply method.
    ///
    /// `prepareSubmission` writes `submitting` before the transport is called.
    /// A timeout becomes query-only. A host that lacks the capability keeps the
    /// local intent and reports only that an update is required.
    @discardableResult
    func applyPending(
        scope: RemoteSessionScope,
        rpc: SessionSettingsRPC,
        supportsSettingsV1: Bool,
        expectedRevision: String? = nil,
    ) async -> Bool {
        guard supportsSettingsV1 else {
            phase = .unsupportedHost
            lastErrorKey = .hostUnsupported
            return false
        }
        guard let operationID = pendingOperationID,
              let generation = pendingGeneration,
              let configuration = pendingConfiguration else {
            return false
        }
        guard let revision = expectedRevision ?? pendingExpectedRevision else {
            phase = .localPending
            lastErrorKey = .revisionMissing
            return false
        }
        let epoch = stateEpoch

        do {
            _ = try await outbox.prepareSubmission(
                scope: scope,
                operationID: operationID,
            )
            phase = .submitting
            let payload = try Self.applyPayload(
                operationID: operationID,
                scope: scope,
                expectedRevision: revision,
                configuration: configuration,
            )
            let value = try await rpc.request(
                SessionSettingsWireMethod.apply,
                payload,
            )
            let response = try decodeAuthorityResponse(value)
            return await reconcileMutationReceipt(
                response,
                scope: scope,
                operationID: operationID,
                generation: generation,
                requestedConfiguration: configuration,
                epoch: epoch,
            )
        } catch {
            await noteRPCCallFailure(
                error,
                requestedScope: scope,
                operationID: operationID,
                generation: generation,
                epoch: epoch,
                duringSubmission: true,
            )
            return false
        }
    }

    /// Query an already submitted settings operation.
    @discardableResult
    func queryPending(
        scope: RemoteSessionScope,
        rpc: SessionSettingsRPC,
        supportsSettingsV1: Bool,
    ) async -> Bool {
        guard supportsSettingsV1 else {
            phase = .unsupportedHost
            return false
        }
        guard let operationID = pendingOperationID,
              let generation = pendingGeneration else { return false }
        let epoch = stateEpoch
        do {
            let value = try await rpc.request(
                SessionSettingsWireMethod.status,
                .object([
                    "operationId": .string(operationID.rawValue),
                    "sessionId": .string(scope.sessionId),
                ]),
            )
            let response = try decodeAuthorityResponse(value)
            return await reconcileMutationReceipt(
                response,
                scope: scope,
                operationID: operationID,
                generation: generation,
                requestedConfiguration: pendingConfiguration,
                epoch: epoch,
            )
        } catch {
            await noteRPCCallFailure(
                error,
                requestedScope: scope,
                operationID: operationID,
                generation: generation,
                epoch: epoch,
                duringSubmission: false,
            )
            return false
        }
    }

    private func ensureScope(_ scope: RemoteSessionScope) async {
        if self.scope != scope {
            await focus(scope: scope)
        }
    }

    private func currentConfiguration() -> SessionTurnConfiguration? {
        if let pendingConfiguration { return pendingConfiguration }
        if let confirmedConfiguration { return confirmedConfiguration }
        guard let stats else { return nil }
        return SessionTurnConfiguration(
            model: stats.model?.next ?? stats.model?.lastUsed,
            permissionPreset: stats.permissionPreset,
        )
    }

    private func record(
        scope: RemoteSessionScope,
        configuration: SessionTurnConfiguration,
        expectedRevision: String?,
        permissionChange: SessionPermissionChange,
    ) async throws -> SessionSettingIntent {
        do {
            try await outbox.restore()
            let intent = try await outbox.recordSelection(
                scope: scope,
                configuration: configuration,
                permissionChange: permissionChange,
                expectedRevision: expectedRevision,
            )
            guard self.scope == scope else { return intent }
            stateEpoch &+= 1
            pendingConfiguration = intent.configuration
            pendingOperationID = intent.settingOperationID
            pendingGeneration = intent.generation
            pendingExpectedRevision = expectedRevision
            phase = .localPending
            lastErrorKey = nil
            lastDiagnostic = nil
            return intent
        } catch {
            guard self.scope == scope else { throw error }
            lastErrorKey = .intentWriteFailed
            recordDiagnostic(error, context: "settings intent write")
            phase = .unavailable(Self.message(for: .intentWriteFailed))
            throw error
        }
    }

    private func fetchPendingPermission(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        rpc: SessionSettingsRPC,
    ) async throws -> SessionPermissionObservation {
        let pending = try await permissionResolutionOperation(
            scope: scope,
            operationID: operationID,
        )
        let value = try await rpc.request(
            SessionSettingsWireMethod.get,
            .object(["sessionId": .string(scope.sessionId)]),
        )
        let receipt = try decodeAuthorityResponse(value)
        guard self.scope == scope,
              receipt.sessionId == scope.sessionId,
              receipt.operationId == nil
                || receipt.operationId == pending.resolution.id.rawValue,
              let configuration = receipt.configuration,
              let revision = receipt.revision ?? receipt.acceptedRevision,
              !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let permissionGeneration = receipt.permissionGeneration?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !permissionGeneration.isEmpty else {
            throw SessionOperationOutboxError.invalidPermissionVerification
        }
        return SessionPermissionObservation(
            scope: scope,
            requestedOperationID: operationID,
            resolutionOperationID: pending.resolution.id,
            observed: SessionObservedSettings(
                configuration: configuration,
                revision: revision,
                permissionGeneration: permissionGeneration,
            ),
        )
    }

    private func permissionResolutionOperation(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
    ) async throws -> (
        requested: SessionQueuedOperation,
        resolution: SessionQueuedOperation
    ) {
        try await outbox.restore()
        let operations = try await outbox.operations(for: scope)
        guard let requested = operations.first(where: { $0.id == operationID }) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        let resolution: SessionQueuedOperation
        switch requested.kind {
        case .updateSettings:
            resolution = requested
        case .sendMessage:
            resolution = requested.dependsOn.compactMap { dependencyID in
                operations.first { $0.id == dependencyID }
            }.first { operation in
                guard case .updateSettings = operation.kind else { return false }
                switch operation.state {
                case .paused(.permissionVerificationRequired), .conflict:
                    return true
                default:
                    return false
                }
            } ?? requested
        case .createSession, .stopRun:
            throw SessionOperationOutboxError.invalidPermissionVerification
        }
        switch resolution.state {
        case .paused(.permissionVerificationRequired),
             .paused(.permissionDowngraded),
             .conflict:
            return (requested, resolution)
        default:
            throw SessionOperationOutboxError.invalidPermissionVerification
        }
    }

    private func updateCache(
        scope: RemoteSessionScope,
        stats freshStats: SessionStatsFrame?,
        modelCatalog freshModelCatalog: ModelCatalog?,
        permissionCatalog freshPermissionCatalog: PermissionCatalog?,
        capabilities: SessionFeatureCapabilities? = nil,
    ) async {
        do {
            let snapshot = try await cache.record(
                scope: scope,
                modelCatalog: freshModelCatalog,
                permissionCatalog: freshPermissionCatalog,
                stats: freshStats,
                capabilities: capabilities,
                now: now(),
            )
            guard self.scope == scope, let snapshot else { return }
            if let freshModelCatalog { modelCatalog = freshModelCatalog }
            else if modelCatalog == nil { modelCatalog = snapshot.modelCatalog }
            if let freshPermissionCatalog { permissionCatalog = freshPermissionCatalog }
            else if permissionCatalog == nil { permissionCatalog = snapshot.permissionCatalog }
            if let freshStats { stats = freshStats.merging(stats) }
            else if stats == nil { stats = snapshot.stats }
            if let capabilities {
                settingsCapability = capabilities.settings
                queueCapability = capabilities.queue
            } else if let cached = snapshot.capabilities {
                settingsCapability = cached.settings
                queueCapability = cached.queue
            }
            lastKnownAt = snapshot.updatedAt
        } catch {
            guard self.scope == scope else { return }
            lastErrorKey = .cacheUnreadable
            recordDiagnostic(error, context: "settings cache update")
            if pendingConfiguration == nil {
                phase = .unavailable(Self.message(for: .cacheUnreadable))
            }
        }
    }

    private func refreshPending(for scope: RemoteSessionScope) async {
        let epoch = stateEpoch
        do {
            try await outbox.restore()
            guard self.scope == scope,
                  epoch == stateEpoch,
                  let intent = try await outbox.latestIntent(for: scope),
                  let operation = try await outbox.operations(for: scope).last(where: {
                      $0.id == intent.settingOperationID
                  }) else {
                if self.scope == scope, phase == .cacheOnly {
                    phase = .cacheOnly
                }
                return
            }
            guard self.scope == scope, epoch == stateEpoch else { return }
            pendingOperationID = operation.id
            pendingGeneration = intent.generation
            pendingExpectedRevision = expectedRevision(from: operation.kind)
            switch operation.state {
            case .localIntent, .ready, .awaitingConfirmation, .paused:
                pendingConfiguration = intent.configuration
                phase = .localPending
            case .submitting:
                pendingConfiguration = intent.configuration
                phase = .submitting
            case .awaitingQuery:
                pendingConfiguration = intent.configuration
                phase = .queryOnly
            case .accepted, .executing, .completed:
                pendingConfiguration = nil
                confirmedConfiguration = intent.configuration
                confirmedRevision = expectedRevision(from: operation.kind)
                phase = .confirmed
            case .rejected(let reason):
                pendingConfiguration = intent.configuration
                phase = .rejected(reason)
            case .conflict(let conflict):
                pendingConfiguration = intent.configuration
                phase = .conflict(conflict)
            case .canceled:
                pendingConfiguration = nil
                phase = .cacheOnly
            }
        } catch {
            guard self.scope == scope, epoch == stateEpoch else { return }
            lastErrorKey = .intentWriteFailed
            recordDiagnostic(error, context: "settings journal read")
            phase = .unavailable(Self.message(for: .intentWriteFailed))
        }
    }

    private func refreshQueue(for scope: RemoteSessionScope) async {
        let epoch = stateEpoch
        do {
            try await outbox.restore()
            let operations = try await outbox.operations(for: scope).filter {
                if case .sendMessage = $0.kind { return true }
                return false
            }
            guard epoch == stateEpoch, self.scope == scope else { return }
            queuedOperations = operations
        } catch {
            guard epoch == stateEpoch, self.scope == scope else { return }
            recordDiagnostic(error, context: "settings queue projection")
            lastErrorKey = .intentWriteFailed
        }
    }

    private func adoptAuthoritySnapshot(
        _ response: SessionOperationReceipt,
        requestedScope: RemoteSessionScope,
        epoch: UInt64,
    ) -> Bool {
        guard self.scope == requestedScope,
              response.sessionId == nil || response.sessionId == requestedScope.sessionId else {
            return false
        }
        let revision = response.revision ?? response.acceptedRevision
        guard response.configuration != nil || revision != nil else {
            return false
        }

        if let configuration = response.configuration {
            confirmedConfiguration = configuration
        }
        if let revision {
            confirmedRevision = revision
            pendingExpectedRevision = revision
        }
        guard epoch == stateEpoch, self.scope == requestedScope else {
            return true
        }
        if pendingConfiguration == nil {
            phase = .confirmed
        } else if phase == .cacheOnly {
            phase = .localPending
        }
        return true
    }

    private func reconcileMutationReceipt(
        _ response: SessionOperationReceipt,
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        generation: Int,
        requestedConfiguration: SessionTurnConfiguration?,
        epoch: UInt64,
    ) async -> Bool {
        guard self.scope == scope,
              response.sessionId == nil || response.sessionId == scope.sessionId,
              response.operationId == nil || response.operationId == operationID.rawValue,
              let status = response.effectiveStatus else {
            return false
        }

        switch status {
        case "accepted", "reserved", "enqueued", "running", "executing":
            do {
                try await outbox.recordHostResult(
                    scope: scope,
                    operationID: operationID,
                    result: .accepted,
                )
            } catch {
                recordPersistenceFailure(error)
                return false
            }
            converge(
                configuration: response.configuration ?? requestedConfiguration,
                revision: response.acceptedRevision ?? response.revision,
                scope: scope,
                operationID: operationID,
                generation: generation,
                epoch: epoch,
            )
            return true
        case "completed":
            guard let revision = response.revision ?? response.acceptedRevision,
                  let configuration = response.configuration ?? requestedConfiguration else {
                lastErrorKey = .protocolFailure
                return false
            }
            do {
                _ = try await outbox.recordSettingsCompletion(
                    scope: scope,
                    operationID: operationID,
                    configuration: configuration,
                    revision: revision,
                )
            } catch {
                recordPersistenceFailure(error)
                return false
            }
            converge(
                configuration: configuration,
                revision: revision,
                scope: scope,
                operationID: operationID,
                generation: generation,
                epoch: epoch,
            )
            return true
        case "failed":
            let reason = response.failureCode ?? response.reason ?? "SETTINGS_UNAVAILABLE"
            do {
                try await outbox.recordHostResult(
                    scope: scope,
                    operationID: operationID,
                    result: .rejected(reason: reason),
                )
            } catch {
                recordPersistenceFailure(error)
                return false
            }
            if epoch == stateEpoch,
               self.scope == scope,
               pendingOperationID == operationID,
               pendingGeneration == generation {
                lastErrorKey = .protocolFailure
                phase = .rejected(Self.message(for: .protocolFailure))
            }
            return true
        case "unknown":
            do {
                try await outbox.recordHostResult(
                    scope: scope,
                    operationID: operationID,
                    result: .responseLost,
                )
            } catch {
                recordPersistenceFailure(error)
                return false
            }
            if epoch == stateEpoch,
               self.scope == scope,
               pendingOperationID == operationID,
               pendingGeneration == generation {
                lastErrorKey = .responseUnknown
                phase = .queryOnly
            }
            return true
        default:
            return false
        }
    }

    private func converge(
        configuration: SessionTurnConfiguration?,
        revision: String?,
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        generation: Int,
        epoch: UInt64,
    ) {
        guard epoch == stateEpoch,
              self.scope == scope,
              pendingOperationID == operationID,
              pendingGeneration == generation else {
            return
        }
        if let configuration { confirmedConfiguration = configuration }
        if let revision {
            confirmedRevision = revision
            pendingExpectedRevision = revision
        }
        pendingConfiguration = nil
        phase = .confirmed
        lastErrorKey = nil
        lastDiagnostic = nil
    }

    private func noteRPCCallFailure(
        _ error: any Error,
        requestedScope: RemoteSessionScope,
        operationID: SessionOperationID?,
        generation: Int?,
        epoch: UInt64,
        duringSubmission: Bool,
    ) async {
        guard self.scope == requestedScope else { return }
        recordDiagnostic(error, context: "settings RPC")

        if let mizar = error as? MizarError {
            if mizar.known == .notImplemented {
                lastErrorKey = .hostUnsupported
                phase = .unsupportedHost
                return
            }
            if mizar.code == "SETTINGS_CONFLICT" {
                guard let operationID, let generation else { return }
                let conflict = SessionOperationConflict(
                    reason: "SETTINGS_CONFLICT",
                    expectedRevision: pendingExpectedRevision,
                    observedRevision: nil,
                    expectedConfiguration: pendingConfiguration,
                    observedConfiguration: nil,
                )
                do {
                    try await outbox.recordHostResult(
                        scope: requestedScope,
                        operationID: operationID,
                        result: .conflict(conflict),
                    )
                } catch {
                    recordPersistenceFailure(error)
                    return
                }
                if epoch == stateEpoch,
                   pendingOperationID == operationID,
                   pendingGeneration == generation {
                    lastErrorKey = .protocolFailure
                    phase = .conflict(conflict)
                }
                return
            }
            if mizar.code == "SETTINGS_UNSUPPORTED" {
                lastErrorKey = .hostUnsupported
                phase = .unsupportedHost
                return
            }
        }

        if duringSubmission, let operationID, let generation {
            do {
                try await outbox.recordHostResult(
                    scope: requestedScope,
                    operationID: operationID,
                    result: .responseLost,
                )
            } catch {
                recordPersistenceFailure(error)
                return
            }
            if epoch == stateEpoch,
               pendingOperationID == operationID,
               pendingGeneration == generation {
                lastErrorKey = .responseUnknown
                phase = .queryOnly
            }
        } else {
            lastErrorKey = .protocolFailure
            if pendingConfiguration == nil {
                phase = .cacheOnly
            }
        }
    }

    private func recordPersistenceFailure(_ error: any Error) {
        lastErrorKey = .intentWriteFailed
        recordDiagnostic(error, context: "settings persistence")
        phase = .unavailable(Self.message(for: .intentWriteFailed))
    }

    private func recordDiagnostic(_ error: any Error, context: String) {
        let safe = ActivityLog.scrub(String(describing: error))
        lastDiagnostic = safe
        log.add(.request, "\(context): \(safe)")
    }

    private func decodeAuthorityResponse(_ value: JSONValue?) throws -> SessionOperationReceipt {
        guard let value else {
            throw SessionOperationOutboxError.operationNotFound
        }
        return try value.decoded(as: SessionOperationReceipt.self)
    }

    private static func permissionChange(
        from previous: String?,
        to selected: String,
        explicit: SessionPermissionChange?,
    ) -> SessionPermissionChange {
        guard previous != selected else { return .unchanged }
        switch explicit {
        case .some(.knownUpgrade):
            return .knownUpgrade
        case .some(.knownDowngrade):
            return .knownDowngrade
        case .some(.pendingVerification):
            return .pendingVerification
        case .some(.unchanged), .none:
            return .pendingVerification
        }
    }

    private static func action(
        _ action: SessionPermissionResolutionAction,
        matches observed: SessionObservedSettings,
    ) -> Bool {
        switch action {
        case .acceptObserved(let supplied):
            supplied == observed
        case .keepLocalAtObservedRevision(let revision):
            revision == observed.revision
        case .cancel:
            true
        }
    }

    static func applyPayload(
        operationID: SessionOperationID,
        scope: RemoteSessionScope,
        expectedRevision: String,
        configuration: SessionTurnConfiguration,
    ) throws -> JSONValue {
        let model: JSONValue
        if let selection = configuration.model {
            model = .object([
                "provider": .string(selection.provider),
                "model": .string(selection.model),
                "reasoningEffort": selection.reasoningEffort.map(JSONValue.string) ?? .null,
            ])
        } else {
            model = .null
        }
        return .object([
            "operationId": .string(operationID.rawValue),
            "sessionId": .string(scope.sessionId),
            "expectedRevision": .string(expectedRevision),
            "configuration": .object([
                "model": model,
                "permissionPreset": configuration.permissionPreset.map(JSONValue.string) ?? .null,
            ]),
        ])
    }

    static func operationStatusPayload(
        operationID: SessionOperationID,
        sessionId: String?,
        engineId: String?,
    ) -> JSONValue? {
        var fields: [String: JSONValue] = [
            "operationId": .string(operationID.rawValue),
        ]
        if let sessionId {
            fields["sessionId"] = .string(sessionId)
        } else {
            guard let engineId, !engineId.isEmpty else { return nil }
            fields["engineId"] = .string(engineId)
        }
        return .object(fields)
    }

    private func expectedRevision(
        from kind: SessionQueuedOperationKind,
    ) -> String? {
        switch kind {
        case .updateSettings(_, let expectedRevision):
            expectedRevision
        case .sendMessage(_, _, let expectedRevision, _, _, _):
            expectedRevision
        case .createSession, .stopRun:
            nil
        }
    }

    private static func message(for key: SessionSettingsErrorKey) -> String {
        switch key {
        case .cacheUnreadable:
            String(localized: "The saved session settings could not be read.")
        case .intentWriteFailed:
            String(localized: "The session setting could not be saved on this phone.")
        case .revisionMissing:
            String(localized: "The computer has not provided a settings revision.")
        case .hostUnsupported:
            String(localized: "Update AGI Mizar on the computer to use session settings.")
        case .protocolFailure:
            String(localized: "The computer could not apply the session setting.")
        case .responseUnknown:
            String(localized: "Waiting for the computer to confirm the session setting.")
        }
    }
}
