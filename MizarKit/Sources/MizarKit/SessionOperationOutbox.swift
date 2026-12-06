//
//  SessionOperationOutbox.swift
//  MizarKit
//
//  Durable user intent for session creation, settings and messages.
//
//  The host remains authoritative for whether an operation was accepted,
//  executed or rejected. This journal is authoritative for what the operator
//  asked the app to do and has not finished doing. Every mutation is written
//  atomically before a transport may submit the returned operation.
//

import Foundation

/// The stable identity of one queued operation.
public struct SessionOperationID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public static func make() -> Self {
        Self(UUID().uuidString.lowercased())
    }
}

/// The local identity of a compose slot.
///
/// A draft has its own stable identity until the host assigns a session id.
public struct SessionDraftID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public static func make() -> Self {
        Self(UUID().uuidString.lowercased())
    }
}

/// The settings frozen for one operation or turn.
///
/// `ModelSelection` already contains provider, model and reasoning effort, so
/// the model and thinking-intensity choice cannot drift apart in the journal.
public struct SessionTurnConfiguration: Codable, Hashable, Sendable {
    /// `nil` means the host default applies or the agent has no model picker.
    public let model: ModelSelection?
    public let permissionPreset: String?

    public init(model: ModelSelection? = nil, permissionPreset: String? = nil) {
        self.model = model
        self.permissionPreset = permissionPreset
    }
}

/// Upload state for one app-owned attachment reference.
public enum SessionAttachmentUploadState: Codable, Hashable, Sendable {
    case pending
    case uploading
    case uploaded(attachmentId: String, byteSize: Int)
    case failed(code: String)
}

/// One attachment whose bytes remain owned by the app until the host verifies
/// an upload.
public struct SessionQueuedAttachment: Codable, Hashable, Sendable {
    public let id: String
    public let localReference: String
    public let kind: AttachmentKind
    public let name: String
    public let mediaType: String
    public let upload: SessionAttachmentUploadState

    public init(
        id: String,
        localReference: String,
        kind: AttachmentKind,
        name: String,
        mediaType: String,
        upload: SessionAttachmentUploadState = .pending,
    ) {
        self.id = id
        self.localReference = localReference
        self.kind = kind
        self.name = name
        self.mediaType = mediaType
        self.upload = upload
    }
}

/// How the app classified a permission change.
///
/// The outbox never ranks permission names. A caller that has host capability
/// information says whether the change is a known upgrade, a known downgrade,
/// or still needs verification after reconnecting.
public enum SessionPermissionChange: Codable, Hashable, Sendable {
    case unchanged
    case knownUpgrade
    case knownDowngrade
    case pendingVerification
}

/// The latest locally visible selection for one session.
public struct SessionSettingIntent: Codable, Hashable, Sendable {
    public let scope: RemoteSessionScope
    public let generation: Int
    public let configuration: SessionTurnConfiguration
    public let permissionChange: SessionPermissionChange
    public let settingOperationID: SessionOperationID
    public let boundMessageIDs: [SessionOperationID]
    public let createdAt: Date
    public let updatedAt: Date
}

/// A locally created compose slot.
public struct SessionDraft: Codable, Hashable, Sendable {
    public let id: SessionDraftID
    public let scope: RemoteSessionScope
    public let text: String
    public let workspacePath: String?
    public let createOperationID: SessionOperationID?
    public let createdAt: Date
    public let updatedAt: Date
}

/// What a queued operation asks the host to do.
public enum SessionQueuedOperationKind: Codable, Hashable, Sendable {
    case createSession
    case updateSettings(
        configuration: SessionTurnConfiguration,
        expectedRevision: String?,
    )
    case sendMessage(
        text: String,
        snapshot: SessionTurnConfiguration,
        expectedRevision: String?,
        expectedTurnConfig: SessionTurnConfiguration,
        attachments: [SessionQueuedAttachment],
        mode: PromptMode,
    )
    case stopRun(runId: String)
}

/// A conflict that a person or a later authoritative read must resolve.
public struct SessionOperationConflict: Codable, Hashable, Sendable {
    public let reason: String
    public let expectedRevision: String?
    public let observedRevision: String?
    public let expectedConfiguration: SessionTurnConfiguration?
    public let observedConfiguration: SessionTurnConfiguration?

    public init(
        reason: String,
        expectedRevision: String? = nil,
        observedRevision: String? = nil,
        expectedConfiguration: SessionTurnConfiguration? = nil,
        observedConfiguration: SessionTurnConfiguration? = nil,
    ) {
        self.reason = reason
        self.expectedRevision = expectedRevision
        self.observedRevision = observedRevision
        self.expectedConfiguration = expectedConfiguration
        self.observedConfiguration = observedConfiguration
    }
}

/// Why an unsubmitted operation is waiting.
public enum SessionOperationPauseReason: Codable, Hashable, Sendable {
    case permissionDowngraded(expected: String?, current: String?)
    case permissionVerificationRequired
    case dependencyCanceled(SessionOperationID)
    case dependencyBlocked(SessionOperationID)
}

/// The explicit acknowledgement needed before sending.
public enum SessionConfirmationReason: Codable, Hashable, Sendable {
    case unsubmittedLongerThan24Hours
}

/// The durable state of one operation.
public enum SessionOperationState: Codable, Hashable, Sendable {
    case localIntent
    case ready
    /// The journal has recorded that a request may leave, so no blind resend is
    /// allowed while this state is present.
    case submitting
    /// The request may have reached the host, but its response was lost.
    case awaitingQuery
    case accepted
    case executing
    case completed
    case rejected(reason: String)
    case conflict(SessionOperationConflict)
    case awaitingConfirmation(SessionConfirmationReason)
    case paused(SessionOperationPauseReason)
    case canceled

    public var isUnsubmitted: Bool {
        switch self {
        case .localIntent, .ready, .awaitingConfirmation, .paused:
            true
        case .submitting, .awaitingQuery, .accepted, .executing, .completed,
             .rejected, .conflict, .canceled:
            false
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .completed, .canceled:
            true
        case .localIntent, .ready, .submitting, .awaitingQuery, .accepted,
             .executing, .rejected, .conflict, .awaitingConfirmation, .paused:
            false
        }
    }
}

/// One operation in the durable journal.
public struct SessionQueuedOperation: Codable, Hashable, Sendable {
    public let id: SessionOperationID
    public let scope: RemoteSessionScope
    public let kind: SessionQueuedOperationKind
    public let dependsOn: [SessionOperationID]
    public let createdAt: Date
    public let updatedAt: Date
    public let submissionCount: Int
    public let state: SessionOperationState
    public let confirmedAt: Date?

    public init(
        id: SessionOperationID,
        scope: RemoteSessionScope,
        kind: SessionQueuedOperationKind,
        dependsOn: [SessionOperationID],
        createdAt: Date,
        updatedAt: Date,
        submissionCount: Int,
        state: SessionOperationState,
        confirmedAt: Date? = nil,
    ) {
        self.id = id
        self.scope = scope
        self.kind = kind
        self.dependsOn = dependsOn
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.submissionCount = submissionCount
        self.state = state
        self.confirmedAt = confirmedAt
    }
}

/// A message that was atomically placed in the journal.
public struct SessionQueuedMessage: Codable, Hashable, Sendable {
    public let operationID: SessionOperationID
    public let draftID: SessionDraftID
    public let scope: RemoteSessionScope
    public let snapshot: SessionTurnConfiguration
    public let dependsOn: [SessionOperationID]
    public let attachments: [SessionQueuedAttachment]
    public let mode: PromptMode
}

