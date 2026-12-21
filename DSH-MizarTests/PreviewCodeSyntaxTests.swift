//
//  PreviewCodeSyntaxTests.swift
//  DSH-MizarTests
//
//  The source preview's colouring and the sheet around it.
//
//  Colour checks resolve the dynamic palette for light and dark and require the
//  styled text to keep every source character. The sheet, the text view, and
//  the conversation fence are pinned as source fragments, because the UI suite
//  looks those identifiers up by name. The four PNGs are written only when
//  MIZAR_PREVIEW_AUDIT_DIR is set; a normal run does not boot a scene.
//

import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite("Preview code syntax", .serialized)
@MainActor
struct PreviewCodeSyntaxTests {
    private static let swiftSample = """
    import SwiftUI

    /// Greets whoever opened this preview.
    struct Greeter {
        let name: String
        var visits: Int = 0

        /// Morning before noon, otherwise a plain hello.
        func greet() -> String {
            visits += 1
            let hour = 9
            if hour < 12 {
                return "Good morning, \\(name)"
            }
            return "Hello, \\(name) (#\\(visits))"
        }
    }

    @MainActor
    final class GreetingModel {
        private let greeter: Greeter
        var message: String = ""

        init(name: String) {
            greeter = Greeter(name: name)
        }

        func refresh() {
            message = greeter.greet()
        }
    }

    let model = GreetingModel(name: "Mizar")
    model.refresh()
    print(model.message)
    """

    private static let mixedSample = "let 星光 = \"你好🌙\" // 注释\n"

    @Test("styled source keeps every character and paints light and dark roles")
    func themePreservesTextAndPaintsRoles() {
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for sample in [Self.swiftSample, Self.mixedSample] {
            let dark = CodeSyntaxTheme.attributedNSString(for: sample, language: .swift, font: font)
            let light = CodeSyntaxTheme.attributedNSString(for: sample, language: .swift, font: font)
            #expect(!dark.string.isEmpty)
            #expect(dark.string == sample)
            #expect(light.string == sample)
            #expect(dark.length == (sample as NSString).length)

            let darkText = CodeSyntaxTheme.attributedString(
                for: sample,
                language: .swift,
                font: .system(size: 12, design: .monospaced),
                colorScheme: .dark,
            )
            let lightText = CodeSyntaxTheme.attributedString(
                for: sample,
                language: .swift,
                font: .system(size: 12, design: .monospaced),
                colorScheme: .light,
            )
            #expect(String(darkText.characters) == sample)
            #expect(String(lightText.characters) == sample)
        }

        let styled = CodeSyntaxTheme.attributedNSString(for: Self.swiftSample, language: .swift, font: font)
        expectPainted(
            styled,
            needle: "struct",
            kind: .keyword,
            dark: 0xFF7AB2,
            light: 0x9B2393,
        )
        expectPainted(
            styled,
            needle: "Greeter",
            kind: .type,
            dark: 0x6BDFFF,
            light: 0x3900A0,
        )
        expectPainted(
            styled,
            needle: "\"Good morning,",
            kind: .string,
            dark: 0xFF8170,
            light: 0xC41A16,
        )
        expectPainted(
            styled,
            needle: "/// Greets",
            kind: .comment,
            dark: 0x7F8C98,
            light: 0x5D6C79,
        )
        expectPainted(
            styled,
            needle: "9",
            kind: .number,
            dark: 0xD9C97C,
            light: 0x1C00CF,
        )
        expectPainted(
            styled,
            needle: "@MainActor",
            kind: .attribute,
            dark: 0xFFA14F,
            light: 0x643820,
        )
        expectPainted(
            styled,
            needle: "greet",
            kind: .function,
            dark: 0xB281EB,
            light: 0x326D74,
        )

        let swiftDark = CodeSyntaxTheme.attributedString(
            for: Self.swiftSample,
            language: .swift,
            font: .system(size: 12, design: .monospaced),
            colorScheme: .dark,
        )
        let swiftLight = CodeSyntaxTheme.attributedString(
            for: Self.swiftSample,
            language: .swift,
            font: .system(size: 12, design: .monospaced),
            colorScheme: .light,
        )
        let darkKeyword = foreground(of: "struct", in: swiftDark, source: Self.swiftSample)
        let lightKeyword = foreground(of: "struct", in: swiftLight, source: Self.swiftSample)
        #expect(darkKeyword != nil)
        #expect(lightKeyword != nil)
        #expect(darkKeyword != lightKeyword)

        let diff = "+added\n-removed\n@@ -1 +1 @@\n"
        let diffStyled = CodeSyntaxTheme.attributedNSString(for: diff, language: .diff, font: font)
        #expect(diffStyled.string == diff)
        let addition = resolvedColor(in: diffStyled, needle: "+added", style: .dark)
        let deletion = resolvedColor(in: diffStyled, needle: "-removed", style: .dark)
        let hunk = resolvedColor(in: diffStyled, needle: "@@", style: .dark)
        #expect(rgbClose(addition, UIColor.systemGreen.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))))
        #expect(rgbClose(deletion, UIColor.systemRed.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))))
        #expect(rgbClose(hunk, rgb(0x7DB6FF)))
        let lightAddition = resolvedColor(in: diffStyled, needle: "+added", style: .light)
        #expect(rgbClose(lightAddition, rgb(0x1B7F37)))
    }

