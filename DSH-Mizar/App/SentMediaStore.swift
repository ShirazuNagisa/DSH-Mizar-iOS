//
//  SentMediaStore.swift
//  DSH-Mizar
//
//  Media the operator sent from this phone, kept on this phone.
//
//  The host stores uploaded attachments against the user message, but the text
//  record a conversation reloads from can be the placeholder alone (`[Photo]`
//  or `[File: name]`) or repeated words. Keeping the display image, the
//  proportional thumbnail and the original file copy here gives the local
//  conversation stable pixels and a local preview target even when the host is
//  offline.
//
//  This is deliberately a phone-side archive, not the upload queue: `record`
//  runs only after a send or enqueue succeeded, and nothing here is ever
//  uploaded. The directory is excluded from backup because the source drafts
//  are replaceable and can be large.
//

import Foundation
import MizarKit
import Observation
import PDFKit
import UniformTypeIdentifiers
import UIKit

/// One stored attachment inside a ``SentMediaBundle``.
struct SentMediaItem: Codable, Sendable, Equatable, Identifiable {
    /// Stable identity, also used to name this item's files on disk.
    let id: UUID
    /// Whether this was sent as an image.
    let isImage: Bool
    /// The original file name shown to the operator.
    let name: String
    /// The IANA media type.
    let mediaType: String
    /// The original byte size, used for display and quota accounting.
    let byteSize: Int
    /// Corrected pixel width for images.
    let pixelWidth: Double?
    /// Corrected pixel height for images.
    let pixelHeight: Double?
    /// The image display JPEG, or the local original copy for a file.
    let displayFileName: String?
    /// The image or PDF first-page thumbnail JPEG, when one exists.
    let thumbnailFileName: String?

    /// Width divided by height, or 1 when the size is unknown.
    var aspectRatio: CGFloat {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return 1 }
        return CGFloat(pixelWidth / pixelHeight)
    }

    /// The lowercased file extension, when one can be derived.
    var fileExtension: String {
        let extensionName = (name as NSString).pathExtension.lowercased()
        if !extensionName.isEmpty { return extensionName }
        return UTType(mediaType)?.preferredFilenameExtension ?? ""
    }

    /// The byte size as a localized file-size string.
    var formattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }
}

/// One media send: what was attached, keyed by session and prompt text.
struct SentMediaBundle: Codable, Sendable, Equatable, Identifiable {
    /// Stable identity of this send.
    let id: UUID
    /// The conversation this send belongs to.
    let sessionId: String
    /// The trimmed prompt text shown in the conversation.
    let promptKey: String
    /// Whether the operator typed no words and sent media alone.
    let isMediaOnlyPlaceholder: Bool
    /// When this send was recorded; also orders LRU eviction.
    let createdAt: Date
    /// The stored attachments, in their original order.
    let items: [SentMediaItem]
}

/// Persistent storage and lookup for locally sent media.
@MainActor
@Observable
final class SentMediaStore {
    /// The process-wide store, rooted in Application Support.
    static let shared = SentMediaStore()

    /// Bumped after every index mutation so views can observe changes cheaply.
    private(set) var revision: Int = 0

    @ObservationIgnored private let rootDirectory: URL
    @ObservationIgnored private let maxStorageBytes: Int
    @ObservationIgnored private var bundles: [SentMediaBundle]
    @ObservationIgnored private let thumbnailCache = NSCache<NSString, UIImage>()
    @ObservationIgnored private let displayCache = NSCache<NSString, UIImage>()

