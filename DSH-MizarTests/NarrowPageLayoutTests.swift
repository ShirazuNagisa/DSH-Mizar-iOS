//
//  NarrowPageLayoutTests.swift
//  DSH-MizarTests
//
//  A 320-point phone at the largest accessibility size still has to lay the
//  home page and the Appearance shelf out. The root is finite: it fills that
//  phone and does not take an unbounded measurement as its height.
//
//  `HomeView` only reads the model and installs `HomePage`. The page is what
//  has the type, the margins and the cards, so the narrow measurement hosts
//  `HomePage` directly. `AppearanceSettingsView` is the shelf itself.
//

import MizarKit
import SwiftUI
import UIKit
import Testing
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct NarrowPageLayoutTests {
    @Test(arguments: [DynamicTypeSize.large, DynamicTypeSize.accessibility5])
    func homeAndAppearanceFitA320PointPhone(_ size: DynamicTypeSize) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
        )
        try await expectFinite(
            "home",
            dynamicType: size,
            scene: scene,
            root: NavigationStack { homePage },
        )
        try await expectFinite(
            "appearance",
            dynamicType: size,
            scene: scene,
            root: NavigationStack { AppearanceSettingsView() },
        )
        let model = AppModel(conversations: InMemoryConversationCache())
        try await expectFinite(
            "home-view",
            dynamicType: size,
            scene: scene,
            root: NavigationStack { HomeView().environment(model) },
        )
        let card = UIHostingController(
            rootView: HomeYearCard(overview: year, loading: false, span: 53)
                .environment(\.dynamicTypeSize, size),
        )
        let cardFit = card.sizeThatFits(in: CGSize(width: 320, height: 10_000))
        #expect(cardFit.width.isFinite && cardFit.width > 0 && cardFit.width <= 320)
        #expect(cardFit.height.isFinite && cardFit.height > 80 && cardFit.height < 2_000)

        let previousStyle = UserDefaults.standard.string(forKey: ComposerStyle.storageKey)
        defer {
            if let previousStyle {
                UserDefaults.standard.set(previousStyle, forKey: ComposerStyle.storageKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ComposerStyle.storageKey)
            }
        }
        for style in ComposerStyle.allCases {
            UserDefaults.standard.set(style.rawValue, forKey: ComposerStyle.storageKey)
            try await expectFinite(
                "settings-\(style.rawValue)",
                dynamicType: size,
                scene: scene,
                root: NavigationStack { SettingsView().environment(model) },
            )
            try await expectFinite(
                "appearance-style-\(style.rawValue)",
                dynamicType: size,
                scene: scene,
                root: NavigationStack { AppearanceSettingsView() },
            )
        }

        let pictures = UIHostingController(
            rootView: ComposerStyleProbe(selection: .appleDesign)
                .environment(\.dynamicTypeSize, size),
        )
        let pictureFit = pictures.sizeThatFits(in: CGSize(width: 320, height: 10_000))
        #expect(pictureFit.width.isFinite && pictureFit.width > 0 && pictureFit.width <= 320)
        #expect(pictureFit.height.isFinite && pictureFit.height > 40 && pictureFit.height < 800)
    }

    private func expectFinite<V: View>(
        _ name: String,
        dynamicType: DynamicTypeSize,
        scene: UIWindowScene,
        root: V,
    ) async throws {
        let controller = UIHostingController(
            rootView: root.environment(\.dynamicTypeSize, dynamicType),
        )
        let proposed = CGSize(width: 320, height: 10_000)
        let fitting = controller.sizeThatFits(in: proposed)
        #expect(fitting.width.isFinite && fitting.height.isFinite, "\(name) \(dynamicType) \(fitting)")
        #expect(fitting.width > 0 && fitting.width <= 320)
        #expect(fitting.height > 44 && fitting.height <= proposed.height)

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
        window.rootViewController = controller
        // Keep the window off the key-window slot so concurrent motion tests
        // (`ComposerLanguageSnapshotTests`) do not lose keyboard focus mid-sample.
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await Task.sleep(for: .milliseconds(400))
        controller.view.layoutIfNeeded()
        #expect(abs(controller.view.bounds.width - 320) <= 1)
        #expect(controller.view.bounds.height.isFinite)
        #expect(controller.view.bounds.height > 0)
        #expect(controller.view.bounds.height <= 568 + 1)

        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(image.size.width == 320)
        #expect(image.size.height == 568)
        #expect(inkPixels(of: image) > 80, "\(name) at \(dynamicType) painted \(inkPixels(of: image)) pixels")
    }

    private var homePage: some View {
        HomePage(
            computerName: "Workstation with a name long enough to scale",
            isPhone: false,
            updatedAt: Date(timeIntervalSince1970: 1_766_000_000),
            overview: year,
            loading: false,
            sessions: [
                session("claude:one", title: "A conversation title that stays on one line", cwd: "/work/DSH-Mizar"),
                session("codex:two", title: "Second", cwd: nil),
                session("opencode:three", title: "Third", cwd: "/work/notes"),
                session("grok:four", title: "Fourth", cwd: nil),
            ],
            titles: [:],
            fallbackEngine: .dsh,
            openSession: { _ in },
        )
    }

    private var year: UsageOverview {
        UsageOverview(sessions: 3, days: [
            UsageDay(
                date: "2026-12-14",
                messages: 20,
                inputTokens: 2_400,
                outputTokens: 600,
                hours: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 20],
                models: [ModelUsage(
                    model: "deepseek-v4.1-very-long-model-name",
                    messages: 20,
                    inputTokens: 2_400,
                    outputTokens: 600,
                )],
            ),
        ])
    }

    private func session(_ id: String, title: String, cwd: String?) -> SessionRow {
        SessionRow(
            sessionId: id,
            updatedAt: Date().timeIntervalSince1970 * 1000 - 180_000,
            running: false,
            blank: false,
            agentAvailable: true,
            cwd: cwd,
            title: title,
        )
    }
}

/// The two pictures, held the way the shelf holds them, without the `List`.
private struct ComposerStyleProbe: View {
    @State var selection: ComposerStyle

    var body: some View {
        ComposerStylePicker(selection: $selection)
            .padding(12)
    }
}

private func inkPixels(of image: UIImage) -> Int {
    guard let cg = image.cgImage else { return 0 }
    let width = cg.width
    let height = cg.height
    guard width > 0, height > 0 else { return 0 }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return false }
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return 0 }
    var ink = 0
    for index in stride(from: 0, to: bytes.count, by: 4) {
        if bytes[index] < 245 || bytes[index + 1] < 245 || bytes[index + 2] < 245 { ink += 1 }
    }
    return ink
}