/// The authoritative settings observed during a reconnect check.
public struct SessionObservedSettings: Codable, Hashable, Sendable {
    public let configuration: SessionTurnConfiguration
    public let revision: String
    public let permissionGeneration: String?

    public init(
        configuration: SessionTurnConfiguration,
        revision: String,
        permissionGeneration: String? = nil,
    ) {
        self.configuration = configuration
        self.revision = revision
        self.permissionGeneration = permissionGeneration
    }
}

/// A decision made after showing the current authoritative settings.
public enum SessionPermissionVerification: Codable, Hashable, Sendable {
    /// A person accepted the observed group as the settings for pending work.
    case confirmedAtObserved(SessionObservedSettings)
    case conflict(SessionOperationConflict)
}

public enum SessionPermissionResolutionAction: Hashable, Sendable {
    case acceptObserved(SessionObservedSettings)
    case keepLocalAtObservedRevision(String)
    case cancel
}

/// Host evidence for one operation.
///
/// A timeout is not a rejection. It is `.responseLost`, which moves the
/// operation to query-only and forbids submitting it again with a new identity.
public enum SessionHostResult: Codable, Hashable, Sendable {
    case accepted
    case executing
    case completed
    case rejected(reason: String)
    case responseLost
    case conflict(SessionOperationConflict)
}

/// Journal and state errors that callers must handle.
public enum SessionOperationOutboxError: Error, Equatable, Sendable {
    case notRestored
    case corruptJournal
    case persistenceFailed
    case duplicateIdentity
    case draftNotFound
    case operationNotFound
    case intentNotFound
    case invalidScope
    case scopeMismatch
    case agentMismatch
    case targetScopeOccupied
    case emptyMessage
    case revisionMissing
    case settingsDependencyConflict
    case attachmentsNotUploaded
    case attachmentNotFound
    case operationNotReady
    case dependencyNotComplete(SessionOperationID)
    case dependencyFailed(SessionOperationID)
    case responsePending
    case confirmationRequired
    case cannotCancelSubmitted
    case terminalOperation
    case invalidPermissionVerification
}

/// Internal storage seam used to prove write failure cannot advance memory.
protocol SessionOutboxStorage: Sendable {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

struct FileSessionOutboxStorage: SessionOutboxStorage {
    let fileURL: URL

    func load() throws -> Data? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return try Data(contentsOf: fileURL)
    }

    func save(_ data: Data) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
        )
        // The prior complete journal remains in place if this write fails.
        try data.write(to: fileURL, options: .atomic)
    }
}

private struct SessionOutboxJournal: Codable, Equatable {
    var schemaVersion: Int
    var drafts: [SessionDraft]
    var intents: [SessionSettingIntent]
    var operations: [SessionQueuedOperation]

    init(
        schemaVersion: Int = 1,
        drafts: [SessionDraft] = [],
        intents: [SessionSettingIntent] = [],
        operations: [SessionQueuedOperation] = [],
    ) {
        self.schemaVersion = schemaVersion
        self.drafts = drafts
        self.intents = intents
        self.operations = operations
    }
}

