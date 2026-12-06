//
//  ScopedSessionSettingsCache.swift
//  MizarKit
//
//  The last complete settings-related view of one exact remote session.
//

import Foundation

public enum RemoteFeatureCapability: String, Codable, Equatable, Sendable {
    case supported
    case hostMissing
    case agentUnsupported
    case unknown

    public static func resolve(
        hostAdvertises: Bool,
        engineSupport: Bool?,
    ) -> Self {
        guard hostAdvertises else { return .hostMissing }
        guard let engineSupport else { return .unknown }
        return engineSupport ? .supported : .agentUnsupported
    }
}

public struct SessionFeatureCapabilities: Codable, Equatable, Sendable {
    public let settings: RemoteFeatureCapability
    public let queue: RemoteFeatureCapability

    public init(
        settings: RemoteFeatureCapability,
        queue: RemoteFeatureCapability,
    ) {
        self.settings = settings
        self.queue = queue
    }
}

public struct SessionFeatureCapabilityDeclaration: Codable, Equatable, Sendable {
    public let supported: Bool

    public init(supported: Bool) {
        self.supported = supported
    }
}

public struct SessionFeatureCapabilityDeclarations: Codable, Equatable, Sendable {
    public let settings: SessionFeatureCapabilityDeclaration?
    public let queue: SessionFeatureCapabilityDeclaration?

    public init(
        settings: SessionFeatureCapabilityDeclaration? = nil,
        queue: SessionFeatureCapabilityDeclaration? = nil,
    ) {
        self.settings = settings
        self.queue = queue
    }
}

/// A model catalogue, permission catalogue and stats frame for one session.
public struct ScopedSessionSettingsSnapshot: Codable, Equatable, Sendable {
    public let scope: RemoteSessionScope
    public let modelCatalog: ModelCatalog?
    public let permissionCatalog: PermissionCatalog?
    public let stats: SessionStatsFrame?
    public let capabilities: SessionFeatureCapabilities?
    public let updatedAt: Date

    public init(
        scope: RemoteSessionScope,
        modelCatalog: ModelCatalog? = nil,
        permissionCatalog: PermissionCatalog? = nil,
        stats: SessionStatsFrame? = nil,
        capabilities: SessionFeatureCapabilities? = nil,
        updatedAt: Date = Date(),
    ) {
        self.scope = scope
        self.modelCatalog = modelCatalog
        self.permissionCatalog = permissionCatalog
        self.stats = stats
        self.capabilities = capabilities
        self.updatedAt = updatedAt
    }
}

public enum ScopedSessionSettingsCacheError: Error, Equatable, Sendable {
    case corruptJournal
    case persistenceFailed
}

/// The only writer for last-known session settings data.
///
/// Updates replace a catalogue only with a complete new catalogue. A stats
/// update merges into the prior frame so a cold host response cannot erase the
/// last known model or permission value.
public actor ScopedSessionSettingsCache {
    private struct Journal: Codable, Equatable {
        var schemaVersion: Int
        var records: [ScopedSessionSettingsSnapshot]

        init(
            schemaVersion: Int = 1,
            records: [ScopedSessionSettingsSnapshot] = [],
        ) {
            self.schemaVersion = schemaVersion
            self.records = records
        }
    }

    private let fileURL: URL
    private var journal: Journal?

    /// - Parameter fileURL: The persisted cache file. Defaults to Application
    ///   Support.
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
                .appendingPathComponent("MizarSessionSettings", isDirectory: true)
                .appendingPathComponent("scoped-settings.json")
        }
        self.fileURL = url
    }

    /// Read the last complete value for exactly this scope.
    public func snapshot(
        for scope: RemoteSessionScope,
    ) throws -> ScopedSessionSettingsSnapshot? {
        let restored = try restoredJournal()
        return restored.records.first { $0.scope == scope }
    }

    /// Merge a fresh catalogue or stats answer into one scoped record.
    ///
    /// A `nil` argument means that source did not answer. It never erases the
    /// prior catalogues. A non-empty fresh stats frame is merged over the known
    /// frame, and an empty frame changes nothing when a known frame exists.
    @discardableResult
    public func record(
        scope: RemoteSessionScope,
        modelCatalog: ModelCatalog? = nil,
        permissionCatalog: PermissionCatalog? = nil,
        stats: SessionStatsFrame? = nil,
        capabilities: SessionFeatureCapabilities? = nil,
        now: Date = Date(),
    ) throws -> ScopedSessionSettingsSnapshot? {
        guard modelCatalog != nil
                || permissionCatalog != nil
                || stats != nil
                || capabilities != nil else {
            return try snapshot(for: scope)
        }

        var current = try restoredJournal()
        let previous = current.records.first { $0.scope == scope }
        let mergedStats: SessionStatsFrame?
        if let stats {
            if stats.isEmpty, let known = previous?.stats {
                mergedStats = known
            } else {
                mergedStats = stats.merging(previous?.stats)
            }
        } else {
            mergedStats = previous?.stats
        }

        let next = ScopedSessionSettingsSnapshot(
            scope: scope,
            modelCatalog: modelCatalog ?? previous?.modelCatalog,
            permissionCatalog: permissionCatalog ?? previous?.permissionCatalog,
            stats: mergedStats,
            capabilities: capabilities ?? previous?.capabilities,
            updatedAt: now,
        )
        if let index = current.records.firstIndex(where: { $0.scope == scope }) {
            current.records[index] = next
        } else {
            current.records.append(next)
        }
        try persist(current)
        journal = current
        return next
    }

    /// Forget one exact scope, when its pairing or account is removed.
    public func remove(scope: RemoteSessionScope) throws {
        var current = try restoredJournal()
        guard current.records.contains(where: { $0.scope == scope }) else { return }
        current.records.removeAll { $0.scope == scope }
        try persist(current)
        journal = current
    }

    private func restoredJournal() throws -> Journal {
        if let journal { return journal }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            let empty = Journal()
            journal = empty
            return empty
        }

        let decoded: Journal
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            decoded = try decoder.decode(Journal.self, from: data)
        } catch {
            throw ScopedSessionSettingsCacheError.corruptJournal
        }
        guard decoded.schemaVersion == 1,
              Set(decoded.records.map(\.scope)).count == decoded.records.count else {
            throw ScopedSessionSettingsCacheError.corruptJournal
        }
        journal = decoded
        return decoded
    }

    private func persist(_ journal: Journal) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            let data = try encoder.encode(journal)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw ScopedSessionSettingsCacheError.persistenceFailed
        }
    }
}