    @Test("the preview sheet, source page, and message fence keep their contracts")
    func sourceContracts() throws {
        let sheet = try AppSourceContract.text(at: "DSH-Mizar/Views/Preview/PreviewSheet.swift")
        #expect(sheet.contains("NavigationStack"))
        #expect(sheet.contains(".scrollEdgeEffectStyle(.soft, for: .vertical)"))
        #expect(!sheet.contains("Divider()"))
        #expect(sheet.contains("if preview.current?.kind == .source"))
        try AppSourceContract.expectIdentifiers(
            ["preview.title", "preview.share", "preview.close", "preview.code.menu"],
            in: "DSH-Mizar/Views/Preview/PreviewSheet.swift",
        )
        for identifier in [
            "preview.loading",
            "preview.failed",
            "preview.locked",
            "preview.empty",
            "preview.unsupported",
            "preview.cachedNote",
            "preview.retry",
            "preview.share.error",
        ] {
            #expect(sheet.contains(identifier))
        }

        try AppSourceContract.expectFragments(
            [
                "isFindInteractionEnabled = true",
                "accessibilityIdentifier = \"preview.code\"",
                "topEdgeEffect.style = .soft",
                "CodeSyntaxHighlighter",
                ".ignoresSafeArea(.container, edges: [.top, .bottom])",
                "isDirectionalLockEnabled = true",
                "unwrappedContentWidth",
            ],
            in: "DSH-Mizar/Views/Preview/SourcePreview.swift",
        )
        let markdown = try AppSourceContract.text(at: "DSH-Mizar/Views/Preview/MarkdownPreview.swift")
        #expect(markdown.contains(".scrollEdgeEffectStyle(.soft, for: .vertical)"))
        #expect(markdown.contains(".containerRelativeFrame(.horizontal)"))
        #expect(markdown.contains("preview.markdown"))
        let pdf = try AppSourceContract.text(at: "DSH-Mizar/Views/Preview/PDFPreview.swift")
        #expect(pdf.contains("topEdgeEffect.style = .soft"))
        #expect(pdf.contains("bottomEdgeEffect.style = .soft"))
        #expect(pdf.contains(".ignoresSafeArea(.container, edges: [.top, .bottom])"))
        #expect(pdf.contains("preview.pdf"))

        let message = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/MarkdownMessage.swift")
        #expect(message.contains("CodeSyntaxTheme"))
        #expect(message.contains("CodeSyntaxHighlighter") || message.contains("CodeSyntaxTheme"))
        #expect(message.contains("allowsLinkTap"))
        #expect(message.contains(".scrollBounceBehavior(.basedOnSize, axes: .horizontal)"))

        let keys = [
            "\"Code options\"",
            "\"Find in file\"",
            "\"Copy code\"",
            "\"Code copied\"",
            "\"Wrap lines\"",
            "\"Don't wrap lines\"",
            "\"Showing the first 1 MB.\"",
            "\"Opened as %@\"",
            "\"1 line\"",
            "\"%lld lines\"",
        ]
        try AppSourceContract.expectFragments(keys, in: "DSH-Mizar/en.lproj/SidePlane.strings")
        try AppSourceContract.expectFragments(keys, in: "DSH-Mizar/zh-Hans.lproj/SidePlane.strings")
        let chinese = try AppSourceContract.text(at: "DSH-Mizar/zh-Hans.lproj/SidePlane.strings")
        #expect(chinese.contains("\"Code options\" = \"代码选项\""))
        #expect(chinese.contains("\"Find in file\" = \"在文件中查找\""))
        #expect(chinese.contains("\"%lld lines\" = \"%lld 行\""))
    }

