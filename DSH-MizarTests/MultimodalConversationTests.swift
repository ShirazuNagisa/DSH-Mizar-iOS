//
//  MultimodalConversationTests.swift
//  DSH-MizarTests
//
//  Phase 3 multimodal conversation contracts: restrained single-photo sizing,
//  adjacent-image grouping, repeated-prompt indexing, pure-media Apple Design
//  bubbles at narrow width and AX5, Photo Stack fitting, and Classic behaviour.
//

import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
struct MultimodalConversationTests {
    private static let narrowWidth: CGFloat = 320
    private static let proposed = CGSize(width: narrowWidth, height: 10_000)

    // MARK: - Fixtures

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
            solidImage(width: width, height: height, color: color)
                .jpegData(compressionQuality: 0.85),
        )
        return try AttachmentDraft.image(from: data)
    }

    private func extent(of view: some View, size: DynamicTypeSize) -> CGSize {
        let controller = UIHostingController(rootView:
            view.environment(\.dynamicTypeSize, size)
        )
        controller.traitOverrides.preferredContentSizeCategory = size == .accessibility5
            ? .accessibilityExtraExtraExtraLarge
            : .large
        return controller.sizeThatFits(in: Self.proposed)
    }

    private func expectColumn(_ fitting: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(fitting.width.isFinite && fitting.height.isFinite, sourceLocation: sourceLocation)
        #expect(fitting.width > 0 && fitting.width <= Self.narrowWidth, sourceLocation: sourceLocation)
        #expect(fitting.height > 0 && fitting.height < Self.proposed.height, sourceLocation: sourceLocation)
    }

    // MARK: - Sizing

    @Test func singleImageSizeStaysRestrainedForEveryShape() {
        let ratios: [CGFloat] = [4, 3, 1, 0.75, 0.333, 0.1, 10]
        for ratio in ratios {
            let size = UserMediaSizing.singleImageSize(aspectRatio: ratio)
            #expect(size.width >= 64 && size.width <= 165, "width \(size.width) for ratio \(ratio)")
            #expect(size.height >= 64 && size.height <= 200, "height \(size.height) for ratio \(ratio)")
        }
        let wide = UserMediaSizing.singleImageSize(aspectRatio: 4)
        #expect(wide.width == 165)
        #expect(wide.height == 64)
        let tall = UserMediaSizing.singleImageSize(aspectRatio: 0.2)
        #expect(tall.width == 64)
        #expect(tall.height == 200)
        let square = UserMediaSizing.singleImageSize(aspectRatio: 1)
        #expect(square.width == square.height)
        #expect(square.width <= 165)
    }

    @Test func photoStackCardSizeStaysInItsEnvelope() {
        for ratio in [CGFloat(4), 1.5, 1, 0.75, 0.3] {
            let size = PhotoStackView.cardSize(forAspectRatio: ratio)
            #expect(size.width >= 140 && size.width <= 170, "width \(size.width) for \(ratio)")
            #expect(size.height >= 124 && size.height <= 184, "height \(size.height) for \(ratio)")
        }
        #expect(PhotoStackView.angles(for: .trailing) == [0, -4.5, 5.5, -7.5])
        #expect(PhotoStackView.angles(for: .leading) == [0, 4.5, -5.5, 7.5])
        #expect(PhotoStackView.offsets(for: .trailing) == [0, -6, 5, -9])
        #expect(PhotoStackView.offsets(for: .leading) == [0, 6, -5, 9])
    }

    // MARK: - Grouping

    @Test func consecutiveImagesBecomeOnePhotoStack() {
        let source = """
        ![one](one.png)
        ![two](two.png)
        ![three](three.png)
        """
        let blocks = MarkdownBlocks.parse(source)
        let grouped = MarkdownBlocksView.grouped(blocks)
        #expect(grouped.count == 1)
        guard case .imageGroup(let targets) = grouped[0] else {
            Issue.record("expected one image group")
            return
        }
        #expect(targets.map(\.path) == ["one.png", "two.png", "three.png"])
    }

    @Test func textBetweenImagesKeepsThemIndependent() {
        let source = """
        ![one](one.png)

        A paragraph between pictures.

        ![two](two.png)
        """
        let grouped = MarkdownBlocksView.grouped(MarkdownBlocks.parse(source))
        #expect(grouped.count == 3)
        for item in grouped {
            if case .imageGroup = item {
                Issue.record("an image separated by text must not be grouped")
            }
        }
    }

    @Test func singleImageIsNotPackaged() {
        let grouped = MarkdownBlocksView.grouped(MarkdownBlocks.parse("![one](one.png)"))
        #expect(grouped == [.block(.image(alt: "one", path: "one.png"))])
    }

    // MARK: - Occurrence mapping

    @Test func repeatedPromptMapsOccurrenceFromEnd() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let items: [ConversationItem] = [
            .message(id: "u1", role: .user, text: "[Photo]", at: at),
            .message(id: "a1", role: .assistant, text: "ok", at: at),
            .message(id: "u2", role: .user, text: "[Photo]", at: at),
            .message(id: "u3", role: .user, text: "hello", at: at),
            .message(id: "u4", role: .user, text: "[Photo]", at: at),
        ]
        let map = ConversationView.occurrences(from: items)
        #expect(map["u1"] == 2)
        #expect(map["u2"] == 1)
        #expect(map["u4"] == 0)
        #expect(map["u3"] == 0)
    }

    // MARK: - Apple Design user bubble

    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [ColorScheme.light, .dark])
    func applePureMediaUserBubbleFitsNarrowColumn(_ size: DynamicTypeSize, _ scheme: ColorScheme) throws {
        let sessionId = "multimodal-\(UUID().uuidString)"
        let draft = try imageDraft(width: 1200, height: 800, color: .systemIndigo)
        let bundle = try #require(
            SentMediaStore.shared.record(
                drafts: [draft],
                promptText: "[Photo]",
                rawUserText: "",
                sessionId: sessionId,
            ),
        )
        #expect(bundle.isMediaOnlyPlaceholder)
        let item = ConversationItem.message(
            id: "user-media-1",
            role: .user,
            text: "[Photo]",
            at: Date(timeIntervalSince1970: 1_700_000_000),
        )
        let fitting = extent(
            of: ConversationRow(item: item)
                .environment(\.composerStyleOverride, .appleDesign)
                .environment(\.conversationSessionId, sessionId)
                .environment(\.sentMediaOccurrences, ["user-media-1": 0])
                .environment(\.colorScheme, scheme),
            size: size,
        )
        expectColumn(fitting)
        #expect(fitting.height >= 64)

        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/ConversationRow.swift")
        #expect(source.contains("hideText"))
        #expect(source.contains("isMediaOnlyPlaceholder"))
        #expect(source.contains("UserMediaClusterView("))
        #expect(source.contains("conversation.userMessage"))
    }

    // MARK: - Photo Stack

    @Test(arguments: [ColorScheme.light, .dark])
    func photoStackFitsNarrowColumn(_ scheme: ColorScheme) {
        let cards = (0..<3).map { index in
            PhotoStackCard(
                id: "card-\(index)",
                image: solidImage(
                    width: 160,
                    height: 120,
                    color: index.isMultiple(of: 2) ? .systemTeal : .systemOrange,
                ),
                aspectRatio: 4.0 / 3.0,
                alt: "Photo \(index)",
            )
        }
        for alignment: PhotoStackAlignment in [.leading, .trailing] {
            let fitting = extent(
                of: PhotoStackView(cards: cards, alignment: alignment)
                    .environment(\.colorScheme, scheme),
                size: .large,
            )
            expectColumn(fitting)
            #expect(fitting.height >= 124)
        }
    }

    // MARK: - Classic regression

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func classicUserBubbleAndImageBehaviourStayUnchanged(_ size: DynamicTypeSize) throws {
        let prompt = "classic-\(UUID().uuidString)"
        DeliveredAttachments.record(
            [DeliveredAttachment(isImage: true, name: "photo.jpg")],
            for: prompt,
        )
        let item = ConversationItem.message(
            id: "classic-user",
            role: .user,
            text: prompt,
            at: Date(timeIntervalSince1970: 1_700_000_000),
        )
        let fitting = extent(
            of: ConversationRow(item: item)
                .environment(\.composerStyleOverride, .classic),
            size: size,
        )
        expectColumn(fitting)

        let rowSource = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/ConversationRow.swift")
        #expect(rowSource.contains("legacyBody"))
        #expect(rowSource.contains("ConversationAppleMetrics.nightBubble"))
        #expect(rowSource.contains(".fill.tertiary"))
        #expect(rowSource.contains("Theme.onAccent"))

        let imageSource = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/ConversationImageView.swift")
        #expect(imageSource.contains("private static let maximumHeight: CGFloat = 460"))
        #expect(imageSource.contains("design.isApple ? 260 : Self.maximumHeight"))
        #expect(imageSource.contains("ConversationImageLightbox"))
        #expect(imageSource.contains("ConversationImageStackView"))
    }

    // MARK: - Visual audit renders

    @Test func renderVisualAuditIfRequested() throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_RENDER_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }

        let directory = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let world = try VisualAuditWorld()
        let scenes: [(String, AnyView, CGSize)] = [
            (
                "01-composer-multi-ratio-gallery.png",
                AnyView(VisualAuditComposerScene(
                    drafts: [world.image16x9, world.image4x3, world.image9x19, world.pdf],
                    fileOnly: false,
                )),
                CGSize(width: 390, height: 240),
            ),
            (
                "02-composer-file-only.png",
                AnyView(VisualAuditComposerScene(
                    drafts: [world.pdf, world.swiftFile],
                    fileOnly: true,
                )),
                CGSize(width: 390, height: 200),
            ),
            (
                "03-stream-user-multimodal-light.png",
                AnyView(VisualAuditStreamScene(world: world, scheme: .light)),
                CGSize(width: 390, height: 760),
            ),
            (
                "04-stream-user-multimodal-dark.png",
                AnyView(VisualAuditStreamScene(world: world, scheme: .dark)),
                CGSize(width: 390, height: 760),
            ),
            (
                "05-stream-assistant-stack-light.png",
                AnyView(VisualAuditAssistantScene(world: world)),
                CGSize(width: 390, height: 470),
            ),
            (
                "06-morph-flight-midframe.png",
                AnyView(VisualAuditMorphScene(world: world)),
                CGSize(width: 390, height: 620),
            ),
        ]

        let scale: CGFloat = 3
        let locale = Locale(identifier: "en_US")
        for (fileName, view, size) in scenes {
            let content = view
                .frame(width: size.width, height: size.height)
                .environment(\.locale, locale)
                .environment(\.dynamicTypeSize, .large)
                .environment(\.displayScale, scale)
                .transaction { transaction in
                    transaction.disablesAnimations = true
                    transaction.animation = nil
                }
            let renderer = ImageRenderer(content: content)
            renderer.scale = scale
            renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
            renderer.isOpaque = true
            let image = try #require(renderer.uiImage, "ImageRenderer produced no image for \(fileName)")
            let png = try #require(image.pngData(), "Could not encode \(fileName) as PNG")
            let url = directory.appendingPathComponent(fileName)
            try png.write(to: url, options: .atomic)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}

