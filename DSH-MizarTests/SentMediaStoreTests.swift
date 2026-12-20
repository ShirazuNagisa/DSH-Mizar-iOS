//
//  SentMediaStoreTests.swift
//  DSH-MizarTests
//
//  Local persistence and playback for sent media: image normalisation, PDF
//  thumbnails, duplicate-prompt ordering, session isolation, LRU eviction and
//  local preview presentation.
//

import Foundation
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
@Suite("Sent media store", .serialized)
struct SentMediaStoreTests {
    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SentMediaStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func solidImage(width: CGFloat, height: CGFloat, color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(
            size: CGSize(width: width, height: height),
            format: format,
        ).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func imageDraft(width: CGFloat, height: CGFloat, color: UIColor) throws -> AttachmentDraft {
        let data = try #require(
            solidImage(width: width, height: height, color: color).jpegData(compressionQuality: 0.9),
        )
        return try AttachmentDraft.image(from: data)
    }

    private func pdfData() -> Data {
        let format = UIGraphicsPDFRendererFormat()
        let renderer = UIGraphicsPDFRenderer(
            bounds: CGRect(x: 0, y: 0, width: 300, height: 400),
            format: format,
        )
        return renderer.pdfData { context in
            context.beginPage()
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 20, y: 20, width: 260, height: 160))
            let text = "Mizar PDF fixture" as NSString
            text.draw(
                at: CGPoint(x: 20, y: 220),
                withAttributes: [.font: UIFont.systemFont(ofSize: 24)],
            )
        }
    }

    @Test func imagePersistsDisplayThumbnailAndBackupExclusion() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMediaStore(rootDirectory: root)
        let draft = try imageDraft(width: 1600, height: 1200, color: .systemRed)
        #expect(draft.pixelSize == CGSize(width: 1600, height: 1200))
        #expect(abs(draft.aspectRatio - 4.0 / 3.0) < 0.01)
        #expect(draft.fileExtension == "jpg")
        #expect(!draft.formattedByteSize.isEmpty)
        #expect(draft.thumbnail != nil)

        let bundle = try #require(
            store.record(
                drafts: [draft],
                promptText: "look at this",
                rawUserText: "look at this",
                sessionId: "session-a",
            ),
        )
        #expect(bundle.sessionId == "session-a")
        #expect(bundle.promptKey == "look at this")
        #expect(!bundle.isMediaOnlyPlaceholder)
        let item = try #require(bundle.items.first)
        #expect(item.isImage)
        #expect(item.pixelWidth == 1600)
        #expect(item.pixelHeight == 1200)
        #expect(abs(item.aspectRatio - 4.0 / 3.0) < 0.01)
        #expect(item.fileExtension == "jpg")
        #expect(!item.formattedByteSize.isEmpty)
        #expect(item.displayFileName != nil)
        #expect(item.thumbnailFileName != nil)

        let display = try #require(store.displayImage(for: item, sessionId: "session-a"))
        #expect(max(display.size.width, display.size.height) <= 1024)
        #expect(abs(display.size.width / display.size.height - 4.0 / 3.0) < 0.02)
        let thumbnail = try #require(store.thumbnailImage(for: item, sessionId: "session-a"))
        #expect(max(thumbnail.size.width, thumbnail.size.height) <= 360)
        #expect(abs(thumbnail.size.width / thumbnail.size.height - 4.0 / 3.0) < 0.02)

        let entries = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [],
        )
        let sessionDirectory = try #require(entries.first {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        })
        let values = try sessionDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("index.json").path))

        // A fresh store reads the same bundle back from the index.
        let reopened = SentMediaStore(rootDirectory: root)
        let restored = try #require(
            reopened.bundle(for: "look at this", sessionId: "session-a"),
        )
        #expect(restored.id == bundle.id)
        #expect(restored.items == bundle.items)
    }

    @Test func duplicatePromptKeepsEachSendInOrder() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMediaStore(rootDirectory: root)
        let first = try imageDraft(width: 900, height: 600, color: .systemBlue)
        let second = try imageDraft(width: 600, height: 600, color: .systemGreen)

        let firstBundle = try #require(
            store.record(drafts: [first], promptText: "[Photo]", rawUserText: "", sessionId: "s1"),
        )
        let secondBundle = try #require(
            store.record(drafts: [second], promptText: "[Photo]", rawUserText: "", sessionId: "s1"),
        )
        #expect(firstBundle.isMediaOnlyPlaceholder)
        #expect(secondBundle.isMediaOnlyPlaceholder)
        #expect(firstBundle.id != secondBundle.id)

        let all = store.bundles(for: "[Photo]", sessionId: "s1")
        #expect(all.map(\.id) == [firstBundle.id, secondBundle.id])
        #expect(store.bundle(for: "[Photo]", sessionId: "s1", occurrenceFromEnd: 0)?.id == secondBundle.id)
        #expect(store.bundle(for: "[Photo]", sessionId: "s1", occurrenceFromEnd: 1)?.id == firstBundle.id)
        #expect(store.bundle(for: "[Photo]", sessionId: "s1", occurrenceFromEnd: 2) == nil)
        #expect(store.bundle(for: "[Photo]", sessionId: "s1", occurrenceFromEnd: 0)?.items.first?.pixelWidth == 600)
        #expect(store.bundle(for: "[Photo]", sessionId: "s1", occurrenceFromEnd: 1)?.items.first?.pixelWidth == 900)
    }

    @Test func sessionsDoNotShareMedia() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMediaStore(rootDirectory: root)
        let draft = try imageDraft(width: 400, height: 300, color: .systemOrange)
        _ = store.record(drafts: [draft], promptText: "shared words", rawUserText: "shared words", sessionId: "session-a")

        #expect(store.bundle(for: "shared words", sessionId: "session-b") == nil)
        #expect(store.bundles(for: "shared words", sessionId: "session-b").isEmpty)
        #expect(store.bundle(for: "shared words", sessionId: "session-a") != nil)
    }

    @Test func pdfFileStoresOriginalAndFirstPageThumbnail() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMediaStore(rootDirectory: root)
        let data = pdfData()
        let sourceURL = root.appendingPathComponent("report.pdf")
        try data.write(to: sourceURL)
        let draft = try AttachmentDraft.file(from: sourceURL)
        #expect(draft.thumbnail != nil)
        #expect(draft.fileExtension == "pdf")

        let bundle = try #require(
            store.record(
                drafts: [draft],
                promptText: "[File: report.pdf]",
                rawUserText: "",
                sessionId: "s1",
            ),
        )
        #expect(bundle.isMediaOnlyPlaceholder)
        let item = try #require(bundle.items.first)
        #expect(!item.isImage)
        #expect(item.mediaType == "application/pdf")
        #expect(item.fileExtension == "pdf")
        #expect(item.displayFileName != nil)
        #expect(item.thumbnailFileName != nil)
        let thumbnail = try #require(store.thumbnailImage(for: item, sessionId: "s1"))
        #expect(max(thumbnail.size.width, thumbnail.size.height) <= 360)
        #expect(store.displayImage(for: item, sessionId: "s1") == nil)
        let localURL = try #require(store.localFileURL(for: item, sessionId: "s1"))
        #expect(try Data(contentsOf: localURL) == data)
    }

    @Test func lruEvictionRemovesOldestBundleAndFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SentMediaStore(rootDirectory: root, maxStorageBytes: 15_000)
        let firstData = Data(repeating: 0x41, count: 10_000)
        let secondData = Data(repeating: 0x42, count: 10_000)
        let firstDraft = AttachmentDraft(
            kind: .file,
            name: "first.bin",
            mediaType: "application/octet-stream",
            data: firstData,
            thumbnail: nil,
        )
        let secondDraft = AttachmentDraft(
            kind: .file,
            name: "second.bin",
            mediaType: "application/octet-stream",
            data: secondData,
            thumbnail: nil,
        )

        let firstBundle = try #require(
            store.record(drafts: [firstDraft], promptText: "first", rawUserText: "first", sessionId: "s"),
        )
        let oldItem = try #require(firstBundle.items.first)
        let oldURL = try #require(store.localFileURL(for: oldItem, sessionId: "s"))
        #expect(FileManager.default.fileExists(atPath: oldURL.path))

        let secondBundle = try #require(
            store.record(drafts: [secondDraft], promptText: "second", rawUserText: "second", sessionId: "s"),
        )
        #expect(store.bundles(for: "first", sessionId: "s").isEmpty)
        #expect(store.localFileURL(for: oldItem, sessionId: "s") == nil)
        #expect(!FileManager.default.fileExists(atPath: oldURL.path))
        let newItem = try #require(secondBundle.items.first)
        let newURL = try #require(store.localFileURL(for: newItem, sessionId: "s"))
        #expect(FileManager.default.fileExists(atPath: newURL.path))
        #expect(store.bundle(for: "second", sessionId: "s")?.id == secondBundle.id)
    }

    @Test func autoPlaceholderRecognition() {
        #expect(AttachmentDraft.isAutoPlaceholderPrompt("[Photo]"))
        #expect(AttachmentDraft.isAutoPlaceholderPrompt("  [Photo]\n"))
        #expect(AttachmentDraft.isAutoPlaceholderPrompt("[File: report.pdf]"))
        #expect(AttachmentDraft.isAutoPlaceholderPrompt("[File: scan.PNG]"))
        #expect(!AttachmentDraft.isAutoPlaceholderPrompt("hello"))
        #expect(!AttachmentDraft.isAutoPlaceholderPrompt("see [Photo]"))
        #expect(!AttachmentDraft.isAutoPlaceholderPrompt("[Photo] extra"))
        #expect(!AttachmentDraft.isAutoPlaceholderPrompt("[File: ]"))
    }

    @Test func localPreviewPresentsSupportedAndRefusesUnsupported() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let centre = PreviewCenter()
        let markdownURL = root.appendingPathComponent("notes.md")
        try Data("# hello".utf8).write(to: markdownURL)
        centre.presentLocalFile(url: markdownURL, name: "notes.md", sessionId: "s1")
        #expect(centre.state == .ready(url: markdownURL, unconfirmed: false))
        #expect(centre.presented?.hostId == "local")
        #expect(centre.current?.name == "notes.md")
        centre.dismiss()
        #expect(centre.state == .empty)
        #expect(FileManager.default.fileExists(atPath: markdownURL.path))

        let archiveURL = root.appendingPathComponent("archive.zip")
        try Data("not a preview".utf8).write(to: archiveURL)
        centre.presentLocalFile(url: archiveURL, name: "archive.zip", sessionId: "s1")
        #expect(centre.state == .unsupported)
    }
}