    @Test("a link activates only from a settled finger, and a previewable file does not open until the action runs")
    func linkTapGuardAndCoordinatorTests() {
        #expect(!LinkTapGuard.allowsActivation(
            beganWhileScrolling: true,
            currentlyScrolling: false,
            touchMovement: 0,
            scrollOffsetDrift: 0,
            timeSinceScrollEnded: nil,
        ))
        #expect(!LinkTapGuard.allowsActivation(
            beganWhileScrolling: false,
            currentlyScrolling: true,
            touchMovement: 0,
            scrollOffsetDrift: 0,
            timeSinceScrollEnded: nil,
        ))
        #expect(!LinkTapGuard.allowsActivation(
            beganWhileScrolling: false,
            currentlyScrolling: false,
            touchMovement: LinkTapGuard.maxTapMovement + 0.5,
            scrollOffsetDrift: 0,
            timeSinceScrollEnded: nil,
        ))
        #expect(!LinkTapGuard.allowsActivation(
            beganWhileScrolling: false,
            currentlyScrolling: false,
            touchMovement: 0,
            scrollOffsetDrift: LinkTapGuard.maxScrollDrift + 0.5,
            timeSinceScrollEnded: nil,
        ))
        #expect(!LinkTapGuard.allowsActivation(
            beganWhileScrolling: false,
            currentlyScrolling: false,
            touchMovement: 0,
            scrollOffsetDrift: 0,
            timeSinceScrollEnded: LinkTapGuard.scrollCooldown - 0.01,
        ))
        #expect(LinkTapGuard.allowsActivation(
            beganWhileScrolling: false,
            currentlyScrolling: false,
            touchMovement: 0,
            scrollOffsetDrift: 0,
            timeSinceScrollEnded: nil,
        ))
        #expect(LinkTapGuard.allowsActivation(
            beganWhileScrolling: false,
            currentlyScrolling: false,
            touchMovement: LinkTapGuard.maxTapMovement,
            scrollOffsetDrift: LinkTapGuard.maxScrollDrift,
            timeSinceScrollEnded: LinkTapGuard.scrollCooldown,
        ))

        let notes = URL(fileURLWithPath: "/tmp/docs/notes.md")
        let archive = URL(fileURLWithPath: "/tmp/archive.zip")
        let textView = PassiveSelectableTextView()
        let activity = ConversationScrollActivity()
        textView.scrollActivity = activity
        let coordinator = SelectableTextView.Coordinator()
        var opened: [String] = []
        coordinator.openDeliveredFile = { opened.append($0) }
        let fallback = UIAction { _ in }
        let menu = UIMenu(title: "", children: [])

        let previewAction = coordinator.primaryAction(for: notes, in: textView, defaultAction: fallback)
        #expect(previewAction != nil)
        #expect(opened.isEmpty)
        #expect(coordinator.menuConfiguration(for: notes, in: textView, defaultMenu: menu) == nil)

        previewAction?.performWithSender(nil, target: nil)
        #expect(opened == ["/tmp/docs/notes.md"])

        opened = []
        activity.isScrolling = true
        previewAction?.performWithSender(nil, target: nil)
        #expect(opened.isEmpty)

        activity.isScrolling = false
        #expect(coordinator.primaryAction(for: archive, in: textView, defaultAction: fallback) == nil)
        #expect(coordinator.menuConfiguration(for: archive, in: textView, defaultMenu: menu) != nil)
        activity.isScrolling = true
        #expect(coordinator.menuConfiguration(for: archive, in: textView, defaultMenu: menu) == nil)
    }

    @Test("unwrapped source scrolls sideways and keeps line numbers in the gutter")
    func sourceTextViewHorizontalScrollAndStickyGutter() {
        let view = CodeSourceTextView()
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 700)
        let line = String(repeating: "M", count: 220)
        let text = "\(line)\nshort\nthird\nfourth"
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let styled = NSAttributedString(string: text, attributes: [.font: font])
        view.show(text: styled, lineCount: 4)
        view.setWrap(false)
        view.layoutIfNeeded()
        #expect(view.contentSize.width > view.bounds.width + 100)
        #expect(view.showsHorizontalScrollIndicator)
        view.setContentOffset(CGPoint(x: 200, y: 0), animated: false)
        #expect(view.gutter.frame.origin.x == 200)
        #expect(view.gutter.frame.height == 700)
        view.setWrap(true)
        #expect(!view.showsHorizontalScrollIndicator)
        #expect(view.contentOffset.x == 0)
    }

    @Test("a markdown page lets a wide table and an unwrapped fence scroll sideways")
    func markdownPreviewHorizontalScrollForWideTableAndCode() async throws {
        let wrapKey = MizarSettings.wrapCodeBlocksKey
        let previousWrap = UserDefaults.standard.object(forKey: wrapKey)
        UserDefaults.standard.set(false, forKey: wrapKey)
        defer {
            if let previousWrap {
                UserDefaults.standard.set(previousWrap, forKey: wrapKey)
            } else {
                UserDefaults.standard.removeObject(forKey: wrapKey)
            }
        }

        let header = String(repeating: "H", count: 40)
        let wide = String(repeating: "W", count: 160)
        let source = """
        | \(header) | \(header) | \(header) |
        | --- | --- | --- |
        | one | two | three |

        ```
        \(wide)
        ```
        """
        let page = ScrollView {
            MarkdownBlocksView(blocks: MarkdownBlocks.parse(source))
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .containerRelativeFrame(.horizontal)
        }
        let size = CGSize(width: 393, height: 700)
        let controller = UIHostingController(rootView: page)
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        var nested: [UIScrollView] = []
        for _ in 0..<25 {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            var scrolls: [UIScrollView] = []
            collectScrollViews(in: window, into: &scrolls)
            let outer = scrolls.max { $0.bounds.height < $1.bounds.height }
            nested = scrolls.filter { $0 !== outer }
            if nested.contains(where: { $0.contentSize.width > $0.bounds.width + 40 }) {
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(
            nested.contains { $0.contentSize.width > $0.bounds.width + 40 },
            "nested scroll views: \(nested.map { "\($0.contentSize) in \($0.bounds.size)" })",
        )
    }

    @Test("renders preview audit frames when MIZAR_PREVIEW_AUDIT_DIR is set")
    func renderPreviewAuditIfRequested() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_PREVIEW_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }
        let directory = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("preview-code-syntax-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let swiftURL = folder.appendingPathComponent("Greeter.swift")
        let jsonURL = folder.appendingPathComponent("tools.json")
        try Data(Self.auditSwiftSource.utf8).write(to: swiftURL)
        try Data(Self.auditJSONSource.utf8).write(to: jsonURL)

        let page = CGSize(width: 390, height: 760)
        try await writeAuditPNG(
            SourcePreviewAudit(url: swiftURL, fileName: "Greeter.swift"),
            style: .dark,
            size: page,
            to: directory.appendingPathComponent("01-source-preview-dark.png"),
            requireCode: "struct",
        )
        try await writeAuditPNG(
            SourcePreviewAudit(url: swiftURL, fileName: "Greeter.swift"),
            style: .light,
            size: page,
            to: directory.appendingPathComponent("02-source-preview-light.png"),
            requireCode: "struct",
        )
        try await writeAuditPNG(
            SourcePreviewAudit(url: jsonURL, fileName: "tools.json"),
            style: .dark,
            size: page,
            to: directory.appendingPathComponent("03-source-preview-json-dark.png"),
            requireCode: "mizar-preview",
            scroll: true,
        )

        let wrapKey = MizarSettings.wrapCodeBlocksKey
        let previousWrap = UserDefaults.standard.object(forKey: wrapKey)
        UserDefaults.standard.set(true, forKey: wrapKey)
        defer {
            if let previousWrap {
                UserDefaults.standard.set(previousWrap, forKey: wrapKey)
            } else {
                UserDefaults.standard.removeObject(forKey: wrapKey)
            }
        }
        let answer = MarkdownBlocksView(blocks: MarkdownBlocks.parse(Self.auditMarkdown))
            .padding(16)
            .frame(width: 390, height: 560, alignment: .top)
            .background(Color(uiColor: .systemBackground))
        try await writeAuditPNG(
            answer,
            style: .dark,
            size: CGSize(width: 390, height: 560),
            to: directory.appendingPathComponent("04-markdown-codeblock-dark.png"),
            requireCode: nil,
        )
    }

    // MARK: - Colour

    private func expectPainted(
        _ styled: NSAttributedString,
        needle: String,
        kind: CodeTokenKind,
        dark: UInt32,
        light: UInt32,
    ) {
        let darkColor = resolvedColor(in: styled, needle: needle, style: .dark)
        let lightColor = resolvedColor(in: styled, needle: needle, style: .light)
        #expect(rgbClose(darkColor, rgb(dark)))
        #expect(rgbClose(lightColor, rgb(light)))
        let dynamic = CodeSyntaxTheme.uiColor(for: kind)
        #expect(rgbClose(darkColor, dynamic.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))))
        #expect(rgbClose(lightColor, dynamic.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))))
    }

    private func resolvedColor(in styled: NSAttributedString, needle: String, style: UIUserInterfaceStyle) -> UIColor {
        let ns = styled.string as NSString
        let range = ns.range(of: needle)
        #expect(range.location != NSNotFound, "\(needle)")
        guard range.location != NSNotFound else { return .clear }
        var found: UIColor = .clear
        styled.enumerateAttribute(.foregroundColor, in: range) { value, _, _ in
            if let color = value as? UIColor { found = color }
        }
        return found.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    private func foreground(of needle: String, in text: AttributedString, source: String) -> Color? {
        guard let range = source.range(of: needle),
              let start = AttributedString.Index(range.lowerBound, within: text),
              let end = AttributedString.Index(range.upperBound, within: text)
        else { return nil }
        return text[start..<end].foregroundColor
    }

    private func rgb(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1,
        )
    }

    private func rgbClose(_ lhs: UIColor, _ rhs: UIColor) -> Bool {
        func parts(_ color: UIColor) -> (CGFloat, CGFloat, CGFloat, CGFloat)? {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
            return (r, g, b, a)
        }
        guard let left = parts(lhs), let right = parts(rhs) else { return false }
        return abs(left.0 - right.0) < 0.02
            && abs(left.1 - right.1) < 0.02
            && abs(left.2 - right.2) < 0.02
            && abs(left.3 - right.3) < 0.02
    }

    // MARK: - Audit frames

    /// Thirty-five lines, so the navigation subtitle and the gutter agree.
    private static let auditSwiftSource: String = {
        let lines = swiftSample.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count == 35 { return lines.joined(separator: "\n") }
        if lines.count > 35 { return lines.prefix(35).joined(separator: "\n") }
        let padded = lines + (lines.count..<35).map { "// line \($0 + 1)" }
        return padded.joined(separator: "\n")
    }()

    /// Long enough that a phone page can scroll a few lines under the bar.
    private static let auditJSONSource: String = {
        var lines = [
            "{",
            "  \"name\": \"mizar-preview\",",
            "  \"private\": true,",
            "  \"version\": \"1.0.0\",",
            "  \"tools\": [",
        ]
        for index in 1...48 {
            let comma = index == 48 ? "" : ","
            let ok = index.isMultiple(of: 2) ? "true" : "false"
            lines.append("    { \"id\": \(index), \"title\": \"step-\(index)\", \"ok\": \(ok) }\(comma)")
        }
        lines.append("  ],")
        lines.append("  \"note\": null")
        lines.append("}")
        return lines.joined(separator: "\n")
    }()

    private static let auditMarkdown = """
    A conversation answer with two highlighted fences.

    ```swift
    func greet(name: String) -> String {
        "Hello, \\(name)"
    }
    ```

    The same idea in Rust:

    ```rust
    fn take(x: &str) -> &str {
        x
    }
    ```
    """

    private func writeAuditPNG<V: View>(
        _ view: V,
        style: UIUserInterfaceStyle,
        size: CGSize,
        to url: URL,
        requireCode needle: String?,
        scroll: Bool = false,
    ) async throws {
        let scheme: ColorScheme = style == .dark ? .dark : .light
        let controller = UIHostingController(rootView: view.environment(\.colorScheme, scheme))
        controller.overrideUserInterfaceStyle = style
        controller.view.backgroundColor = .systemBackground
        controller.view.frame = CGRect(origin: .zero, size: size)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        if let needle {
            let textView = try await waitForPreviewCode(in: window, containing: needle)
            expectSyntaxColor(in: textView)
            if scroll {
                textView.layoutIfNeeded()
                let room = textView.contentSize.height - textView.bounds.height
                guard room > 80 else {
                    throw AuditFailure(description: "JSON preview contentSize \(textView.contentSize) did not scroll inside \(textView.bounds).")
                }
                textView.setContentOffset(CGPoint(x: 0, y: min(180, room)), animated: false)
                textView.layoutIfNeeded()
            }
        } else {
            try await Task.sleep(for: .milliseconds(300))
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 3
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        let data = try #require(image.pngData(), "Could not encode \(url.lastPathComponent)")
        try data.write(to: url, options: .atomic)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    private func waitForPreviewCode(in root: UIView, containing needle: String) async throws -> UITextView {
        for _ in 0..<50 {
            root.setNeedsLayout()
            root.layoutIfNeeded()
            if let textView = findPreviewCode(in: root),
               textView.attributedText.length > 0,
               textView.attributedText.string.contains(needle) {
                return textView
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw AuditFailure(description: "preview.code never showed \"\(needle)\". The source page did not finish loading.")
    }

    private func collectScrollViews(in view: UIView, into result: inout [UIScrollView]) {
        if let scroll = view as? UIScrollView {
            result.append(scroll)
        }
        for child in view.subviews {
            collectScrollViews(in: child, into: &result)
        }
    }

    private func findPreviewCode(in view: UIView) -> UITextView? {
        if let text = view as? UITextView, text.accessibilityIdentifier == "preview.code" {
            return text
        }
        for child in view.subviews {
            if let found = findPreviewCode(in: child) { return found }
        }
        return nil
    }

    private func expectSyntaxColor(in textView: UITextView) {
        let traits = textView.traitCollection
        let label = UIColor.label.resolvedColor(with: traits)
        var sawSyntax = false
        textView.attributedText.enumerateAttribute(
            .foregroundColor,
            in: NSRange(location: 0, length: textView.attributedText.length),
        ) { value, _, stop in
            guard let color = (value as? UIColor)?.resolvedColor(with: traits) else { return }
            if !rgbClose(color, label) {
                sawSyntax = true
                stop.pointee = true
            }
        }
        #expect(sawSyntax, "preview.code drew the source without a syntax colour")
    }
}

/// The chrome around a real source page: the same bar the sheet uses, without
/// the preview centre the sheet owns.
private struct SourcePreviewAudit: View {
    let url: URL
    let fileName: String
    @State private var metadata: SourcePreviewMetadata?

    var body: some View {
        NavigationStack {
            SourcePreview(url: url, fileName: fileName, onMetadata: { metadata = $0 })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.paneBackground)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {} label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("preview.share")
                    }
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(fileName)
                                .font(.headline)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .accessibilityIdentifier("preview.title")
                            if let metadata {
                                let count = metadata.lineCount == 1
                                    ? "1 line"
                                    : "\(metadata.lineCount) lines"
                                Text(verbatim: "\(metadata.language.displayName) · \(count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("preview.source.caption")
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Find in file", systemImage: "magnifyingglass") {}
                            Button("Copy code", systemImage: "doc.on.doc") {}
                            Button("Wrap lines", systemImage: "arrow.turn.down.left") {}
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityIdentifier("preview.code.menu")
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
        }
        .background(Theme.paneBackground)
    }
}

private struct AuditFailure: Error, CustomStringConvertible {
    let description: String
}