    /// The default directory: `Application Support/MizarSentMedia`.
    static var defaultRootDirectory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("MizarSentMedia", isDirectory: true)
    }

    /// - Parameters:
    ///   - rootDirectory: where assets and `index.json` live. Tests inject a
    ///     temporary directory; the app uses ``defaultRootDirectory``.
    ///   - maxStorageBytes: the LRU cap across all stored sessions.
    init(rootDirectory: URL? = nil, maxStorageBytes: Int = 150 * 1024 * 1024) {
        let root = rootDirectory ?? Self.defaultRootDirectory
        self.rootDirectory = root
        self.maxStorageBytes = max(0, maxStorageBytes)
        self.bundles = Self.readIndex(at: root.appendingPathComponent("index.json"))
    }

    // MARK: - Recording

    /// Persist the media drafts for a send that succeeded.
    ///
    /// - Parameters:
    ///   - drafts: the attachments that were sent.
    ///   - promptText: the prompt key the conversation will show, trimmed here.
    ///   - rawUserText: what the operator typed, used to tell a media-only send.
    ///   - sessionId: the conversation that received the send.
    /// - Returns: the recorded bundle, or `nil` when nothing was stored.
    @discardableResult
    func record(
        drafts: [AttachmentDraft],
        promptText: String,
        rawUserText: String,
        sessionId: String,
    ) -> SentMediaBundle? {
        guard !drafts.isEmpty, !sessionId.isEmpty else { return nil }
        let sessionDirectory = directory(for: sessionId)
        do {
            try FileManager.default.createDirectory(
                at: sessionDirectory,
                withIntermediateDirectories: true,
            )
        } catch {
            return nil
        }
        Self.excludeFromBackup(rootDirectory)
        Self.excludeFromBackup(sessionDirectory)

        var stagedURLs: [URL] = []
        var items: [SentMediaItem] = []
        for draft in drafts {
            guard let item = Self.write(draft, into: sessionDirectory, staged: &stagedURLs) else {
                for url in stagedURLs { try? FileManager.default.removeItem(at: url) }
                return nil
            }
            items.append(item)
        }

        let key = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundle = SentMediaBundle(
            id: UUID(),
            sessionId: sessionId,
            promptKey: key,
            isMediaOnlyPlaceholder: rawUserText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            createdAt: Date(),
            items: items,
        )
        let previous = bundles
        bundles.append(bundle)
        guard persistIndex() else {
            bundles = previous
            for url in stagedURLs { try? FileManager.default.removeItem(at: url) }
            return nil
        }
        let evicted = evictIfNeeded()
        revision &+= 1
        return evicted.contains(where: { $0.id == bundle.id }) ? nil : bundle
    }

    // MARK: - Lookup

    /// All bundles recorded for a prompt text in one session, oldest first.
    func bundles(for text: String, sessionId: String) -> [SentMediaBundle] {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sessionId.isEmpty else { return [] }
        return bundles.filter { $0.sessionId == sessionId && $0.promptKey == key }
    }

    /// One bundle for a prompt text, counted from the newest matching send.
    ///
    /// `occurrenceFromEnd == 0` is the most recent send with this text, `1` the
    /// one before it, and so on. A session only ever matches its own sends.
    func bundle(
        for text: String,
        sessionId: String,
        occurrenceFromEnd: Int = 0,
    ) -> SentMediaBundle? {
        let matches = bundles(for: text, sessionId: sessionId)
        guard occurrenceFromEnd >= 0, occurrenceFromEnd < matches.count else { return nil }
        return matches[matches.count - 1 - occurrenceFromEnd]
    }

    // MARK: - Images and files

    /// Decode the thumbnail for one item, with an in-memory cache.
    func thumbnailImage(for item: SentMediaItem, sessionId: String) -> UIImage? {
        guard let fileName = item.thumbnailFileName else { return nil }
        let key = Self.cacheKey(sessionId: sessionId, item: item, suffix: "thumb")
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        let url = fileURL(sessionId: sessionId, fileName: fileName)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    /// Decode the display image for one item, with an in-memory cache.
    func displayImage(for item: SentMediaItem, sessionId: String) -> UIImage? {
        guard let fileName = item.displayFileName else { return nil }
        let key = Self.cacheKey(sessionId: sessionId, item: item, suffix: "display")
        if let cached = displayCache.object(forKey: key) { return cached }
        let url = fileURL(sessionId: sessionId, fileName: fileName)
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        displayCache.setObject(image, forKey: key)
        return image
    }

    /// The local file copy for an item, when it still exists on disk.
    func localFileURL(for item: SentMediaItem, sessionId: String) -> URL? {
        guard let fileName = item.displayFileName else { return nil }
        let url = fileURL(sessionId: sessionId, fileName: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Remove every stored bundle and asset file.
    func clearAll() {
        bundles = []
        thumbnailCache.removeAllObjects()
        displayCache.removeAllObjects()
        try? FileManager.default.removeItem(at: rootDirectory)
        revision &+= 1
    }

    // MARK: - Writing

    private static func write(
        _ draft: AttachmentDraft,
        into directory: URL,
        staged: inout [URL],
    ) -> SentMediaItem? {
        let id = UUID()
        let stem = id.uuidString.lowercased()
        var displayFileName: String?
        var thumbnailFileName: String?

        if draft.isImage {
            let source = UIImage(data: draft.data)
            let pixelSize = draft.pixelSize ?? source?.size
            if let source {
                let display = scaled(source, maxEdge: 1024)
                if let data = display.jpegData(compressionQuality: 0.86) {
                    displayFileName = save(
                        data,
                        named: "\(stem)-display.jpg",
                        into: directory,
                        staged: &staged,
                    )
                }
                let thumbSource = draft.thumbnail ?? source
                let thumb = scaled(thumbSource, maxEdge: 360)
                if let data = thumb.jpegData(compressionQuality: 0.80) {
                    thumbnailFileName = save(
                        data,
                        named: "\(stem)-thumb.jpg",
                        into: directory,
                        staged: &staged,
                    )
                }
            } else if !draft.data.isEmpty {
                displayFileName = save(
                    draft.data,
                    named: "\(stem)-display.jpg",
                    into: directory,
                    staged: &staged,
                )
                if let thumbnail = draft.thumbnail,
                   let data = scaled(thumbnail, maxEdge: 360).jpegData(compressionQuality: 0.80) {
                    thumbnailFileName = save(
                        data,
                        named: "\(stem)-thumb.jpg",
                        into: directory,
                        staged: &staged,
                    )
                }
            }
            guard displayFileName != nil || thumbnailFileName != nil else { return nil }
            return SentMediaItem(
                id: id,
                isImage: true,
                name: draft.name,
                mediaType: draft.mediaType,
                byteSize: draft.byteSize,
                pixelWidth: pixelSize.map { Double($0.width) },
                pixelHeight: pixelSize.map { Double($0.height) },
                displayFileName: displayFileName,
                thumbnailFileName: thumbnailFileName,
            )
        }

        let ext = draft.fileExtension
        let fileSuffix = ext.isEmpty ? "bin" : ext
        guard let savedName = save(
            draft.data,
            named: "\(stem)-file.\(fileSuffix)",
            into: directory,
            staged: &staged,
        ) else {
            return nil
        }
        displayFileName = savedName
        let isPDF = draft.mediaType == "application/pdf" || ext == "pdf"
        if isPDF {
            let thumbSource = draft.thumbnail ?? pdfThumbnail(from: draft.data)
            if let thumbSource,
               let data = scaled(thumbSource, maxEdge: 360).jpegData(compressionQuality: 0.80) {
                thumbnailFileName = save(
                    data,
                    named: "\(stem)-thumb.jpg",
                    into: directory,
                    staged: &staged,
                )
            }
        }
        return SentMediaItem(
            id: id,
            isImage: false,
            name: draft.name,
            mediaType: draft.mediaType,
            byteSize: draft.byteSize,
            pixelWidth: nil,
            pixelHeight: nil,
            displayFileName: displayFileName,
            thumbnailFileName: thumbnailFileName,
        )
    }

    private static func save(
        _ data: Data,
        named name: String,
        into directory: URL,
        staged: inout [URL],
    ) -> String? {
        let url = directory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
            staged.append(url)
            return name
        } catch {
            return nil
        }
    }

    /// Resize so neither edge exceeds `maxEdge`, applying EXIF orientation.
    private static func scaled(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxEdge, longest > 0 else { return image }
        let factor = maxEdge / longest
        let target = CGSize(
            width: max(1, floor(size.width * factor)),
            height: max(1, floor(size.height * factor)),
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Render the first page of a PDF into a proportional thumbnail.
    private static func pdfThumbnail(from data: Data) -> UIImage? {
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else {
            return nil
        }
        let bounds = page.bounds(for: .cropBox)
        let width = bounds.width > 0 ? bounds.width : 612
        let height = bounds.height > 0 ? bounds.height : 792
        let factor = 360 / max(width, height, 1)
        let target = CGSize(
            width: max(1, floor(width * factor)),
            height: max(1, floor(height * factor)),
        )
        return scaled(page.thumbnail(of: target, for: .cropBox), maxEdge: 360)
    }

    // MARK: - Index and eviction

    private var indexURL: URL {
        rootDirectory.appendingPathComponent("index.json")
    }

    private static func readIndex(at url: URL) -> [SentMediaBundle] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([SentMediaBundle].self, from: data) else {
            return []
        }
        return decoded
    }

    @discardableResult
    private func persistIndex() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: rootDirectory,
                withIntermediateDirectories: true,
            )
            Self.excludeFromBackup(rootDirectory)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(bundles)
            try data.write(to: indexURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    private func evictIfNeeded() -> [SentMediaBundle] {
        var removed: [SentMediaBundle] = []
        while totalStorageBytes() > maxStorageBytes, !bundles.isEmpty {
            let oldestIndex = bundles.indices.min {
                bundles[$0].createdAt < bundles[$1].createdAt
            } ?? 0
            let oldest = bundles.remove(at: oldestIndex)
            deleteAssets(for: oldest)
            removed.append(oldest)
        }
        if !removed.isEmpty {
            persistIndex()
        }
        return removed
    }

    /// Bytes of stored asset files, excluding the index itself.
    private func totalStorageBytes() -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
        ) else {
            return 0
        }
        let indexName = indexURL.lastPathComponent
        var total = 0
        for case let url as URL in enumerator {
            guard url.lastPathComponent != indexName,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }
            total += values.fileSize ?? 0
        }
        return total
    }

    private func deleteAssets(for bundle: SentMediaBundle) {
        let sessionDirectory = directory(for: bundle.sessionId)
        for item in bundle.items {
            if let name = item.displayFileName {
                try? FileManager.default.removeItem(
                    at: sessionDirectory.appendingPathComponent((name as NSString).lastPathComponent),
                )
            }
            if let name = item.thumbnailFileName {
                try? FileManager.default.removeItem(
                    at: sessionDirectory.appendingPathComponent((name as NSString).lastPathComponent),
                )
            }
            thumbnailCache.removeObject(
                forKey: Self.cacheKey(sessionId: bundle.sessionId, item: item, suffix: "thumb"),
            )
            displayCache.removeObject(
                forKey: Self.cacheKey(sessionId: bundle.sessionId, item: item, suffix: "display"),
            )
        }
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: sessionDirectory.path)) ?? []
        if remaining.isEmpty {
            try? FileManager.default.removeItem(at: sessionDirectory)
        }
    }

    // MARK: - Paths

    private func directory(for sessionId: String) -> URL {
        rootDirectory.appendingPathComponent(Self.safeComponent(sessionId), isDirectory: true)
    }

    private func fileURL(sessionId: String, fileName: String) -> URL {
        directory(for: sessionId)
            .appendingPathComponent((fileName as NSString).lastPathComponent)
    }

    /// A deterministic single path component with no separators or dots that
    /// could escape the store's directory.
    private static func safeComponent(_ raw: String) -> String {
        var result = ""
        for scalar in raw.unicodeScalars {
            if scalar.isASCII,
               CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
                result.unicodeScalars.append(scalar)
            } else {
                result += String(format: "_%04X", scalar.value)
            }
        }
        return result.isEmpty ? "session" : result
    }

    private static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private static func cacheKey(
        sessionId: String,
        item: SentMediaItem,
        suffix: String,
    ) -> NSString {
        "\(sessionId)|\(item.id.uuidString)|\(suffix)" as NSString
    }
}
