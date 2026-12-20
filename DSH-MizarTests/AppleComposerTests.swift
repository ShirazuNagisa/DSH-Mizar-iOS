//
//  AppleComposerTests.swift
//  DSH-MizarTests
//
//  Apple Design composer geometry: the metrics the chrome is built from, the
//  resting / focused / expanded sizes at 320pt and AX5, and a Classic render
//  that stays the tall slab. Glass and the text view are not snapshotted.
//

import SwiftUI
import UIKit
import MizarKit
import Testing
@testable import DSH_Mizar

@MainActor
@Suite("Apple Design composer")
struct AppleComposerTests {
    @Test("resting geometry is a 44pt island, a concentric 34pt send, and 50pt reported height")
    func metrics() {
        #expect(AppleComposerMetrics.island == 44)
        #expect(AppleComposerMetrics.bottomPadding == 6)
        #expect(AppleComposerMetrics.restingHeight == 50)
        #expect(AppleComposerMetrics.horizontalMargin == 12)
        #expect(AppleComposerMetrics.islandGap == 8)
        #expect(AppleComposerMetrics.capsuleCorner == 22)
        #expect(AppleComposerMetrics.sendDiameter == 34)
        #expect(AppleComposerMetrics.sendInset == 5)
        #expect(AppleComposerMetrics.capsuleCorner - AppleComposerMetrics.sendInset == AppleComposerMetrics.sendDiameter / 2)
        #expect(AppleComposerMetrics.railHeight == 32)
        #expect(AppleComposerMetrics.railGap == 8)
        #expect(AppleComposerMetrics.cardRadius == 28)
        #expect(AppleComposerMetrics.listRadius == 22)
        #expect(AppleComposerMetrics.formRadius == 12)
        #expect(AppleComposerMetrics.quietMark == 18)
        #expect(AppleComposerMetrics.fieldVerticalInset > 0)
        #expect(AppleComposerMetrics.island - AppleComposerMetrics.fieldVerticalInset * 2 == 24)
        #expect(
            AppleComposerMetrics.island - AppleComposerMetrics.fieldVerticalInset * 2
                + AppleComposerMetrics.fieldVerticalInset * 2 == AppleComposerMetrics.island,
        )