// MARK: - Visual audit fixtures

@MainActor
private struct VisualAuditWorld {
    static let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

    let sessionId = "visual-audit-\(UUID().uuidString)"
    let image16x9: AttachmentDraft
    let image4x3: AttachmentDraft
    let image9x19: AttachmentDraft
    let imageAltA: AttachmentDraft
    let imageAltB: AttachmentDraft
    let imageAltC: AttachmentDraft
    let pdf: AttachmentDraft
    let swiftFile: AttachmentDraft
    let occurrences: [String: Int] = [
        "audit-single": 1,
        "audit-mixed": 0,
        "audit-stack": 0,
        "audit-files": 0,
    ]

    init() throws {
        image16x9 = try Self.imageDraft(
            width: 960,
            height: 540,
            title: "16:9 · Wide",
            subtitle: "960 × 540",
            colors: [UIColor.systemIndigo, UIColor.systemTeal],
        )
        image4x3 = try Self.imageDraft(
            width: 800,
            height: 600,
            title: "4:3 · Square",
            subtitle: "800 × 600",
            colors: [UIColor.systemOrange, UIColor.systemPink],
        )
        image9x19 = try Self.imageDraft(
            width: 450,
            height: 950,
            title: "9:19",
            subtitle: "Tall capture",
            colors: [UIColor.systemBlue, UIColor.systemPurple],
        )
        imageAltA = try Self.imageDraft(
            width: 900,
            height: 600,
            title: "Frame A",
            subtitle: "Stack card 1",
            colors: [UIColor.systemGreen, UIColor.systemTeal],
        )
        imageAltB = try Self.imageDraft(
            width: 900,
            height: 600,
            title: "Frame B",
            subtitle: "Stack card 2",
            colors: [UIColor.systemYellow, UIColor.systemOrange],
        )
        imageAltC = try Self.imageDraft(
            width: 900,
            height: 600,
            title: "Frame C",
            subtitle: "Stack card 3",
            colors: [UIColor.systemPink, UIColor.systemPurple],
        )
        pdf = try Self.pdfDraft()
        swiftFile = try Self.swiftDraft()

        _ = SentMediaStore.shared.record(
            drafts: [image4x3],
            promptText: "[Photo]",
            rawUserText: "",
            sessionId: sessionId,
        )
        _ = SentMediaStore.shared.record(
            drafts: [imageAltA, imageAltB, imageAltC],
            promptText: "[Photo]",
            rawUserText: "",
            sessionId: sessionId,
        )
        _ = SentMediaStore.shared.record(
            drafts: [image16x9],
            promptText: "Does this layout feel balanced?",
            rawUserText: "Does this layout feel balanced?",
            sessionId: sessionId,
        )
        _ = SentMediaStore.shared.record(
            drafts: [pdf, swiftFile],
            promptText: "Here are the reference docs",
            rawUserText: "Here are the reference docs",
            sessionId: sessionId,
        )
    }

