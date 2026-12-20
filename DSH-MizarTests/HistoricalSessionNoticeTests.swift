//
//  HistoricalSessionNoticeTests.swift
//  DSH-MizarTests
//
//  The read-only page's foot: a glass bar in the composer's place, no stale
//  composer controls, exact copy, and enough width at the narrow sizes.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct HistoricalSessionNoticeTests {
    @Test("a historical page drops the composer overlay and shows the floating notice")
    func historicalPageContract() throws {
        let session = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift",
        )
        #expect(session.contains("if composerStyle == .appleDesign, !isHistoricalSession"))
        #expect(session.contains("HistoricalSessionNotice()"))
        #expect(session.contains("appleBridge.anchors.clear()"))
        #expect(!session.contains("historicalStatsFooter"))
        #expect(!session.contains("historicalStatsLine"))

        let notice = try AppSourceContract.text(
            at: "DSH-Mizar/Views/Conversation/HistoricalSessionNotice.swift",
        )
        #expect(notice.contains("ConcentricRectangle("))
        #expect(notice.contains(".concentric(minimum: .fixed(Self.cornerRadius))"))
        #expect(notice.contains("isUniform: true"))
        #expect(notice.contains(".glassEffect("))
        #expect(notice.contains("Text(\"This session is archived and is now read-only.\")"))
        #expect(notice.contains(".allowsHitTesting(false)"))
        #expect(notice.contains(".accessibilityIdentifier(\"session.historicalStats\")"))
    }

    @Test("the archived notice carries the exact Chinese and English copy")
    func noticeLocalization() throws {
        let key = "This session is archived and is now read-only."
        let zh = try AppSourceContract.text(at: "DSH-Mizar/zh-Hans.lproj/Localizable.strings")
        let en = try AppSourceContract.text(at: "DSH-Mizar/en.lproj/Localizable.strings")
        #expect(zh.contains("\"\(key)\" = \"该会话已归档，目前只读\";"))
        #expect(en.contains("\"\(key)\" = \"\(key)\";"))
    }

    @Test("clearing composer anchors removes the stale plus and open-card geometry")
    func clearingAnchorsRemovesTheStalePlus() {
        let anchors = AppleComposerAnchorStore()
        anchors.updateFrame(.commands, CGRect(x: 12, y: 780, width: 44, height: 44))
        anchors.updateFrame(.model, CGRect(x: 180, y: 786, width: 92, height: 32))
        anchors.updateCardRect(CGRect(x: 12, y: 520, width: 300, height: 240))
        anchors.overlayReady = true
        #expect(anchors.frames[.commands] != nil)

        anchors.clear()

        #expect(anchors.frames.isEmpty)
        #expect(anchors.cardRect == .zero)
        #expect(!anchors.overlayReady)
        #expect(!anchors.handedOff(.commands))
    }

    @Test("the notice fits narrow phones and large accessibility text")
    func noticeFitsNarrowColumns() {
        let cases: [(CGFloat, DynamicTypeSize, UIContentSizeCategory)] = [
            (320, .large, .large),
            (402, .large, .large),
            (320, .accessibility5, .accessibilityExtraExtraExtraLarge),
        ]
        for (width, size, category) in cases {
            let host = UIHostingController(rootView: HistoricalSessionNotice()
                .environment(\.locale, Locale(identifier: "zh-Hans"))
                .environment(\.dynamicTypeSize, size))
            host.traitOverrides.preferredContentSizeCategory = category
            let fitting = host.sizeThatFits(in: CGSize(width: width, height: 10_000))
            #expect(fitting.width.isFinite && fitting.height.isFinite)
            #expect(fitting.width > 0 && fitting.width <= width + 0.5)
            #expect(fitting.height >= 53.5)
            #expect(fitting.height < 400)
        }
    }

    @Test("renders notice audit frames when MIZAR_HISTORICAL_NOTICE_AUDIT_DIR is set")
    func renderNoticeAuditIfRequested() async throws {
        guard let raw = ProcessInfo.processInfo.environment["MIZAR_HISTORICAL_NOTICE_AUDIT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return }
        let directory = URL(fileURLWithPath: raw, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let frames: [(String, UIUserInterfaceStyle, DynamicTypeSize)] = [
            ("dark", .dark, .large),
            ("light", .light, .large),
            ("dark-large-text", .dark, .accessibility3),
        ]
        for (name, style, typeSize) in frames {
            let scene = ZStack {
                Color(uiColor: .systemBackground)
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 18) {
                        Text("排查 iOS 端会话仍显示执行中")
                            .font(.headline)
                        Text("会话被归档后，手机保留本机缓存正文。这个页面只用于离线阅读，底部不再绘制输入框。")
                            .font(.body)
                            .foregroundStyle(.secondary)
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.secondary.opacity(0.12))
                            .frame(height: 140)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    Spacer()
                    HistoricalSessionNotice()
                }
                .padding(.bottom, 34)
            }
            .frame(width: 402, height: 874)
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .environment(\.dynamicTypeSize, typeSize)
            try await writeAuditPNG(
                scene,
                style: style,
                size: CGSize(width: 402, height: 874),
                scale: 3,
                to: directory.appendingPathComponent("historical-notice-\(name).png"),
            )
        }
    }

    private func writeAuditPNG<V: View>(
        _ view: V,
        style: UIUserInterfaceStyle,
        size: CGSize,
        scale: CGFloat,
        to url: URL,
    ) async throws {
        let controller = UIHostingController(rootView: view)
        controller.overrideUserInterfaceStyle = style
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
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
        try await Task.sleep(for: .milliseconds(250))
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        let data = try #require(image.pngData(), "Could not encode \(url.lastPathComponent)")
        try data.write(to: url, options: .atomic)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