        let short = CGRect(x: 64, y: 10, width: 280, height: 44)
        let tall = CGRect(x: 64, y: 10, width: 280, height: 120)
        let shortSend = AppleComposerMetrics.sendFrame(in: short)
        let tallSend = AppleComposerMetrics.sendFrame(in: tall)
        #expect(shortSend.size == CGSize(width: 34, height: 34))
        #expect(abs(shortSend.maxX - (short.maxX - 5)) < 0.01)
        #expect(abs(shortSend.maxY - (short.maxY - 5)) < 0.01)
        #expect(abs(tallSend.maxX - (tall.maxX - 5)) < 0.01)
        #expect(abs(tallSend.maxY - (tall.maxY - 5)) < 0.01)
        #expect(abs(tallSend.minY - shortSend.minY) > 70)
    }

    @Test("the resting hint appears at 75 percent; permission has no capsule icon")
    func quietMark() {
        #expect(AppleComposerMetrics.quietMark(contextPercent: 74, permission: nil) == .hidden)
        #expect(AppleComposerMetrics.quietMark(contextPercent: 75, permission: nil) == .context)
        #expect(AppleComposerMetrics.quietMark(contextPercent: nil, permission: "danger-full-access") == .hidden)
        #expect(AppleComposerMetrics.quietMark(contextPercent: 74, permission: "danger-full-access") == .hidden)
        #expect(AppleComposerMetrics.quietMark(contextPercent: 90, permission: "danger-full-access") == .context)
        #expect(AppleComposerMetrics.quietMark(contextPercent: 10, permission: "workspace-write") == .hidden)
        #expect(AppleComposerMetrics.highRiskPermission == "danger-full-access")
    }

    @Test("capsule padding, card clipping, enhance availability and editor gestures hold")
    func polishContracts() throws {
        let chrome = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerChrome.swift")
        #expect(!chrome.contains("showsQuietPermission"))
        #expect(chrome.contains(".padding(.vertical, AppleComposerMetrics.fieldVerticalInset)"))
        #expect(!chrome.contains("if !blankDraft"))
        #expect(chrome.contains("enhance\n"))

        let overlay = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerMorphOverlay.swift")
        #expect(overlay.contains("ViewThatFits(in: .vertical)"))
        #expect(overlay.contains(".scrollBounceBehavior(.basedOnSize)"))
        #expect(overlay.contains(".clipShape(RoundedRectangle(cornerRadius: AppleComposerMetrics.cardRadius, style: .continuous))"))
        #expect(!overlay.contains("!blankDraft"))
        #expect(overlay.contains("for card in [AppleComposerCard.model, .context, .permission, .enhance]"))
        #expect(overlay.contains("circle: card != .model"))

        let composer = try AppSourceContract.text(at: "DSH-Mizar/Views/ComposerView.swift")
        #expect(composer.contains("AppleComposerMetrics.island - AppleComposerMetrics.fieldVerticalInset * 2"))
        #expect(composer.contains("func scrollViewWillBeginDragging"))
        #expect(composer.contains("shouldRecognizeSimultaneouslyWith"))
        #expect(composer.contains("hold.allowableMovement = 12"))
        #expect(!composer.contains("hold.allowableMovement = 10_000"))
        #expect(composer.contains("guard !blankDraft else { return }"))
        #expect(composer.contains("onUserScroll"))

        let controls = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/ComposerOnDeviceControls.swift")
        #expect(controls.contains("var isDraftEmpty: Bool = false"))
        #expect(controls.contains("Type a prompt first to improve it."))
        let zh = try AppSourceContract.text(at: "DSH-Mizar/zh-Hans.lproj/Localizable.strings")
        let en = try AppSourceContract.text(at: "DSH-Mizar/en.lproj/Localizable.strings")
        #expect(zh.contains(#""Type a prompt first to improve it." = "输入文字后即可增强提示词。";"#))
        #expect(en.contains(#""Type a prompt first to improve it." = "Type a prompt first to improve it.";"#))
    }

    @Test("a card grows up from its anchor and stays inside the margins")
    func cardFrame() {
        let container = CGRect(x: 0, y: 0, width: 390, height: 844)
        let anchor = CGRect(x: 12, y: 740, width: 44, height: 44)
        let leading = AppleComposerMetrics.cardFrame(
            anchor: anchor,
            container: container,
            safeTop: 59,
            preferredWidth: 300,
            height: 200,
            alignsLeading: true,
        )
        #expect(leading.width == 300)
        #expect(leading.minX == 12)
        #expect(abs(leading.maxY - anchor.maxY) < 0.01)

        let enhance = CGRect(x: 346, y: 748, width: 32, height: 32)
        let trailing = AppleComposerMetrics.cardFrame(
            anchor: enhance,
            container: container,
            safeTop: 59,
            preferredWidth: 300,
            height: 180,
            alignsLeading: false,
        )
        #expect(abs(trailing.maxX - enhance.maxX) < 0.01)
        #expect(trailing.minX >= AppleComposerMetrics.cardMargin)
        #expect(abs(trailing.maxY - enhance.maxY) < 0.01)
    }

    @Test("Apple resting, focused, and dynamic sizes hold at 320pt and at AX5")
    func fittedSizes() {
        let resting = fitted(.appleDesign, width: 390, focused: false, expanded: false)
        #expect(abs(resting.height - AppleComposerMetrics.restingHeight) < 1, "resting \(resting)")
        #expect(resting.width <= 390.5)

        let narrow = fitted(.appleDesign, width: 320, focused: false, expanded: false)
        #expect(abs(narrow.height - AppleComposerMetrics.restingHeight) < 1, "320 resting \(narrow)")
        #expect(narrow.width <= 320.5)

        let focused = fitted(.appleDesign, width: 320, focused: true, expanded: false)
        #expect(focused.height > resting.height + 30, "focused \(focused)")
        #expect(focused.height < 180, "focused \(focused)")
        #expect(focused.width <= 320.5)

        let ax = fitted(
            .appleDesign,
            width: 320,
            focused: true,
            expanded: false,
            dynamicType: .accessibility5,
        )
        #expect(ax.height >= AppleComposerMetrics.restingHeight, "AX5 \(ax)")
        #expect(ax.width <= 320.5)
    }

    @Test("Classic stays the tall slab when Apple Design is the default")
    func classicRegression() {
        let classic = fitted(.classic, width: 390, focused: false, expanded: false)
        #expect(classic.height > 80, "classic \(classic)")
        #expect(classic.height < 160, "classic \(classic)")
    }

    @Test("Classic keeps its popover and keyboard chevron; Apple morphs in place")
    func sourceSplit() throws {
        try AppSourceContract.expectFragments(
            [
                ".mizarPopover",
                "chevron.down",
                "composer.dismissKeyboard",
                ".accessibilityIdentifier(\"composer.field\")",
                "String(localized: \"Ask your agent…\")",
                "String(localized: \"Hold to dictate\")",
            ],
            in: "DSH-Mizar/Views/ComposerView.swift",
            describing: "classic composer",
        )
        let apple = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerMorphOverlay.swift")
        #expect(apple.contains("GlassEffectContainer(spacing: 0)"))
        #expect(apple.contains(".glassEffectTransition(.matchedGeometry)"))
        #expect(apple.contains("OutsideWindowTouchObserver"))
        #expect(apple.contains("FromBelowTransition"))
        #expect(!apple.contains(".mizarPopover"))
        #expect(!apple.contains("UIHostingController"))
        #expect(!apple.contains("addSubview"))
        #expect(apple.contains(".named(SessionDetailView.space)"))
        let session = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift")
        #expect(session.contains("AppleComposerOverlay(bridge: appleBridge)"))
        let overlay = try #require(session.range(of: "AppleComposerOverlay(bridge: appleBridge)"))
        let drawer = try #require(session.range(of: "ModelDrawer("))
        #expect(overlay.lowerBound < drawer.lowerBound)
        #expect(session.contains("shell.isDragging"))
        #expect(session.contains("appleBridge.onDismiss()"))
    }

    @Test("Apple prominent card buttons keep high contrast ink in Dark Mode")
    func prominentButtonsDarkModeContrast() throws {
        let overlay = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerMorphOverlay.swift")
        let modelStart = try #require(overlay.range(of: "private struct AppleModelCard"))
        let contextStart = try #require(overlay.range(of: "private struct AppleContextCard"))
        let permissionStart = try #require(overlay.range(of: "private struct ApplePermissionCard"))

        let modelCard = String(overlay[modelStart.lowerBound..<contextStart.lowerBound])
        #expect(modelCard.contains(".buttonStyle(.glassProminent)"))
        #expect(modelCard.contains(".foregroundStyle(Theme.onAccent)"))

        let contextCard = String(overlay[contextStart.lowerBound..<permissionStart.lowerBound])
        #expect(contextCard.contains(".buttonStyle(.glassProminent)"))
        #expect(contextCard.contains(".foregroundStyle(Theme.onAccent)"))
        #expect(contextCard.contains(".tint(Theme.onAccent)"))

        let darkInk = Theme.onAccentUI.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        let lightInk = Theme.onAccentUI.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var darkWhite: CGFloat = 1
        var lightWhite: CGFloat = 0
        darkInk.getWhite(&darkWhite, alpha: nil)
        lightInk.getWhite(&lightWhite, alpha: nil)
        #expect(darkWhite < 0.2, "Dark mode prominent buttons need dark ink on white accent fill")
        #expect(lightWhite > 0.9, "Light mode prominent buttons need light ink on deep blue accent fill")
    }

    @Test("the rail is right aligned, only + grows leading, and dictation stays in the capsule")
    func appleChromeContracts() throws {
        #expect(AppleComposerCard.commands.alignsLeading)
        #expect(!AppleComposerCard.model.alignsLeading)
        #expect(!AppleComposerCard.context.alignsLeading)
        #expect(!AppleComposerCard.permission.alignsLeading)
        #expect(!AppleComposerCard.enhance.alignsLeading)

        let chrome = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerChrome.swift")
        #expect(chrome.contains("Spacer(minLength: 0)"))
        #expect(chrome.contains("ViewThatFits(in: .horizontal)"))
        #expect(chrome.contains("ScrollView(.horizontal)"))
        #expect(chrome.contains("defaultScrollAnchor(.trailing)"))
        #expect(chrome.contains("AppleDictationCapsule("))
        #expect(chrome.contains("composer.dictation.strip"))
        #expect(chrome.contains("dictationBlocksField"))
        #expect(!chrome.contains("dictationBar("))
        #expect(!chrome.contains("ComposerDictationStrip("))
        let model = try #require(chrome.range(of: "placeholder(.model"))
        let context = try #require(chrome.range(of: "placeholder(.context"))
        let permission = try #require(chrome.range(of: "placeholder(.permission"))
        let enhance = try #require(chrome.range(of: "enhance\n"))
        #expect(model.lowerBound < context.lowerBound)
        #expect(context.lowerBound < permission.lowerBound)
        #expect(permission.lowerBound < enhance.lowerBound)
        #expect(!chrome.contains("composer.expand"))
        #expect(!chrome.contains("AppleExpandGlyph"))
        #expect(!chrome.contains("AttachmentStrip"))
        #expect(chrome.contains("placeholder(.context, shape: .circle, side: AppleComposerMetrics.railHeight)"))
        #expect(chrome.contains("placeholder(.permission, shape: .circle, side: AppleComposerMetrics.railHeight)"))
        #expect(chrome.contains("ContextRing(percent: percent, size: 15, lineWidth: 2)"))
        #expect(chrome.contains("ApplePermissionGlyph(preset: permissionPreset)"))
        #expect(chrome.contains("Image(systemName: PermissionAppearance.symbol(for: preset))"))
        #expect(!chrome.contains("Text(verbatim: percent.map"))
    }

    @Test("media gallery metrics, adaptive widths, dynamic cap, and SentMediaStore stay contract-stable")
    func mediaMetrics() throws {
        #expect(AppleComposerMetrics.mediaImageRowHeight == 152)
        #expect(AppleComposerMetrics.mediaFileOnlyRowHeight == 80)
        #expect(AppleComposerMetrics.mediaInset == 7)
        #expect(AppleComposerMetrics.mediaCornerRadius == 15)
        #expect(AppleComposerMetrics.mediaSpacing == 8)
        #expect(AppleComposerMetrics.mediaDividerVerticalGap == 6)
        #expect(AppleComposerMetrics.mediaFileCardVerticalWidth == 116)
        #expect(AppleComposerMetrics.mediaFileCardHorizontalWidth == 196)
        #expect(AppleComposerMetrics.mediaRowHeight(hasImage: true) == 152)
        #expect(AppleComposerMetrics.mediaRowHeight(hasImage: false) == 80)
        #expect(AppleComposerMetrics.mediaImageWidth(aspectRatio: 1, visibleWidth: 300) == 152)
        #expect(AppleComposerMetrics.mediaImageWidth(aspectRatio: 0.2, visibleWidth: 300) == 64)
        #expect(AppleComposerMetrics.mediaImageWidth(aspectRatio: 4, visibleWidth: 300) == 252)
        #expect(AppleComposerMetrics.mediaImageWidth(aspectRatio: 4, visibleWidth: 100) == 120)
        #expect(abs(AppleComposerMetrics.maxCapsuleHeight(availableHeight: 700, keyboardVisible: true) - 406) < 0.01)
        #expect(abs(AppleComposerMetrics.maxCapsuleHeight(availableHeight: 700, keyboardVisible: false) - 490) < 0.01)
        #expect(AppleComposerMetrics.maxCapsuleHeight(availableHeight: 100, keyboardVisible: true) == 160)

        let gallery = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerMediaGallery.swift")
        #expect(gallery.contains("composer.attachment.remove"))
        #expect(gallery.contains("composer.attachment"))
        #expect(gallery.contains("named(SessionDetailView.space)"))
        #expect(gallery.contains("blur(radius: removing && !reduceMotion ? 14 : 0)"))
        #expect(gallery.contains("scaleEffect(removing && !reduceMotion ? 0.78 : 1)"))
        #expect(gallery.contains("mediaDividerVerticalGap"))

        let sent = try AppSourceContract.text(at: "DSH-Mizar/App/SentMediaStore.swift")
        #expect(sent.contains("@discardableResult\n    func record("))
    }

    @Test("the placeholder stays on one line and uses the shortened copy")
    func placeholderContract() throws {
        try AppSourceContract.expectFragments(
            [
                "placeholder.numberOfLines = 1",
                "placeholder.lineBreakMode = .byTruncatingTail",
                "placeholder.adjustsFontSizeToFitWidth = true",
                "placeholder.minimumScaleFactor = 0.78",
            ],
            in: "DSH-Mizar/Views/ComposerView.swift",
            describing: "the Apple Design single-line placeholder",
        )
        let zh = try AppSourceContract.text(at: "DSH-Mizar/zh-Hans.lproj/Localizable.strings")
        let en = try AppSourceContract.text(at: "DSH-Mizar/en.lproj/Localizable.strings")
        #expect(zh.contains(#""Ask your agent…" = "键入或长按语音输入";"#))
        #expect(en.contains(#""Ask your agent…" = "Type or hold to speak";"#))
    }

    @Test("the geometry plate and the solid send circle snapshot without glass")
    func plates() throws {
        _ = try SnapshotHarness.assertSnapshot(
            of: AppleComposerGeometryPlate(mode: .resting),
            named: "AppleComposerPlate-resting",
            size: CGSize(width: 390, height: 50),
        )
        _ = try SnapshotHarness.assertSnapshot(
            of: AppleComposerGeometryPlate(mode: .resting),
            named: "AppleComposerPlate-resting-320",
            size: CGSize(width: 320, height: 50),
        )
        _ = try SnapshotHarness.assertSnapshot(
            of: AppleComposerGeometryPlate(mode: .focused),
            named: "AppleComposerPlate-focused",
            size: CGSize(width: 390, height: 90),
        )
        _ = try SnapshotHarness.assertSnapshot(
            of: AppleComposerGeometryPlate(mode: .expanded),
            named: "AppleComposerPlate-expanded",
            size: CGSize(width: 390, height: 280),
        )
        for mode: AppleComposerSendMode in [.idle, .send, .stop] {
            _ = try SnapshotHarness.assertSnapshot(
                of: AppleComposerSendButton(mode: mode, busy: false, sends: 0, action: {}),
                named: "AppleComposerSend-\(mode)",
                size: CGSize(width: 44, height: 44),
            )
        }
    }

    @Test("morph cards hug their content, fit four permission options, and cap tall overflow")
    func morphCardHeightsHugContentAndFitPermissions() async throws {
        let bridge = AppleComposerBridge()
        bridge.sessionId = "apple-composer-audit"
        bridge.modelLabel = "Claude Sonnet"
        bridge.contextPercent = 42
        bridge.permissionPreset = "workspace-write"
        bridge.attachment = .available
        bridge.enhanceAvailability = .available

        let plainModel = AppModel(conversations: InMemoryConversationCache())
        for card in [AppleComposerCard.commands, .model, .context, .enhance] {
            let width = AppleComposerMetrics.preferredCardWidth(card)
            let size = measureCard(
                card,
                bridge: bridge,
                model: plainModel,
                width: width,
                maxHeight: 360,
                container: CGSize(width: 402, height: 428),
            )
            #expect(size.height > 100, "\(card) height \(size)")
            #expect(size.height < 245, "\(card) height \(size)")
            #expect(size.height < 360, "\(card) must hug content, not stretch to maxHeight: \(size)")
        }

        let catalog = try permissionCatalog()
        let catalogModel = try await seededModel(catalog: catalog)
        let permission = measureCard(
            .permission,
            bridge: bridge,
            model: catalogModel,
            width: 300,
            maxHeight: 360,
            container: CGSize(width: 402, height: 428),
        )
        #expect(permission.height > 200, "4-option permission height \(permission)")
        #expect(permission.height <= 350, "4-option permission must fit without scroll: \(permission)")

        let rows = VStack(spacing: 0) {
            ForEach(0..<12, id: \.self) { index in
                Text("Overflow row \(index)")
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            }
        }
        let overflowHost = UIHostingController(
            rootView: AppleCardHeightCap(maxHeight: 220) {
                ViewThatFits(in: .vertical) {
                    rows.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical) {
                        rows.fixedSize(horizontal: false, vertical: true)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .frame(width: 300, alignment: .topLeading)
            },
        )
        overflowHost.safeAreaRegions = []
        overflowHost.view.backgroundColor = .clear
        let overflow = overflowHost.sizeThatFits(in: CGSize(width: 300, height: 360))
        #expect(overflow.height <= 220.5, "overflow \(overflow)")
        #expect(overflow.height >= 219.5, "overflow \(overflow)")
    }

    @Test("morph overlay layering, rail occlusion, and zero safeTop contract")
    func morphOverlayLayeringAndSafeTopContract() throws {
        let overlay = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerMorphOverlay.swift")
        #expect(overlay.contains(".zIndex(bridge.showingCommands ? 20 : 0)"))
        #expect(overlay.contains(".zIndex(bridge.showingModel ? 20 : 0)"))
        #expect(overlay.contains(".zIndex(bridge.showingContext ? 20 : 0)"))
        #expect(overlay.contains(".zIndex(bridge.showingPermission ? 20 : 0)"))
        #expect(overlay.contains(".zIndex(bridge.showingEnhance ? 20 : 0)"))
        #expect(overlay.contains("bridge.openCard != nil"))
        #expect(overlay.contains("let safeTop: CGFloat = 0"))
        #expect(!overlay.contains("proxy.safeAreaInsets.top"))
        #expect(!overlay.contains(".frame(maxHeight: 360)"))

        let chrome = try AppSourceContract.text(at: "DSH-Mizar/Views/Composer/AppleComposerChrome.swift")
        #expect(chrome.contains(".opacity(commandsOpen ? 0 : 1)"))
        #expect(chrome.contains(".allowsHitTesting(!commandsOpen)"))
    }

    @Test("env-gated visual audit renders every morph card and the + overlay")
    func renderMorphCardAuditIfRequested() async throws {
        guard let directory = ProcessInfo.processInfo.environment["MIZAR_MORPH_AUDIT_DIR"],
              !directory.isEmpty else { return }
        let output = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let bridge = AppleComposerBridge()
        bridge.sessionId = "apple-composer-audit"
        bridge.modelLabel = "Claude Sonnet"
        bridge.contextPercent = 42
        bridge.permissionPreset = "workspace-write"
        bridge.attachment = .available
        bridge.enhanceAvailability = .available

        let catalog = try permissionCatalog()
        let model = try await seededModel(catalog: catalog)
        let canvas = CGSize(width: 390, height: 420)

        let files: [(String, AppleComposerCard)] = [
            ("01-commands.png", .commands),
            ("02-model.png", .model),
            ("03-context.png", .context),
            ("04-permission-4opts.png", .permission),
            ("05-enhance.png", .enhance),
        ]
        for (name, card) in files {
            let root = ZStack(alignment: .topLeading) {
                Color(red: 0.09, green: 0.09, blue: 0.11)
                AppleComposerCardPreview(
                    card: card,
                    bridge: bridge,
                    maxHeight: 360,
                    width: AppleComposerMetrics.preferredCardWidth(card),
                )
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.28), lineWidth: 1),
                )
            }
            .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
            .environment(model)
            try await writeAuditPNG(root, size: canvas, to: output.appendingPathComponent(name))
        }

        let overlayBridge = AppleComposerBridge()
        overlayBridge.sessionId = "apple-composer-audit"
        overlayBridge.showsRail = true
        overlayBridge.showingCommands = true
        overlayBridge.modelLabel = "Claude Sonnet"
        overlayBridge.contextPercent = 42
        overlayBridge.permissionPreset = "workspace-write"
        overlayBridge.permissionTitle = "Workspace write"
        overlayBridge.attachment = .available
        overlayBridge.enhanceAvailability = .available
        overlayBridge.anchors.frames[.commands] = CGRect(x: 12, y: 372, width: 44, height: 44)
        overlayBridge.anchors.frames[.model] = CGRect(x: 168, y: 332, width: 96, height: 32)
        overlayBridge.anchors.frames[.context] = CGRect(x: 270, y: 332, width: 32, height: 32)
        overlayBridge.anchors.frames[.permission] = CGRect(x: 308, y: 332, width: 32, height: 32)
        overlayBridge.anchors.frames[.enhance] = CGRect(x: 346, y: 332, width: 32, height: 32)
        let overlaySize = CGSize(width: 390, height: 428)
        let overlayRoot = ZStack {
            Color(red: 0.09, green: 0.09, blue: 0.11)
            AppleComposerOverlay(bridge: overlayBridge)
        }
        .frame(width: overlaySize.width, height: overlaySize.height)
        .environment(model)
        try await writeAuditPNG(
            overlayRoot,
            size: overlaySize,
            to: output.appendingPathComponent("06-overlay-commands-with-rail.png"),
        )
    }

    private func permissionCatalog() throws -> PermissionCatalog {
        let json = """
        {
          "options": [
            {"value": "read-only", "name": "Read only", "description": "Can look at the workspace, but cannot change it."},
            {"value": "workspace-write", "name": "Workspace write", "description": "Can change files inside the workspace."},
            {"value": "danger-full-access", "name": "Full access", "description": "Can run commands and change files anywhere on this computer."},
            {"value": "auto", "name": "Auto approve", "description": "Reviews and approves its own steps, and asks only when a decision needs you."}
          ],
          "defaults": [],
          "defaultPreset": "read-only"
        }
        """
        return try JSONDecoder().decode(PermissionCatalog.self, from: Data(json.utf8))
    }

    private func seededModel(catalog: PermissionCatalog) async throws -> AppModel {
        let model = AppModel(conversations: InMemoryConversationCache())
        let agent = try #require(RemoteAgentScope.selfHosted(
            origin: "https://relay.example",
            hostId: "apple-composer-audit",
            agentId: "claude-cli",
        ))
        let scope = RemoteSessionScope(agent: agent, sessionId: "apple-composer-audit")
        await model.sessionSettings.focus(scope: scope, permissionCatalog: catalog)
        return model
    }

    private func measureCard(
        _ card: AppleComposerCard,
        bridge: AppleComposerBridge,
        model: AppModel,
        width: CGFloat,
        maxHeight: CGFloat,
        container: CGSize,
    ) -> CGSize {
        let host = UIHostingController(
            rootView: AppleComposerCardPreview(
                card: card,
                bridge: bridge,
                maxHeight: maxHeight,
                width: width,
            )
            .environment(model),
        )
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        return host.sizeThatFits(in: container)
    }

    private func writeAuditPNG<V: View>(
        _ view: V,
        size: CGSize,
        to url: URL,
    ) async throws {
        let controller = UIHostingController(rootView: view)
        controller.overrideUserInterfaceStyle = .dark
        controller.view.backgroundColor = .clear
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .black
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await Task.sleep(for: .milliseconds(150))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            throw AppSourceContract.ContractFailure(
                description: "Could not encode audit PNG \(url.lastPathComponent)",
            )
        }
        try data.write(to: url, options: .atomic)
    }

    private func fitted(
        _ style: ComposerStyle,
        width: CGFloat,
        focused: Bool,
        expanded: Bool,
        dynamicType: DynamicTypeSize = .large,
        proposal: CGFloat = 400,
    ) -> CGSize {
        let host = UIHostingController(
            rootView: AppleComposerFitHost(
                style: style,
                focused: focused,
                expanded: expanded,
                dynamicType: dynamicType,
            ),
        )
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        return host.sizeThatFits(in: CGSize(width: width, height: proposal))
    }
}

