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

    @Test("Apple resting, focused, and expanded sizes hold at 320pt and at AX5")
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

        let expanded = fitted(.appleDesign, width: 320, focused: true, expanded: true, proposal: 640)
        #expect(expanded.height > 400, "expanded \(expanded)")
        #expect(expanded.width <= 320.5)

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
        let expand = try #require(chrome.range(of: "expand\n"))
        #expect(model.lowerBound < context.lowerBound)
        #expect(context.lowerBound < permission.lowerBound)
        #expect(permission.lowerBound < enhance.lowerBound)
        #expect(enhance.lowerBound < expand.lowerBound)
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