    // MARK: Image fixtures

    static func imageDraft(
        width: Int,
        height: Int,
        title: String,
        subtitle: String,
        colors: [UIColor],
    ) throws -> AttachmentDraft {
        let image = patternedImage(
            width: width,
            height: height,
            title: title,
            subtitle: subtitle,
            colors: colors,
        )
        let data = try #require(image.jpegData(compressionQuality: 0.88))
        return try AttachmentDraft.image(from: data)
    }

    static func patternedImage(
        width: Int,
        height: Int,
        title: String,
        subtitle: String,
        colors: [UIColor],
    ) -> UIImage {
        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let cgColors = colors.map(\.cgColor) as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: cgColors,
                locations: nil,
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: [],
                )
            }
            let shortEdge = CGFloat(min(width, height))
            let step = max(24, shortEdge / 8)
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.22).cgColor)
            cg.setLineWidth(max(1, shortEdge * 0.005))
            var x = step
            while x < size.width {
                cg.move(to: CGPoint(x: x, y: 0))
                cg.addLine(to: CGPoint(x: x, y: size.height))
                cg.strokePath()
                x += step
            }
            var y = step
            while y < size.height {
                cg.move(to: CGPoint(x: 0, y: y))
                cg.addLine(to: CGPoint(x: size.width, y: y))
                cg.strokePath()
                y += step
            }
            let inset = shortEdge * 0.08
            let ring = CGRect(
                x: size.width / 2 - inset * 2.2,
                y: size.height / 2 - inset * 2.2,
                width: inset * 4.4,
                height: inset * 4.4,
            )
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.35).cgColor)
            cg.setLineWidth(max(2, shortEdge * 0.012))
            cg.strokeEllipse(in: ring)

            let titleFont = UIFont.systemFont(ofSize: max(14, shortEdge * 0.11), weight: .bold)
            let subtitleFont = UIFont.systemFont(ofSize: max(11, shortEdge * 0.062), weight: .semibold)
            let titleString = NSAttributedString(
                string: title,
                attributes: [.font: titleFont, .foregroundColor: UIColor.white],
            )
            let subtitleString = NSAttributedString(
                string: subtitle,
                attributes: [.font: subtitleFont, .foregroundColor: UIColor.white.withAlphaComponent(0.86)],
            )
            let titleSize = titleString.size()
            let subtitleSize = subtitleString.size()
            let padding = max(8, shortEdge * 0.04)
            let plateWidth = max(titleSize.width, subtitleSize.width) + padding * 2
            let plateHeight = titleSize.height + subtitleSize.height + padding * 2.4
            let plate = CGRect(
                x: padding,
                y: size.height - plateHeight - padding,
                width: plateWidth,
                height: plateHeight,
            )
            cg.setFillColor(UIColor.black.withAlphaComponent(0.42).cgColor)
            cg.addPath(UIBezierPath(roundedRect: plate, cornerRadius: padding).cgPath)
            cg.fillPath()
            titleString.draw(
                at: CGPoint(x: plate.minX + padding, y: plate.minY + padding * 0.85),
            )
            subtitleString.draw(
                at: CGPoint(
                    x: plate.minX + padding,
                    y: plate.minY + padding * 0.9 + titleSize.height,
                ),
            )
        }
    }

    // MARK: File fixtures

    static func pdfDraft() throws -> AttachmentDraft {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            UIGraphicsPushContext(context.cgContext)
            defer { UIGraphicsPopContext() }
            UIColor.white.setFill()
            context.fill(page)
            UIColor(red: 0.12, green: 0.35, blue: 0.68, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: page.width, height: 74))
            let title = NSAttributedString(
                string: "Mizar Render Audit",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 26, weight: .bold),
                    .foregroundColor: UIColor.white,
                ],
            )
            title.draw(at: CGPoint(x: 42, y: 24))
            let body = NSAttributedString(
                string: "PDF thumbnail · first page · proportional crop check",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 15, weight: .medium),
                    .foregroundColor: UIColor(white: 0.22, alpha: 1),
                ],
            )
            body.draw(at: CGPoint(x: 42, y: 100))
            let cg = context.cgContext
            cg.setStrokeColor(UIColor(white: 0.78, alpha: 1).cgColor)
            cg.setLineWidth(1)
            for row in 0..<10 {
                let y = 150 + CGFloat(row) * 34
                cg.move(to: CGPoint(x: 42, y: y))
                cg.addLine(to: CGPoint(x: page.width - 42, y: y))
                cg.strokePath()
            }
            for column in 0..<4 {
                let x = 42 + CGFloat(column) * 132
                cg.move(to: CGPoint(x: x, y: 150))
                cg.addLine(to: CGPoint(x: x, y: 150 + 9 * 34))
                cg.strokePath()
            }
            UIColor(red: 0.12, green: 0.35, blue: 0.68, alpha: 0.14).setFill()
            context.fill(CGRect(x: 42, y: 150, width: 528, height: 34))
            let footer = NSAttributedString(
                string: "Page 1 of 1 · generated visually for audit",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: UIColor(white: 0.45, alpha: 1),
                ],
            )
            footer.draw(at: CGPoint(x: 42, y: 730))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("visual-audit-\(UUID().uuidString).pdf")
        try data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        return try AttachmentDraft.file(from: url)
    }

    static func swiftDraft() throws -> AttachmentDraft {
        let source = """
        import SwiftUI

        struct FramePreview: View {
            let title: String
            let progress: CGFloat

            var body: some View {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.headline)
                    ProgressView(value: progress)
                }
                .padding(16)
            }
        }
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FramePreview-\(UUID().uuidString.prefix(6)).swift")
        try Data(source.utf8).write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        return try AttachmentDraft.file(from: url)
    }
}

// MARK: - Composer scenes

private struct VisualAuditComposerScene: View {
    let drafts: [AttachmentDraft]
    let fileOnly: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if !fileOnly {
                rail
            }
            capsule
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Color(.systemBackground))
    }

    private var rail: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            AppleModelGlyph(label: "deepseek-r1 · High")
                .frame(height: 32)
                .background(Capsule().fill(Color(.secondarySystemFill)))
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                }
            railCircle { AppleContextGlyph(percent: 68) }
            railCircle { ApplePermissionGlyph(preset: "workspace-write") }
            railCircle { AppleEnhanceGlyph(busy: false) }
        }
        .frame(height: 32)
    }

    private func railCircle<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: 32, height: 32)
            .background(Circle().fill(Color(.secondarySystemFill)))
            .overlay {
                Circle().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            }
    }

    private var capsule: some View {
        VStack(spacing: 0) {
            VisualAuditGalleryRow(drafts: drafts, fileOnly: fileOnly)
            HStack(spacing: 8) {
                Text(fileOnly ? "Add a note or send" : "Add a note or send")
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                AppleComposerSendButton(mode: .send, busy: false, sends: 0, action: {})
            }
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .padding(.bottom, 5)
            .padding(.top, 2)
        }
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        }
    }
}

private struct VisualAuditGalleryRow: View {
    let drafts: [AttachmentDraft]
    let fileOnly: Bool

    private var rowHeight: CGFloat { fileOnly ? 80 : 72 }
    private var cardWidths: [CGFloat] {
        if fileOnly { return [166, 166] }
        return [118, 96, 34, 60]
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(drafts.enumerated()), id: \.element.id) { index, draft in
                    card(draft, width: cardWidths.indices.contains(index) ? cardWidths[index] : 80)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.top, 7)
            .frame(height: rowHeight + 7, alignment: .top)
            .clipped()

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, 14)
        }
    }

    private func card(_ draft: AttachmentDraft, width: CGFloat) -> some View {
        let radius = AppleComposerMetrics.mediaCornerRadius
        return ZStack(alignment: .topTrailing) {
            content(draft)
                .frame(width: width, height: rowHeight)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
                }
            ZStack {
                Circle().fill(Color.black.opacity(0.48))
                Image(systemName: "xmark")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 14, height: 14)
            .padding(4)
        }
    }

    @ViewBuilder
    private func content(_ draft: AttachmentDraft) -> some View {
        if draft.isImage {
            if let image = draft.thumbnail {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Theme.accentText)
            }
        } else if fileOnly {
            horizontalFile(draft)
        } else {
            verticalFile(draft)
        }
    }

    private func verticalFile(_ draft: AttachmentDraft) -> some View {
        let isPDF = draft.fileExtension == "pdf"
        return VStack(spacing: 0) {
            Group {
                if isPDF, let thumbnail = draft.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .clipped()
                } else {
                    Image(systemName: isPDF ? "doc.richtext.fill" : "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isPDF ? Color.red : Color.purple)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: draft.name)
                    .font(.system(size: 8, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: subtitle(draft))
                    .font(.system(size: 7))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(Color(.secondarySystemBackground))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func horizontalFile(_ draft: AttachmentDraft) -> some View {
        let isPDF = draft.fileExtension == "pdf"
        let isSwift = draft.fileExtension == "swift"
        return HStack(spacing: 10) {
            if isPDF, let thumbnail = draft.thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
                    }
            } else {
                Image(systemName: isSwift ? "chevron.left.forwardslash.chevron.right" : "doc.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(isSwift ? Color.purple : Theme.accentText)
                    .frame(width: 44, height: 56)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: draft.name)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(verbatim: subtitle(draft))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func subtitle(_ draft: AttachmentDraft) -> String {
        let ext = draft.fileExtension.uppercased()
        let size = draft.formattedByteSize
        return ext.isEmpty ? size : "\(ext) · \(size)"
    }
}

// MARK: - Stream scenes

private struct VisualAuditStreamScene: View {
    let world: VisualAuditWorld
    let scheme: ColorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ConversationRow(item: .message(
                id: "audit-single",
                role: .user,
                text: "[Photo]",
                at: VisualAuditWorld.timestamp,
            ))
            ConversationRow(item: .message(
                id: "audit-mixed",
                role: .user,
                text: "Does this layout feel balanced?",
                at: VisualAuditWorld.timestamp,
            ))
            ConversationRow(item: .message(
                id: "audit-stack",
                role: .user,
                text: "[Photo]",
                at: VisualAuditWorld.timestamp,
            ))
            ConversationRow(item: .message(
                id: "audit-files",
                role: .user,
                text: "Here are the reference docs",
                at: VisualAuditWorld.timestamp,
            ))
            ConversationRow(item: .message(
                id: "audit-text",
                role: .user,
                text: "Thanks — send the final render.",
                at: VisualAuditWorld.timestamp,
            ))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            scheme == .dark
                ? Color(red: 0.04, green: 0.045, blue: 0.06)
                : Color(.systemBackground),
        )
        .environment(\.composerStyleOverride, .appleDesign)
        .environment(\.conversationSessionId, world.sessionId)
        .environment(\.sentMediaOccurrences, world.occurrences)
        .environment(\.colorScheme, scheme)
        .environment(\.nativeTextSelectionEnabled, false)
    }
}

private struct VisualAuditAssistantScene: View {
    let world: VisualAuditWorld

    var body: some View {
        let cards = [
            PhotoStackCard(
                id: "assistant-a",
                image: world.imageAltA.thumbnail,
                aspectRatio: 1.5,
                alt: "Frame A",
            ),
            PhotoStackCard(
                id: "assistant-b",
                image: world.imageAltB.thumbnail,
                aspectRatio: 1.5,
                alt: "Frame B",
            ),
            PhotoStackCard(
                id: "assistant-c",
                image: world.imageAltC.thumbnail,
                aspectRatio: 1.5,
                alt: "Frame C",
            ),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            PhotoStackView(cards: cards, alignment: .leading)
            Text("The three crops keep their original proportions, so the stack reads as one set instead of three loose attachments. Below is the detail crop used for the comparison.")
                .font(.body)
                .lineSpacing(3.5)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                if let image = world.image16x9.thumbnail {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: 260, height: 146)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                        }
                }
                Text("Figure 2 — wide crop")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemBackground))
        .environment(\.composerStyleOverride, .appleDesign)
        .environment(\.colorScheme, .light)
        .environment(\.nativeTextSelectionEnabled, false)
    }
}

// MARK: - Morph scene

private struct VisualAuditMorphScene: View {
    let world: VisualAuditWorld

    private let progresses: [CGFloat] = [0.0, 0.35, 0.70, 1.0]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("AppleMorphFlightOverlay · progress 0.00 / 0.35 / 0.70 / 1.00")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    morphTile(progress: progresses[0])
                    morphTile(progress: progresses[1])
                }
                HStack(spacing: 0) {
                    morphTile(progress: progresses[2])
                    morphTile(progress: progresses[3])
                }
            }
            .frame(height: 400)

            VisualAuditPendingPair(wideDraft: world.image16x9)
                .frame(height: 196)
        }
        .frame(width: 390, height: 620)
        .background(Color(.systemBackground))
        .environment(\.composerStyleOverride, .appleDesign)
        .environment(\.colorScheme, .light)
        .environment(\.nativeTextSelectionEnabled, false)
    }

    private func morphTile(progress: CGFloat) -> some View {
        let width: CGFloat = 195
        let height: CGFloat = 200
        let capsule = CGRect(x: 14, y: 126, width: 167, height: 64)
        let field = CGRect(x: 28, y: 174, width: 124, height: 16)
        let frames: [UUID: CGRect] = [
            world.imageAltA.id: CGRect(x: 24, y: 134, width: 42, height: 34),
            world.imageAltB.id: CGRect(x: 74, y: 134, width: 42, height: 34),
            world.imageAltC.id: CGRect(x: 124, y: 134, width: 42, height: 34),
        ]
        let flight = AppleMorphFlight(
            id: UUID(),
            text: "Send the three frames",
            rawUserText: "Send the three frames",
            drafts: [world.imageAltA, world.imageAltB, world.imageAltC],
            fromCapsule: capsule,
            fromField: field,
            fromAttachmentFrames: frames,
            toBubble: CGRect(x: 78, y: 6, width: 104, height: 26),
            toMedia: CGRect(x: 44, y: 46, width: 108, height: 100),
            progress: progress,
        )
        return ZStack(alignment: .topLeading) {
            Color(.secondarySystemBackground)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                .frame(width: capsule.width, height: capsule.height)
                .offset(x: capsule.minX, y: capsule.minY)
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.18), lineWidth: 1)
                .frame(width: 104, height: 26)
                .offset(x: 78, y: 6)
            AppleMorphFlightOverlay(flight: flight)
                .frame(width: width, height: height)
            Text(String(format: "p = %.2f", Double(progress)))
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color(.systemBackground).opacity(0.82), in: Capsule())
                .offset(x: 6, y: 6)
        }
        .frame(width: width, height: height)
        .clipped()
        .overlay {
            Rectangle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }
}

private struct VisualAuditPendingPair: View {
    let wideDraft: AttachmentDraft

    var body: some View {
        HStack(spacing: 0) {
            panel(
                title: "Uploading · ring overlay",
                message: OutgoingMessage(
                    text: "Sending the final frames",
                    rawUserText: "Sending the final frames",
                    drafts: [wideDraft],
                    uploadState: .uploading(0.62),
                    landed: true,
                ),
            )
            panel(
                title: "Failed · retry + edit bar",
                message: OutgoingMessage(
                    text: "Send the final frames",
                    rawUserText: "Send the final frames",
                    drafts: [wideDraft],
                    uploadState: .failed("Connection lost while uploading"),
                    landed: true,
                ),
            )
        }
        .background(Color(.systemGroupedBackground))
    }

    private func panel(title: String, message: OutgoingMessage) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
            PendingOutgoingTurn(message: message, sessionId: "visual-audit")
                .frame(width: 230, alignment: .trailing)
                .scaleEffect(0.79, anchor: .topTrailing)
                .frame(width: 190, height: 168, alignment: .topTrailing)
        }
        .padding(.top, 6)
        .frame(width: 195, height: 196, alignment: .topLeading)
        .background(Color(.secondarySystemBackground))
        .overlay {
            Rectangle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .clipped()
    }
}