/// The single writer for session operations in one journal.
///
/// Call ``restore()`` once at launch. Mutations fail until a valid journal has
/// been restored, so a corrupt file cannot be replaced by an empty queue.
public actor SessionOperationOutbox {
    /// The explicit acknowledgement threshold from the product design.
    public static let staleUnsubmittedInterval: TimeInterval = 24 * 60 * 60

    private let storage: any SessionOutboxStorage
    private let clock: @Sendable () -> Date
    private var journal = SessionOutboxJournal()
    private var restored = false

    /// Create a file-backed journal.
    ///
    /// - Parameter fileURL: The journal location. The default is under
    ///   Application Support.
    public init(fileURL: URL? = nil) {
        let url: URL
        if let fileURL {
            url = fileURL
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
            ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
            url = base
                .appendingPathComponent("MizarSessionOutbox", isDirectory: true)
                .appendingPathComponent("journal.json")
        }
        self.storage = FileSessionOutboxStorage(fileURL: url)
        self.clock = Date.init
    }

    init(
        storage: any SessionOutboxStorage,
        now: @escaping @Sendable () -> Date = Date.init,
    ) {
        self.storage = storage
        self.clock = now
    }

    /// Load the journal exactly once.
    ///
    /// A corrupt journal leaves the actor unrestored. Callers cannot continue
    /// with an imaginary empty queue.
    public func restore() throws {
        guard !restored else { return }
        guard let data = try storage.load() else {
            journal = SessionOutboxJournal()
            restored = true
            return
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded: SessionOutboxJournal
        do {
            decoded = try decoder.decode(SessionOutboxJournal.self, from: data)
        } catch {
            throw SessionOperationOutboxError.corruptJournal
        }

        guard decoded.schemaVersion == 1,
              Self.isValid(decoded) else {
            throw SessionOperationOutboxError.corruptJournal
        }
        journal = decoded
        restored = true
    }

    /// The latest locally visible selection for a scope.
    public func latestIntent(
        for scope: RemoteSessionScope,
    ) throws -> SessionSettingIntent? {
        try requireRestored()
        return journal.intents
            .filter { $0.scope == scope }
            .max { $0.generation < $1.generation }
    }

    /// The editable draft for a scope.
    public func draft(
        for scope: RemoteSessionScope,
    ) throws -> SessionDraft? {
        try requireRestored()
        return journal.drafts
            .filter { $0.scope == scope }
            .max { $0.updatedAt < $1.updatedAt }
    }

    /// Every draft in the journal, oldest first.
    public func drafts() throws -> [SessionDraft] {
        try requireRestored()
        return journal.drafts.sorted { $0.createdAt < $1.createdAt }
    }

    /// Every operation for a scope, oldest first.
    public func operations(
        for scope: RemoteSessionScope,
    ) throws -> [SessionQueuedOperation] {
        try requireRestored()
        return journal.operations
            .filter { $0.scope == scope }
            .sorted(by: Self.operationPrecedes)
    }

    /// Create a new-session compose slot and its pending operation chain.
    ///
    /// The returned draft scope uses `draft-<id>` as its session id. All later
    /// state stays under that stable scope until ``bindDraft(_:to:)`` succeeds.
    public func beginDraft(
        agent: RemoteAgentScope,
        text: String,
        configuration: SessionTurnConfiguration,
        expectedRevision: String? = nil,
        workspacePath: String? = nil,
    ) throws -> SessionDraft {
        try requireRestored()
        let now = clock()
        let draftID = SessionDraftID.make()
        let draftScope = RemoteSessionScope(
            agent: agent,
            sessionId: "draft-\(draftID.rawValue)",
        )
        let createID = SessionOperationID.make()
        let settingsID = SessionOperationID.make()

        let draft = SessionDraft(
            id: draftID,
            scope: draftScope,
            text: text,
            workspacePath: workspacePath,
            createOperationID: createID,
            createdAt: now,
            updatedAt: now,
        )
        let create = SessionQueuedOperation(
            id: createID,
            scope: draftScope,
            kind: .createSession,
            dependsOn: [],
            createdAt: now,
            updatedAt: now,
            submissionCount: 0,
            state: .ready,
        )
        let intent = SessionSettingIntent(
            scope: draftScope,
            generation: 1,
            configuration: configuration,
            permissionChange: .unchanged,
            settingOperationID: settingsID,
            boundMessageIDs: [],
            createdAt: now,
            updatedAt: now,
        )
        let settings = SessionQueuedOperation(
            id: settingsID,
            scope: draftScope,
            kind: .updateSettings(
                configuration: configuration,
                expectedRevision: expectedRevision,
            ),
            dependsOn: [createID],
            createdAt: now,
            updatedAt: now,
            submissionCount: 0,
            state: .ready,
        )

        try mutate { next in
            next.drafts.append(draft)
            next.operations.append(create)
            next.intents.append(intent)
            next.operations.append(settings)
        }
        return draft
    }

    /// Atomically replace a draft-only scope with the host-assigned scope.
    ///
    /// Every draft, intent and operation is rewritten in one journal commit.
    /// The operation ids and draft id do not change.
    public func bindDraft(
        _ draftID: SessionDraftID,
        to targetScope: RemoteSessionScope,
    ) throws -> SessionDraft {
        try requireRestored()
        guard targetScope.sessionId.isEmpty == false else {
            throw SessionOperationOutboxError.scopeMismatch
        }
        guard let draftIndex = journal.drafts.firstIndex(where: { $0.id == draftID }) else {
            throw SessionOperationOutboxError.draftNotFound
        }
        let draft = journal.drafts[draftIndex]
        if draft.scope == targetScope {
            return draft
        }
        guard draft.scope.agent == targetScope.agent else {
            throw SessionOperationOutboxError.agentMismatch
        }

        let occupied = journal.drafts.contains { $0.scope == targetScope }
            || journal.intents.contains { $0.scope == targetScope }
            || journal.operations.contains { $0.scope == targetScope }
        guard !occupied else {
            throw SessionOperationOutboxError.targetScopeOccupied
        }

        let oldScope = draft.scope
        let now = clock()
        return try mutate { next in
            for index in next.drafts.indices where next.drafts[index].scope == oldScope {
                let old = next.drafts[index]
                next.drafts[index] = SessionDraft(
                    id: old.id,
                    scope: targetScope,
                    text: old.text,
                    workspacePath: old.workspacePath,
                    createOperationID: old.createOperationID,
                    createdAt: old.createdAt,
                    updatedAt: now,
                )
            }
            for index in next.intents.indices where next.intents[index].scope == oldScope {
                let old = next.intents[index]
                next.intents[index] = SessionSettingIntent(
                    scope: targetScope,
                    generation: old.generation,
                    configuration: old.configuration,
                    permissionChange: old.permissionChange,
                    settingOperationID: old.settingOperationID,
                    boundMessageIDs: old.boundMessageIDs,
                    createdAt: old.createdAt,
                    updatedAt: now,
                )
            }
            for index in next.operations.indices where next.operations[index].scope == oldScope {
                let old = next.operations[index]
                next.operations[index] = SessionQueuedOperation(
                    id: old.id,
                    scope: targetScope,
                    kind: old.kind,
                    dependsOn: old.dependsOn,
                    createdAt: old.createdAt,
                    updatedAt: now,
                    submissionCount: old.submissionCount,
                    state: old.state,
                )
            }
            return next.drafts.first { $0.id == draftID }!
        }
    }

    /// Record a locally visible model, thinking and permission choice.
    ///
    /// Before any message binds the intent, a later unsent choice replaces the
    /// same settings operation. After a message binds it, the next choice starts
    /// a new generation and operation.
    @discardableResult
    public func recordSelection(
        scope: RemoteSessionScope,
        configuration: SessionTurnConfiguration,
        permissionChange: SessionPermissionChange = .unchanged,
        expectedRevision: String? = nil,
    ) throws -> SessionSettingIntent {
        try requireRestored()
        try requireValidScope(scope)

        let now = clock()
        let previous = try latestIntent(in: journal, for: scope)
        var reuseOperation: SessionQueuedOperation?
        if let previous,
           previous.boundMessageIDs.isEmpty,
           let index = journal.operations.firstIndex(where: {
               $0.id == previous.settingOperationID
           }),
           journal.operations[index].state.isUnsubmitted {
            reuseOperation = journal.operations[index]
        }

        let generation = (previous?.generation ?? 0) + 1
        let operationID = reuseOperation?.id ?? SessionOperationID.make()
        let dependencies = draftDependencies(
            in: journal.operations,
            scope: scope,
            excluding: operationID,
        )
        let state: SessionOperationState
        switch permissionChange {
        case .pendingVerification:
            state = .paused(.permissionVerificationRequired)
        case .unchanged, .knownUpgrade, .knownDowngrade:
            state = .ready
        }

        return try mutate { next in
            let operation = SessionQueuedOperation(
                id: operationID,
                scope: scope,
                kind: .updateSettings(
                    configuration: configuration,
                    expectedRevision: expectedRevision,
                ),
                dependsOn: dependencies,
                createdAt: reuseOperation?.createdAt ?? now,
                updatedAt: now,
                submissionCount: reuseOperation?.submissionCount ?? 0,
                state: state,
            )
            Self.upsert(operation, in: &next.operations)

            if permissionChange == .knownDowngrade {
                Self.pauseOlderMessagesForDowngrade(
                    in: &next.operations,
                    scope: scope,
                    configuration: configuration,
                    now: now,
                )
            }

            let intent = SessionSettingIntent(
                scope: scope,
                generation: generation,
                configuration: configuration,
                permissionChange: permissionChange,
                settingOperationID: operationID,
                boundMessageIDs: reuseOperation == nil
                    ? []
                    : (previous?.boundMessageIDs ?? []),
                createdAt: previous?.createdAt ?? now,
                updatedAt: now,
            )
            next.intents.append(intent)
            return intent
        }
    }

    /// Persist a message and bind it to the current settings generation.
    ///
    /// The model and thinking pair, permission, expected revision and expected
    /// host configuration are frozen together. The returned operation has not
    /// been submitted.
    public func queueMessage(
        scope: RemoteSessionScope,
        text: String,
        expectedRevision: String,
        expectedTurnConfig: SessionTurnConfiguration,
        attachments: [SessionQueuedAttachment] = [],
        mode: PromptMode = .queue,
    ) throws -> SessionQueuedMessage {
        try requireRestored()
        try requireValidScope(scope)
        guard text.isEmpty == false || attachments.isEmpty == false else {
            throw SessionOperationOutboxError.emptyMessage
        }
        guard expectedRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw SessionOperationOutboxError.revisionMissing
        }
        let intent = try latestIntent(in: journal, for: scope)
        let snapshot = intent?.configuration ?? expectedTurnConfig
        var settingDependency: SessionOperationID?
        if let intent {
            guard journal.operations.contains(where: {
                $0.id == intent.settingOperationID
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            settingDependency = intent.settingOperationID
        }

        let operationID = SessionOperationID.make()
        let now = clock()
        var dependencies = settingDependency.map { [$0] } ?? []
        dependencies.append(contentsOf: draftDependencies(
            in: journal.operations,
            scope: scope,
            excluding: operationID,
        ))
        dependencies = Self.unique(dependencies)

        for dependencyID in dependencies {
            guard let dependency = journal.operations.first(where: {
                $0.id == dependencyID
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            if case .canceled = dependency.state {
                throw SessionOperationOutboxError.dependencyFailed(dependencyID)
            }
            if case .rejected = dependency.state {
                throw SessionOperationOutboxError.dependencyFailed(dependencyID)
            }
            if case .conflict = dependency.state {
                throw SessionOperationOutboxError.dependencyFailed(dependencyID)
            }
        }

        let existingDraft = journal.drafts
            .filter { $0.scope == scope }
            .max { $0.updatedAt < $1.updatedAt }
        let draftID = existingDraft?.id ?? SessionDraftID.make()
        let draft = SessionDraft(
            id: draftID,
            scope: scope,
            text: text,
            workspacePath: existingDraft?.workspacePath,
            createOperationID: existingDraft?.createOperationID
                ?? journal.operations.first(where: {
                    $0.scope == scope && Self.isCreate($0.kind)
                })?.id,
            createdAt: existingDraft?.createdAt ?? now,
            updatedAt: now,
        )
        let operation = SessionQueuedOperation(
            id: operationID,
            scope: scope,
            kind: .sendMessage(
                text: text,
                snapshot: snapshot,
                expectedRevision: expectedRevision,
                expectedTurnConfig: expectedTurnConfig,
                attachments: attachments,
                mode: mode,
            ),
            dependsOn: dependencies,
            createdAt: now,
            updatedAt: now,
            submissionCount: 0,
            state: .ready,
        )

        return try mutate { next in
            Self.upsert(draft, in: &next.drafts)
            next.operations.append(operation)
            if let intent {
                guard let intentIndex = next.intents.lastIndex(where: {
                    $0.scope == scope && $0.generation == intent.generation
                }) else {
                    throw SessionOperationOutboxError.intentNotFound
                }
                let old = next.intents[intentIndex]
                next.intents[intentIndex] = SessionSettingIntent(
                    scope: old.scope,
                    generation: old.generation,
                    configuration: old.configuration,
                    permissionChange: old.permissionChange,
                    settingOperationID: old.settingOperationID,
                    boundMessageIDs: old.boundMessageIDs + [operationID],
                    createdAt: old.createdAt,
                    updatedAt: now,
                )
            }
            return SessionQueuedMessage(
                operationID: operationID,
                draftID: draftID,
                scope: scope,
                snapshot: snapshot,
                dependsOn: dependencies,
                attachments: attachments,
                mode: mode,
            )
        }
    }

    /// Persist `submitting` and return the operation a transport may send.
    ///
    /// A caller must not transmit if this method throws. Dependencies that have
    /// not completed, stale unsubmitted work and operations whose response is
    /// unknown all remain local.
    public func prepareSubmission(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        let now = suppliedNow ?? clock()
        guard let index = try operationIndex(in: journal, id: operationID, scope: scope) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        let operation = journal.operations[index]
        if scope.sessionId.hasPrefix("draft-"),
           Self.isCreate(operation.kind) == false {
            throw SessionOperationOutboxError.operationNotReady
        }

        switch operation.state {
        case .submitting, .awaitingQuery, .accepted, .executing:
            throw SessionOperationOutboxError.responsePending
        case .completed, .canceled:
            throw SessionOperationOutboxError.terminalOperation
        case .rejected, .conflict, .paused:
            throw SessionOperationOutboxError.operationNotReady
        case .awaitingConfirmation:
            throw SessionOperationOutboxError.confirmationRequired
        case .localIntent, .ready:
            break
        }

        if Self.isMessage(operation.kind),
           operation.confirmedAt == nil,
           now.timeIntervalSince(operation.createdAt) >= Self.staleUnsubmittedInterval {
            try mutate { next in
                guard let current = next.operations.firstIndex(where: {
                    $0.id == operationID
                }) else {
                    throw SessionOperationOutboxError.operationNotFound
                }
                let old = next.operations[current]
                next.operations[current] = SessionQueuedOperation(
                    id: old.id,
                    scope: old.scope,
                    kind: old.kind,
                    dependsOn: old.dependsOn,
                    createdAt: old.createdAt,
                    updatedAt: now,
                    submissionCount: old.submissionCount,
                    state: .awaitingConfirmation(.unsubmittedLongerThan24Hours),
                )
            }
            throw SessionOperationOutboxError.confirmationRequired
        }

        var resolvedKind = operation.kind
        if case .sendMessage(
            let text,
            let snapshot,
            let queuedRevision,
            _,
            let attachments,
            let mode,
        ) = operation.kind {
            guard attachments.allSatisfy({
                if case .uploaded = $0.upload { return true }
                return false
            }) else {
                throw SessionOperationOutboxError.attachmentsNotUploaded
            }

            var effectiveRevision = queuedRevision
            var effectiveSnapshot = snapshot
            let settingDependencies = operation.dependsOn.compactMap { dependencyID in
                journal.operations.first { $0.id == dependencyID }
            }.compactMap { dependency -> (SessionTurnConfiguration, String?)? in
                guard case .completed = dependency.state,
                      case .updateSettings(let configuration, let revision) = dependency.kind else {
                    return nil
                }
                return (configuration, revision)
            }
            if settingDependencies.isEmpty == false {
                for (configuration, revision) in settingDependencies {
                    guard Self.configuration(configuration, satisfies: snapshot) else {
                        let conflict = SessionOperationConflict(
                            reason: "SETTINGS_DEPENDENCY_CHANGED",
                            expectedRevision: effectiveRevision,
                            observedRevision: revision,
                            expectedConfiguration: snapshot,
                            observedConfiguration: configuration,
                        )
                        try mutate { next in
                            guard let current = next.operations.firstIndex(where: {
                                $0.id == operationID
                            }) else {
                                throw SessionOperationOutboxError.operationNotFound
                            }
                            let old = next.operations[current]
                            next.operations[current] = SessionQueuedOperation(
                                id: old.id,
                                scope: old.scope,
                                kind: old.kind,
                                dependsOn: old.dependsOn,
                                createdAt: old.createdAt,
                                updatedAt: now,
                                submissionCount: old.submissionCount,
                                state: .conflict(conflict),
                            )
                        }
                        throw SessionOperationOutboxError.settingsDependencyConflict
                    }
                    effectiveRevision = revision
                    effectiveSnapshot = configuration
                }
            }
            guard let effectiveRevision,
                  effectiveRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw SessionOperationOutboxError.revisionMissing
            }
            resolvedKind = .sendMessage(
                text: text,
                snapshot: effectiveSnapshot,
                expectedRevision: effectiveRevision,
                expectedTurnConfig: effectiveSnapshot,
                attachments: attachments,
                mode: mode,
            )
        }

        for dependencyID in operation.dependsOn {
            guard let dependency = journal.operations.first(where: {
                $0.id == dependencyID
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            if case .completed = dependency.state {
                continue
            }
            switch dependency.state {
            case .canceled, .rejected, .conflict:
                throw SessionOperationOutboxError.dependencyFailed(dependencyID)
            default:
                throw SessionOperationOutboxError.dependencyNotComplete(dependencyID)
            }
        }

        return try mutate { next in
            guard let current = next.operations.firstIndex(where: {
                $0.id == operationID && $0.scope == scope
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            let old = next.operations[current]
            let updated = SessionQueuedOperation(
                id: old.id,
                scope: old.scope,
                kind: resolvedKind,
                dependsOn: old.dependsOn,
                createdAt: old.createdAt,
                updatedAt: now,
                submissionCount: old.submissionCount + 1,
                state: .submitting,
            )
            next.operations[current] = updated
            return updated
        }
    }

    /// Explicitly acknowledge work that crossed the 24-hour threshold.
    @discardableResult
    public func confirmUnsubmitted(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        let now = suppliedNow ?? clock()
        guard let index = try operationIndex(in: journal, id: operationID, scope: scope) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        guard case .awaitingConfirmation(.unsubmittedLongerThan24Hours)
                = journal.operations[index].state else {
            throw SessionOperationOutboxError.operationNotReady
        }
        return try updateOperation(
            at: operationID,
            scope: scope,
            now: now,
        ) { old in
            SessionQueuedOperation(
                id: old.id,
                scope: old.scope,
                kind: old.kind,
                dependsOn: old.dependsOn,
                createdAt: old.createdAt,
                updatedAt: now,
                submissionCount: old.submissionCount,
                state: .ready,
                confirmedAt: now,
            )
        }
    }

    /// Record explicit host evidence for an operation.
    public func recordHostResult(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        result: SessionHostResult,
        now suppliedNow: Date? = nil,
    ) throws {
        try requireRestored()
        try requireValidScope(scope)
        let now = suppliedNow ?? clock()
        guard let index = try operationIndex(in: journal, id: operationID, scope: scope) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        let operation = journal.operations[index]

        let nextState: SessionOperationState
        switch result {
        case .accepted:
            guard Self.canAccept(operation.state) else {
                throw transitionError(for: operation.state)
            }
            nextState = .accepted
        case .executing:
            guard Self.canExecute(operation.state) else {
                throw transitionError(for: operation.state)
            }
            nextState = .executing
        case .completed:
            guard Self.canComplete(operation.state) else {
                throw transitionError(for: operation.state)
            }
            nextState = .completed
        case .rejected(let reason):
            guard Self.canReceiveHostFailure(operation.state) else {
                throw transitionError(for: operation.state)
            }
            nextState = .rejected(reason: reason)
        case .responseLost:
            guard Self.canLoseResponse(operation.state) else {
                throw transitionError(for: operation.state)
            }
            nextState = .awaitingQuery
        case .conflict(let conflict):
            guard Self.canReceiveHostFailure(operation.state) else {
                throw transitionError(for: operation.state)
            }
            nextState = .conflict(conflict)
        }

        _ = try mutate { next in
            guard let current = next.operations.firstIndex(where: {
                $0.id == operationID && $0.scope == scope
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            let old = next.operations[current]
            next.operations[current] = SessionQueuedOperation(
                id: old.id,
                scope: old.scope,
                kind: old.kind,
                dependsOn: old.dependsOn,
                createdAt: old.createdAt,
                updatedAt: now,
                submissionCount: old.submissionCount,
                state: nextState,
            )

            if case .conflict(let conflict) = nextState,
               case .updateSettings = old.kind,
               let intent = next.intents.last(where: {
                   $0.scope == scope && $0.settingOperationID == operationID
               }) {
                Self.cascadeConflict(
                    conflict,
                    from: intent,
                    in: &next.operations,
                    now: now,
                )
            }
        }
    }

    /// Atomically record the settings configuration and opaque revision that a
    /// completed authority operation confirmed.
    @discardableResult
    public func recordSettingsCompletion(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        configuration: SessionTurnConfiguration,
        revision: String,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        guard revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw SessionOperationOutboxError.revisionMissing
        }
        let now = suppliedNow ?? clock()
        guard let index = try operationIndex(
            in: journal,
            id: operationID,
            scope: scope,
        ) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        let operation = journal.operations[index]
        guard case .updateSettings = operation.kind else {
            throw SessionOperationOutboxError.operationNotReady
        }
        switch operation.state {
        case .canceled, .rejected, .conflict:
            throw SessionOperationOutboxError.terminalOperation
        case .localIntent, .ready, .awaitingConfirmation, .paused:
            throw SessionOperationOutboxError.operationNotReady
        case .submitting, .awaitingQuery, .accepted, .executing, .completed:
            break
        }

        return try updateOperation(
            at: operationID,
            scope: scope,
            now: now,
        ) { old in
            SessionQueuedOperation(
                id: old.id,
                scope: old.scope,
                kind: .updateSettings(
                    configuration: configuration,
                    expectedRevision: revision,
                ),
                dependsOn: old.dependsOn,
                createdAt: old.createdAt,
                updatedAt: now,
                submissionCount: old.submissionCount,
                state: .completed,
            )
        }
    }

    /// Mark one app-owned attachment as currently uploading.
    @discardableResult
    public func markAttachmentUploading(
        scope: RemoteSessionScope,
        messageID: SessionOperationID,
        attachmentID: String,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try updateQueuedAttachment(
            scope: scope,
            messageID: messageID,
            attachmentID: attachmentID,
            now: suppliedNow ?? clock(),
            state: .uploading,
        )
    }

    /// Persist the host's verified upload reference before dispatch is allowed.
    @discardableResult
    public func recordAttachmentUploaded(
        scope: RemoteSessionScope,
        messageID: SessionOperationID,
        attachmentID: String,
        ref: AttachmentRef,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        guard let attachment = journal.operations.first(where: {
            $0.id == messageID && $0.scope == scope
        }).flatMap({ operation -> SessionQueuedAttachment? in
            guard case .sendMessage(_, _, _, _, let attachments, _) = operation.kind else {
                return nil
            }
            return attachments.first { $0.id == attachmentID }
        }), attachment.kind == ref.kind else {
            throw SessionOperationOutboxError.attachmentNotFound
        }
        return try updateQueuedAttachment(
            scope: scope,
            messageID: messageID,
            attachmentID: attachmentID,
            now: suppliedNow ?? clock(),
            state: .uploaded(
                attachmentId: ref.attachmentId,
                byteSize: ref.byteSize,
            ),
        )
    }

    /// Persist an upload failure while keeping the local attachment reference.
    @discardableResult
    public func recordAttachmentUploadFailure(
        scope: RemoteSessionScope,
        messageID: SessionOperationID,
        attachmentID: String,
        code: String,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try updateQueuedAttachment(
            scope: scope,
            messageID: messageID,
            attachmentID: attachmentID,
            now: suppliedNow ?? clock(),
            state: .failed(code: code),
        )
    }

    /// Resolve a permission choice that was waiting for an online check.
    ///
    /// The observed group is accepted only through this explicit call. A
    /// conflict preserves both sides for the next interface decision.
    public func resolvePermissionVerification(
        scope: RemoteSessionScope,
        generation: Int,
        verification: SessionPermissionVerification,
        now suppliedNow: Date? = nil,
    ) throws {
        try requireRestored()
        try requireValidScope(scope)
        let now = suppliedNow ?? clock()
        guard let intentIndex = journal.intents.lastIndex(where: {
            $0.scope == scope && $0.generation == generation
        }) else {
            throw SessionOperationOutboxError.intentNotFound
        }
        let intent = journal.intents[intentIndex]
        guard let settingsIndex = journal.operations.firstIndex(where: {
            $0.id == intent.settingOperationID && $0.scope == scope
        }) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        let settings = journal.operations[settingsIndex]
        guard case .paused(.permissionVerificationRequired) = settings.state else {
            throw SessionOperationOutboxError.invalidPermissionVerification
        }

        switch verification {
        case .confirmedAtObserved(let observed):
            _ = try mutate { next in
                guard let currentSettings = next.operations.firstIndex(where: {
                    $0.id == settings.id
                }) else {
                    throw SessionOperationOutboxError.operationNotFound
                }
                let oldSettings = next.operations[currentSettings]
                next.operations[currentSettings] = SessionQueuedOperation(
                    id: oldSettings.id,
                    scope: oldSettings.scope,
                    kind: .updateSettings(
                        configuration: observed.configuration,
                        expectedRevision: observed.revision,
                    ),
                    dependsOn: oldSettings.dependsOn,
                    createdAt: oldSettings.createdAt,
                    updatedAt: now,
                    submissionCount: oldSettings.submissionCount,
                    state: .completed,
                )

                for index in next.operations.indices {
                    guard intent.boundMessageIDs.contains(next.operations[index].id),
                          case .sendMessage(
                              let text,
                              _,
                              _,
                              _,
                              let attachments,
                              let mode,
                          ) = next.operations[index].kind else {
                        continue
                    }
                    let old = next.operations[index]
                    next.operations[index] = SessionQueuedOperation(
                        id: old.id,
                        scope: old.scope,
                        kind: .sendMessage(
                            text: text,
                            snapshot: observed.configuration,
                            expectedRevision: observed.revision,
                            expectedTurnConfig: observed.configuration,
                            attachments: attachments,
                            mode: mode,
                        ),
                        dependsOn: old.dependsOn,
                        createdAt: old.createdAt,
                        updatedAt: now,
                        submissionCount: old.submissionCount,
                        state: .ready,
                    )
                }

                let oldIntent = next.intents[intentIndex]
                next.intents[intentIndex] = SessionSettingIntent(
                    scope: oldIntent.scope,
                    generation: oldIntent.generation,
                    configuration: observed.configuration,
                    permissionChange: .unchanged,
                    settingOperationID: oldIntent.settingOperationID,
                    boundMessageIDs: oldIntent.boundMessageIDs,
                    createdAt: oldIntent.createdAt,
                    updatedAt: now,
                )
            }
        case .conflict(let conflict):
            _ = try mutate { next in
                guard let currentSettings = next.operations.firstIndex(where: {
                    $0.id == settings.id
                }) else {
                    throw SessionOperationOutboxError.operationNotFound
                }
                let old = next.operations[currentSettings]
                next.operations[currentSettings] = SessionQueuedOperation(
                    id: old.id,
                    scope: old.scope,
                    kind: old.kind,
                    dependsOn: old.dependsOn,
                    createdAt: old.createdAt,
                    updatedAt: now,
                    submissionCount: old.submissionCount,
                    state: .conflict(conflict),
                )
                Self.cascadeConflict(
                    conflict,
                    from: intent,
                    in: &next.operations,
                    now: now,
                )
            }
        }
    }

    /// Apply a person's explicit decision to a conflicted or paused setting or
    /// message. No authority read happens here.
    @discardableResult
    public func resolvePermissionAction(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        action: SessionPermissionResolutionAction,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        if case .cancel = action {
            return try cancel(
                scope: scope,
                operationID: operationID,
                now: suppliedNow,
            )
        }

        let now = suppliedNow ?? clock()
        return try mutate { next in
            guard let index = next.operations.firstIndex(where: {
                $0.id == operationID && $0.scope == scope
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            let old = next.operations[index]
            switch old.state {
            case .conflict, .paused:
                break
            case .localIntent, .ready, .submitting, .awaitingQuery, .accepted,
                 .executing, .completed, .rejected, .awaitingConfirmation,
                 .canceled:
                throw SessionOperationOutboxError.invalidPermissionVerification
            }

            let replacement: SessionQueuedOperation
            switch old.kind {
            case .updateSettings(let localConfiguration, _):
                let configuration: SessionTurnConfiguration
                let revision: String
                switch action {
                case .acceptObserved(let observed):
                    configuration = observed.configuration
                    revision = observed.revision
                case .keepLocalAtObservedRevision(let observedRevision):
                    configuration = localConfiguration
                    revision = observedRevision
                case .cancel:
                    throw SessionOperationOutboxError.invalidPermissionVerification
                }
                guard !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SessionOperationOutboxError.revisionMissing
                }
                let adoptedState: SessionOperationState
                switch action {
                case .acceptObserved:
                    // The computer's revision is already authoritative. Completing
                    // the settings operation unlocks matching messages and does
                    // not submit those observed values back as a new write.
                    adoptedState = .completed
                case .keepLocalAtObservedRevision, .cancel:
                    adoptedState = .ready
                }
                replacement = SessionQueuedOperation(
                    id: old.id,
                    scope: old.scope,
                    kind: .updateSettings(
                        configuration: configuration,
                        expectedRevision: revision,
                    ),
                    dependsOn: old.dependsOn,
                    createdAt: old.createdAt,
                    updatedAt: now,
                    submissionCount: old.submissionCount,
                    state: adoptedState,
                )

                for messageIndex in next.operations.indices {
                    guard next.operations[messageIndex].dependsOn.contains(operationID),
                          case .sendMessage(
                              let text,
                              let snapshot,
                              _,
                              _,
                              let attachments,
                              let mode,
                          ) = next.operations[messageIndex].kind else {
                        continue
                    }
                    let message = next.operations[messageIndex]
                    let targetConfiguration: SessionTurnConfiguration
                    if case .acceptObserved(let observed) = action {
                        targetConfiguration = observed.configuration
                    } else {
                        targetConfiguration = snapshot
                    }
                    next.operations[messageIndex] = SessionQueuedOperation(
                        id: message.id,
                        scope: message.scope,
                        kind: .sendMessage(
                            text: text,
                            snapshot: targetConfiguration,
                            expectedRevision: revision,
                            expectedTurnConfig: targetConfiguration,
                            attachments: attachments,
                            mode: mode,
                        ),
                        dependsOn: message.dependsOn,
                        createdAt: message.createdAt,
                        updatedAt: now,
                        submissionCount: message.submissionCount,
                        state: .ready,
                    )
                }
                if case .acceptObserved(let observed) = action {
                    for intentIndex in next.intents.indices where
                        next.intents[intentIndex].settingOperationID == operationID {
                        let intent = next.intents[intentIndex]
                        next.intents[intentIndex] = SessionSettingIntent(
                            scope: intent.scope,
                            generation: intent.generation,
                            configuration: observed.configuration,
                            permissionChange: .unchanged,
                            settingOperationID: intent.settingOperationID,
                            boundMessageIDs: intent.boundMessageIDs,
                            createdAt: intent.createdAt,
                            updatedAt: now,
                        )
                    }
                }
            case .sendMessage(
                let text,
                let snapshot,
                _,
                _,
                let attachments,
                let mode,
            ):
                let configuration: SessionTurnConfiguration
                let revision: String
                switch action {
                case .acceptObserved(let observed):
                    configuration = observed.configuration
                    revision = observed.revision
                case .keepLocalAtObservedRevision(let observedRevision):
                    configuration = snapshot
                    revision = observedRevision
                case .cancel:
                    throw SessionOperationOutboxError.invalidPermissionVerification
                }
                guard !revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw SessionOperationOutboxError.revisionMissing
                }
                replacement = SessionQueuedOperation(
                    id: old.id,
                    scope: old.scope,
                    kind: .sendMessage(
                        text: text,
                        snapshot: configuration,
                        expectedRevision: revision,
                        expectedTurnConfig: configuration,
                        attachments: attachments,
                        mode: mode,
                    ),
                    dependsOn: old.dependsOn,
                    createdAt: old.createdAt,
                    updatedAt: now,
                    submissionCount: old.submissionCount,
                    state: .ready,
                )
            case .createSession, .stopRun:
                throw SessionOperationOutboxError.invalidPermissionVerification
            }
            next.operations[index] = replacement
            return replacement
        }
    }

    /// Mark every operation older than 24 hours as awaiting confirmation.
    ///
    /// Only operations that have not started submission are changed.
    @discardableResult
    public func recoverUnsubmitted(
        now suppliedNow: Date? = nil,
    ) throws -> [SessionOperationID] {
        try requireRestored()
        let now = suppliedNow ?? clock()
        let staleIDs = journal.operations.compactMap { operation -> SessionOperationID? in
            guard Self.isMessage(operation.kind),
                  operation.state.isUnsubmitted,
                  operation.confirmedAt == nil,
                  now.timeIntervalSince(operation.createdAt) >= Self.staleUnsubmittedInterval else {
                return nil
            }
            return operation.id
        }
        guard !staleIDs.isEmpty else { return [] }
        let stale = Set(staleIDs)

        _ = try mutate { next in
            for index in next.operations.indices where stale.contains(next.operations[index].id) {
                let old = next.operations[index]
                guard old.state.isUnsubmitted else { continue }
                next.operations[index] = SessionQueuedOperation(
                    id: old.id,
                    scope: old.scope,
                    kind: old.kind,
                    dependsOn: old.dependsOn,
                    createdAt: old.createdAt,
                    updatedAt: now,
                    submissionCount: old.submissionCount,
                    state: .awaitingConfirmation(.unsubmittedLongerThan24Hours),
                )
            }
        }
        return staleIDs
    }

    /// Cancel local work or enqueue a host stop request elsewhere.
    ///
    /// A message canceled before submission restores its exact text into the
    /// durable compose slot. Canceling a submitted operation would imply a
    /// result that has not been observed, so callers must request a stop.
    @discardableResult
    public func cancel(
        scope: RemoteSessionScope,
        operationID: SessionOperationID,
        now suppliedNow: Date? = nil,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        let now = suppliedNow ?? clock()
        guard let index = try operationIndex(in: journal, id: operationID, scope: scope) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        let operation = journal.operations[index]
        switch operation.state {
        case .submitting, .awaitingQuery, .accepted, .executing:
            throw SessionOperationOutboxError.cannotCancelSubmitted
        case .completed, .canceled:
            throw SessionOperationOutboxError.terminalOperation
        case .localIntent, .ready, .rejected, .conflict, .awaitingConfirmation, .paused:
            break
        }

        return try mutate { next in
            guard let current = next.operations.firstIndex(where: {
                $0.id == operationID && $0.scope == scope
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            let old = next.operations[current]
            next.operations[current] = SessionQueuedOperation(
                id: old.id,
                scope: old.scope,
                kind: old.kind,
                dependsOn: old.dependsOn,
                createdAt: old.createdAt,
                updatedAt: now,
                submissionCount: old.submissionCount,
                state: .canceled,
            )

            if case .sendMessage(let text, _, _, _, _, _) = old.kind {
                let existing = next.drafts
                    .filter { $0.scope == scope }
                    .max { $0.updatedAt < $1.updatedAt }
                let restored = SessionDraft(
                    id: existing?.id ?? SessionDraftID.make(),
                    scope: scope,
                    text: text,
                    workspacePath: existing?.workspacePath,
                    createOperationID: existing?.createOperationID
                        ?? next.operations.first(where: {
                            $0.scope == scope && Self.isCreate($0.kind)
                        })?.id,
                    createdAt: existing?.createdAt ?? now,
                    updatedAt: now,
                )
                Self.upsert(restored, in: &next.drafts)
            }

            for dependentIndex in next.operations.indices {
                guard next.operations[dependentIndex].dependsOn.contains(operationID) else {
                    continue
                }
                let dependent = next.operations[dependentIndex]
                guard dependent.state.isUnsubmitted else { continue }
                next.operations[dependentIndex] = SessionQueuedOperation(
                    id: dependent.id,
                    scope: dependent.scope,
                    kind: dependent.kind,
                    dependsOn: dependent.dependsOn,
                    createdAt: dependent.createdAt,
                    updatedAt: now,
                    submissionCount: dependent.submissionCount,
                    state: .paused(.dependencyCanceled(operationID)),
                )
            }
            return next.operations[current]
        }
    }

    /// Persist a request to stop a running turn.
    public func requestStop(
        scope: RemoteSessionScope,
        runId: String,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        guard !scope.sessionId.hasPrefix("draft-") else {
            throw SessionOperationOutboxError.operationNotReady
        }
        let now = clock()
        let operation = SessionQueuedOperation(
            id: SessionOperationID.make(),
            scope: scope,
            kind: .stopRun(runId: runId),
            dependsOn: [],
            createdAt: now,
            updatedAt: now,
            submissionCount: 0,
            state: .ready,
        )
        try mutate { next in
            next.operations.append(operation)
        }
        return operation
    }

    private func requireRestored() throws {
        guard restored else {
            throw SessionOperationOutboxError.notRestored
        }
    }

    private func requireValidScope(_ scope: RemoteSessionScope) throws {
        guard scope.sessionId
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false else {
            throw SessionOperationOutboxError.invalidScope
        }
    }

    private func mutate<Result>(
        _ body: (inout SessionOutboxJournal) throws -> Result,
    ) throws -> Result {
        try requireRestored()
        var next = journal
        let result = try body(&next)
        guard next != journal else {
            return result
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(next)
            try storage.save(data)
        } catch {
            throw SessionOperationOutboxError.persistenceFailed
        }
        journal = next
        return result
    }

    private func operationIndex(
        in journal: SessionOutboxJournal,
        id: SessionOperationID,
        scope: RemoteSessionScope,
    ) throws -> Int? {
        guard let index = journal.operations.firstIndex(where: { $0.id == id }) else {
            throw SessionOperationOutboxError.operationNotFound
        }
        guard journal.operations[index].scope == scope else {
            throw SessionOperationOutboxError.scopeMismatch
        }
        return index
    }

    private func updateOperation(
        at id: SessionOperationID,
        scope: RemoteSessionScope,
        now: Date,
        transform: (SessionQueuedOperation) -> SessionQueuedOperation,
    ) throws -> SessionQueuedOperation {
        try mutate { next in
            guard let index = try operationIndex(in: next, id: id, scope: scope) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            let updated = transform(next.operations[index])
            next.operations[index] = updated
            return updated
        }
    }

    private func updateQueuedAttachment(
        scope: RemoteSessionScope,
        messageID: SessionOperationID,
        attachmentID: String,
        now: Date,
        state: SessionAttachmentUploadState,
    ) throws -> SessionQueuedOperation {
        try requireRestored()
        try requireValidScope(scope)
        return try mutate { next in
            guard let index = next.operations.firstIndex(where: {
                $0.id == messageID && $0.scope == scope
            }) else {
                throw SessionOperationOutboxError.operationNotFound
            }
            let old = next.operations[index]
            guard case .sendMessage(
                let text,
                let snapshot,
                let revision,
                let expected,
                var attachments,
                let mode,
            ) = old.kind,
                let attachmentIndex = attachments.firstIndex(where: {
                    $0.id == attachmentID
                }) else {
                throw SessionOperationOutboxError.attachmentNotFound
            }
            let attachment = attachments[attachmentIndex]
            attachments[attachmentIndex] = SessionQueuedAttachment(
                id: attachment.id,
                localReference: attachment.localReference,
                kind: attachment.kind,
                name: attachment.name,
                mediaType: attachment.mediaType,
                upload: state,
            )
            let updated = SessionQueuedOperation(
                id: old.id,
                scope: old.scope,
                kind: .sendMessage(
                    text: text,
                    snapshot: snapshot,
                    expectedRevision: revision,
                    expectedTurnConfig: expected,
                    attachments: attachments,
                    mode: mode,
                ),
                dependsOn: old.dependsOn,
                createdAt: old.createdAt,
                updatedAt: now,
                submissionCount: old.submissionCount,
                state: old.state,
            )
            next.operations[index] = updated
            return updated
        }
    }

    private func latestIntent(
        in journal: SessionOutboxJournal,
        for scope: RemoteSessionScope,
    ) throws -> SessionSettingIntent? {
        journal.intents
            .filter { $0.scope == scope }
            .max { $0.generation < $1.generation }
    }

    private func draftDependencies(
        in operations: [SessionQueuedOperation],
        scope: RemoteSessionScope,
        excluding excludedID: SessionOperationID,
    ) -> [SessionOperationID] {
        operations.compactMap { operation in
            guard operation.scope == scope,
                  operation.id != excludedID,
                  Self.isCreate(operation.kind),
                  case .completed = operation.state else {
                return nil
            }
            return operation.id
        }
    }

    private static func isValid(_ journal: SessionOutboxJournal) -> Bool {
        let draftIDs = journal.drafts.map(\.id)
        guard draftIDs.allSatisfy({ !$0.rawValue.isEmpty }),
              Set(draftIDs).count == draftIDs.count,
              journal.drafts.allSatisfy({ isComplete($0.scope) }) else {
            return false
        }
        let operationIDs = journal.operations.map(\.id)
        let knownOperations = Set(operationIDs)
        guard operationIDs.allSatisfy({ !$0.rawValue.isEmpty }),
              knownOperations.count == operationIDs.count,
              journal.operations.allSatisfy({
                  isComplete($0.scope)
                      && $0.dependsOn.allSatisfy(knownOperations.contains)
              }) else {
            return false
        }

        var generations = Set<String>()
        for intent in journal.intents {
            guard isComplete(intent.scope),
                  intent.generation > 0,
                  knownOperations.contains(intent.settingOperationID),
                  intent.boundMessageIDs.allSatisfy(knownOperations.contains) else {
                return false
            }
            let key = "\(intent.scope)|\(intent.generation)"
            guard generations.insert(key).inserted else { return false }
        }
        return true
    }

    private static func isComplete(_ scope: RemoteSessionScope) -> Bool {
        !scope.sessionId
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private static func operationPrecedes(
        _ lhs: SessionQueuedOperation,
        _ rhs: SessionQueuedOperation,
    ) -> Bool {
        if lhs.createdAt == rhs.createdAt {
            return lhs.id.rawValue < rhs.id.rawValue
        }
        return lhs.createdAt < rhs.createdAt
    }

    private static func upsert(
        _ operation: SessionQueuedOperation,
        in operations: inout [SessionQueuedOperation],
    ) {
        if let index = operations.firstIndex(where: { $0.id == operation.id }) {
            operations[index] = operation
        } else {
            operations.append(operation)
        }
    }

    private static func upsert(_ draft: SessionDraft, in drafts: inout [SessionDraft]) {
        if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
            drafts[index] = draft
        } else {
            drafts.append(draft)
        }
    }

    private static func isCreate(_ kind: SessionQueuedOperationKind) -> Bool {
        if case .createSession = kind {
            return true
        }
        return false
    }

    private static func isMessage(_ kind: SessionQueuedOperationKind) -> Bool {
        if case .sendMessage = kind {
            return true
        }
        return false
    }

    private static func configuration(
        _ observed: SessionTurnConfiguration,
        satisfies intended: SessionTurnConfiguration,
    ) -> Bool {
        (intended.model == nil || intended.model == observed.model)
            && (intended.permissionPreset == nil
                || intended.permissionPreset == observed.permissionPreset)
    }

    private static func unique(
        _ ids: [SessionOperationID],
    ) -> [SessionOperationID] {
        var seen = Set<SessionOperationID>()
        return ids.filter { seen.insert($0).inserted }
    }

    private static func pauseOlderMessagesForDowngrade(
        in operations: inout [SessionQueuedOperation],
        scope: RemoteSessionScope,
        configuration: SessionTurnConfiguration,
        now: Date,
    ) {
        for index in operations.indices {
            let operation = operations[index]
            guard operation.scope == scope,
                  operation.state.isUnsubmitted,
                  case .sendMessage(_, let snapshot, _, _, _, _) = operation.kind,
                  snapshot.permissionPreset != configuration.permissionPreset else {
                continue
            }
            operations[index] = SessionQueuedOperation(
                id: operation.id,
                scope: operation.scope,
                kind: operation.kind,
                dependsOn: operation.dependsOn,
                createdAt: operation.createdAt,
                updatedAt: now,
                submissionCount: operation.submissionCount,
                state: .paused(.permissionDowngraded(
                    expected: snapshot.permissionPreset,
                    current: configuration.permissionPreset,
                )),
            )
        }
    }

    private static func cascadeConflict(
        _ conflict: SessionOperationConflict,
        from intent: SessionSettingIntent,
        in operations: inout [SessionQueuedOperation],
        now: Date,
    ) {
        for index in operations.indices {
            guard intent.boundMessageIDs.contains(operations[index].id) else {
                continue
            }
            let operation = operations[index]
            guard operation.state.isUnsubmitted else { continue }
            operations[index] = SessionQueuedOperation(
                id: operation.id,
                scope: operation.scope,
                kind: operation.kind,
                dependsOn: operation.dependsOn,
                createdAt: operation.createdAt,
                updatedAt: now,
                submissionCount: operation.submissionCount,
                state: .conflict(conflict),
            )
        }
    }

    private static func canAccept(_ state: SessionOperationState) -> Bool {
        switch state {
        case .submitting, .awaitingQuery, .accepted:
            true
        default:
            false
        }
    }

    private static func canExecute(_ state: SessionOperationState) -> Bool {
        switch state {
        case .submitting, .awaitingQuery, .accepted, .executing:
            true
        default:
            false
        }
    }

    private static func canComplete(_ state: SessionOperationState) -> Bool {
        switch state {
        case .accepted, .executing, .completed:
            true
        default:
            false
        }
    }

    private static func canReceiveHostFailure(_ state: SessionOperationState) -> Bool {
        switch state {
        case .submitting, .awaitingQuery, .accepted, .executing:
            true
        default:
            false
        }
    }

    private static func canLoseResponse(_ state: SessionOperationState) -> Bool {
        switch state {
        case .submitting, .accepted, .executing, .awaitingQuery:
            true
        default:
            false
        }
    }

    private func transitionError(
        for state: SessionOperationState,
    ) -> SessionOperationOutboxError {
        switch state {
        case .completed, .canceled:
            return .terminalOperation
        case .rejected, .conflict, .paused, .awaitingConfirmation,
             .localIntent, .ready:
            return .operationNotReady
        case .submitting, .awaitingQuery, .accepted, .executing:
            return .responsePending
        }
    }
}