private struct AppleComposerFitHost: View {
    var style: ComposerStyle
    var focused: Bool
    var expanded: Bool
    var dynamicType: DynamicTypeSize
    @State private var text = ""
    @State private var focus: Bool
    @State private var expand: Bool
    @State private var model = AppModel()
    @State private var onDevice = ComposerOnDeviceInput()

    init(style: ComposerStyle, focused: Bool, expanded: Bool, dynamicType: DynamicTypeSize) {
        self.style = style
        self.focused = focused
        self.expanded = expanded
        self.dynamicType = dynamicType
        _focus = State(initialValue: focused)
        _expand = State(initialValue: expanded)
    }

    var body: some View {
        ComposerView(
            sessionId: "apple-composer-fit",
            stats: nil,
            text: $text,
            focused: $focus,
            expanded: $expand,
            showingModel: .constant(false),
            showingContext: .constant(false),
            showingCommands: .constant(false),
            showingEnhance: .constant(false),
            showingPermission: .constant(false),
            onDevice: onDevice,
            onSent: { _ in },
        )
        .environment(model)
        .environment(\.composerStyleOverride, style)
        .environment(\.dynamicTypeSize, dynamicType)
        .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil, alignment: .top)
        .transaction { $0.disablesAnimations = true }
    }
}
