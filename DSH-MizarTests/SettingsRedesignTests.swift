//
//  SettingsRedesignTests.swift
//  DSH-MizarTests
//
//  Wave 3 of the Settings redesign: one persistent sheet across the style
//  switch, converged list proportions, live status card, enrichment of every
//  topic page, and the Commander's opt-in visual inspection exporter.
//

import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct SettingsRedesignTests {
    // MARK: - Persistent settings sheet

    @Test("the settings sheet lives above the design-style branch and is forwarded by Classic")
    func settingsSheetIsPersistentAcrossStyleToggle() throws {
        let sidebar = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/Sidebar.swift")
        let classicBranch = try #require(sidebar.range(of: "if designStyle == .classic"))
        let sheet = try #require(sidebar.range(of: ".sheet(item: $settingsSheet)"))
        #expect(
            classicBranch.lowerBound < sheet.lowerBound,
            "the settings sheet is still nested inside the style branch",
        )
        #expect(
            sidebar.components(separatedBy: ".sheet(item: $settingsSheet)").count == 2,
            "Sidebar should host exactly one persistent settings sheet",
        )
        #expect(sidebar.contains("onOpenSettings: { openSettingsSheet(topic: nil) }"))
        #expect(sidebar.contains("onOpenAccount: { openAccountSheet() }"))
        #expect(sidebar.contains(".onChange(of: model.settingsRequest, initial: true)"))

        let appleSidebar = try #require(sidebar.range(of: "private var appleSidebar"))
        let pinned = try #require(sidebar.range(of: "private var pinned"))
        let appleRegion = sidebar[appleSidebar.lowerBound..<pinned.lowerBound]
        #expect(
            !appleRegion.contains(".sheet(item: $settingsSheet)"),
            "appleSidebar still owns a second settings sheet",
        )

        let classic = try AppSourceContract.text(at: "DSH-Mizar/Views/Shell/ClassicSidebarChrome.swift")
        try AppSourceContract.expectFragments(
            [
                "var onOpenSettings: (() -> Void)?",
                "var onOpenAccount: (() -> Void)?",
                "if let onOpenSettings {",
                "onOpenSettings()",
                "if onOpenSettings == nil {",
                ".sheet(isPresented: $showingSettings)",
                "onOpenSettings: onOpenSettings",
                "onOpenAccount: onOpenAccount",
            ],
            in: "DSH-Mizar/Views/Shell/ClassicSidebarChrome.swift",
            describing: "the classic sidebar forwarding its settings sheet",
        )
        #expect(classic.contains("ClassicSidebarFooter("))
    }

    @Test("SettingsView keeps one stable NavigationStack root across the style switch")
    func settingsNavigationStackIsStable() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Settings/SettingsView.swift")
        try AppSourceContract.expectFragments(
            [
                "NavigationStack(path: $path)",
                ".navigationDestination(for: SettingsTopic.self)",
                ".appleSettingsListStyle(enabled: true)",
                "settings.account",
            ],
            in: "DSH-Mizar/Views/Settings/SettingsView.swift",
            describing: "the stable settings navigation stack",
        )
        #expect(!source.contains(".id(designStyle)"))
        #expect(
            !source.contains("appleStatusSection") && !source.contains("SettingsLiveStatusCard"),
            "the device-name status row is still on the Settings home",
        )
    }

    // MARK: - Narrow and accessibility layouts

    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func newSettingsComponentsFitA320PointPhone(_ size: DynamicTypeSize) {
        let breakdown = SettingsStorageBreakdown(
            previewBytes: 12_300_000,
            localAgentBytes: 48_000_000,
            sessionsBytes: 9_400_000,
            logsBytes: 1_200_000,
        )
        for scheme in [ColorScheme.light, .dark] {
            expectFits(
                "storage-bar-\(scheme)",
                SettingsStorageBar(breakdown: breakdown).padding(12),
                size: size,
                scheme: scheme,
            )
            expectFits(
                "theme-picker-\(scheme)",
                AppearanceThemePicker(selection: .constant(.system)).padding(12),
                size: size,
                scheme: scheme,
            )
            expectFits(
                "accent-picker-\(scheme)",
                AccentColorPicker(selection: .constant(.mizar)).padding(12),
                size: size,
                scheme: scheme,
            )
            expectFits(
                "content-filter-chips-\(scheme)",
                NotificationFilterChips(
                    keywords: ["Deploy", "secret-project", "very-long-keyword-name"],
                    onRemove: { _ in },
                )
                .padding(12),
                size: size,
                scheme: scheme,
            )
            for engine in AgentEngine.allCases {
                expectFits(
                    "agent-alert-\(engine.rawValue)-\(scheme)",
                    AgentNotificationRow(engine: engine, isOn: .constant(true))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8),
                    size: size,
                    scheme: scheme,
                )
            }
        }
    }

    // MARK: - Accent tint stability

    @Test("AppearanceTintModifier applies the tint without changing the root view type")
    func accentTintModifierStaysUnconditional() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Design/Theme.swift")
        try AppSourceContract.expectFragments(
            [
                "struct AppearanceTintModifier: ViewModifier",
                "content.tint(tint.color)",
            ],
            in: "DSH-Mizar/Design/Theme.swift",
            describing: "the unconditional accent tint modifier",
        )
        #expect(
            !source.contains("if let color = tint.color"),
            "AppearanceTintModifier still branches on the tint colour",
        )
    }

    // MARK: - Search

    @Test("new settings are searchable in Chinese and English")
    func newSettingsSearchKeywords() {
        for keyword in ["深色", "浅色", "强调色", "字号", "换行", "打字", "dark", "accent", "theme", "font"] {
            #expect(SettingsTopic.appearance.matches(keyword), "appearance missed \(keyword)")
        }
        for keyword in ["左右滑", "侧栏", "手势", "语音", "swipe", "gesture", "voice", "dictation"] {
            #expect(SettingsTopic.sending.matches(keyword), "sending missed \(keyword)")
        }
        for keyword in ["Agent", "过滤", "关键词", "filter", "keyword", "mute"] {
            #expect(SettingsTopic.notifications.matches(keyword), "notifications missed \(keyword)")
        }
        for keyword in ["储存", "storage", "空间", "space"] {
            #expect(SettingsTopic.files.matches(keyword), "files missed \(keyword)")
        }
        #expect(SettingsTopic.filteredGroups(matching: "深色").flatMap { $0 } == [.appearance])
        #expect(SettingsTopic.filteredGroups(matching: "语音").flatMap { $0 } == [.sending])
        #expect(SettingsTopic.filteredGroups(matching: "关键词").flatMap { $0 } == [.notifications])
        #expect(SettingsTopic.filteredGroups(matching: "储存").flatMap { $0 } == [.files])
    }

    // MARK: - Commander visual inspection exporter

    @Test("renders Wave 3 previews when MIZAR_EXPORT_SETTINGS_PREVIEWS=1")
    func renderWave3PreviewsForCommanderInspection() async throws {
        guard ProcessInfo.processInfo.environment["MIZAR_EXPORT_SETTINGS_PREVIEWS"] == "1" else {
            return
        }
        let outputDirectory = URL(
            fileURLWithPath: "/Users/shirazunagisa/.gemini/antigravity/brain/93c7dc0c-3971-4669-abb1-ce550f7c282f/scratch/wave3-previews",
            isDirectory: true,
        )
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let previousStyle = UserDefaults.standard.string(forKey: ComposerStyle.storageKey)
        UserDefaults.standard.set(ComposerStyle.appleDesign.rawValue, forKey: ComposerStyle.storageKey)
        defer {
            if let previousStyle {
                UserDefaults.standard.set(previousStyle, forKey: ComposerStyle.storageKey)
            } else {
                UserDefaults.standard.removeObject(forKey: ComposerStyle.storageKey)
            }
        }

        for scheme in [ColorScheme.light, .dark] {
            let model = makePreviewModel(scheme: scheme)
            let isDark = scheme == .dark

            let home = try await renderScreen(
                SettingsView().environment(model),
                height: 1_250,
                scheme: scheme,
            )
            try writePreview(
                home,
                named: "settings-home-\(isDark ? "dark" : "light").png",
                into: outputDirectory,
            )

            let appearance = try await renderScreen(
                NavigationStack { AppearanceSettingsView().environment(model) },
                height: 1_200,
                scheme: scheme,
            )
            try writePreview(
                appearance,
                named: "settings-appearance-\(isDark ? "dark" : "light").png",
                into: outputDirectory,
            )

            let serverLight = try await renderScreen(
                NavigationStack { ServerSettingsView().environment(model) },
                height: 520,
                scheme: scheme,
            )
            let paidLight = try await renderScreen(
                NavigationStack { MizarPaidDetailView() },
                height: 460,
                scheme: scheme,
            )
            try writePreview(
                combineVertically([serverLight, paidLight], scheme: scheme),
                named: "settings-server-paid-\(isDark ? "dark" : "light").png",
                into: outputDirectory,
            )

            guard isDark else { continue }

            let sending = try await renderScreen(
                NavigationStack { SendingSettingsView().environment(model) },
                height: 1_500,
                scheme: scheme,
            )
            try writePreview(sending, named: "settings-sending-dark.png", into: outputDirectory)

            let notifications = try await renderScreen(
                NavigationStack { NotificationsSettingsView().environment(model) },
                height: 1_650,
                scheme: scheme,
            )
            try writePreview(
                notifications,
                named: "settings-notifications-dark.png",
                into: outputDirectory,
            )

            let transfer = try await renderScreen(
                NavigationStack { TransferSettingsView().environment(model) },
                height: 560,
                scheme: scheme,
            )
            let files = try await renderScreen(
                NavigationStack {
                    FilesSettingsView()
                        .environment(model)
                        .environment(PreviewCenter())
                },
                height: 620,
                scheme: scheme,
            )
            let combined = combineVertically([transfer, files], scheme: scheme)
            try writePreview(
                combined,
                named: "settings-transfer-files-dark.png",
                into: outputDirectory,
            )
        }
    }

    // MARK: - Helpers

    private func expectFits(
        _ name: String,
        _ view: some View,
        width: CGFloat = 320,
        size: DynamicTypeSize,
        scheme: ColorScheme,
    ) {
        let host = UIHostingController(
            rootView: view
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, scheme),
        )
        host.safeAreaRegions = []
        let proposed = CGSize(width: width, height: 20_000)
        let fitting = host.sizeThatFits(in: proposed)
        let label = "\(name) \(size) \(fitting)"
        #expect(fitting.width.isFinite, "\(label): non-finite width")
        #expect(fitting.height.isFinite, "\(label): non-finite height")
        #expect(fitting.width > 0, "\(label): zero width")
        #expect(fitting.height > 0, "\(label): zero height")
        #expect(fitting.width <= width + 0.5, "\(label): width overflow")
        #expect(fitting.height < proposed.height, "\(label): unexpectedly tall")
    }

    private func makePreviewModel(scheme: ColorScheme) -> AppModel {
        let suite = "settings-redesign-preview-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(
            storage: UserDefaultsSettingsStorage(defaults: defaults),
        )
        let model = AppModel(
            conversations: InMemoryConversationCache(),
            settings: settings,
        )
        model.settings.values.appearanceTheme = scheme == .dark ? .dark : .light
        model.settings.values.wrapCodeBlocks = true
        model.settings.values.expandThinkingByDefault = true
        model.settings.values.notificationContentFilter = NotificationContentFilter(
            mode: .mutedKeywords,
            mutedKeywords: ["Deploy", "secret-project"],
        )
        model.settings.values.agentNotifications.set(false, for: "codex")
        return model
    }

    private func renderScreen(
        _ view: some View,
        height: CGFloat,
        scheme: ColorScheme,
    ) async throws -> UIImage {
        let scene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first,
        )
        let width: CGFloat = 390
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let style: UIUserInterfaceStyle = scheme == .dark ? .dark : .light
        let window = UIWindow(windowScene: scene)
        window.frame = bounds
        window.overrideUserInterfaceStyle = style
        let host = UIHostingController(
            rootView: view
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, .large),
        )
        host.overrideUserInterfaceStyle = style
        host.view.backgroundColor = .systemBackground
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        try await Task.sleep(for: .milliseconds(550))
        UIView.performWithoutAnimation {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        return renderer.image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
    }

    private func combineVertically(
        _ images: [UIImage],
        scheme: ColorScheme,
    ) -> UIImage {
        let width = images.map(\.size.width).max() ?? 390
        let height = images.reduce(0) { $0 + $1.size.height }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: height),
            format: format,
        )
        return renderer.image { context in
            let background: UIColor = scheme == .dark ? .systemBackground : .systemBackground
            context.cgContext.setFillColor(background.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var y: CGFloat = 0
            for image in images {
                image.draw(at: CGPoint(x: 0, y: y))
                y += image.size.height
            }
        }
    }

    private func writePreview(
        _ image: UIImage,
        named name: String,
        into directory: URL,
    ) throws {
        let url = directory.appendingPathComponent(name)
        let png = try #require(image.pngData(), "could not encode \(name)")
        try png.write(to: url, options: .atomic)
        let written = try #require(UIImage(contentsOfFile: url.path))
        let pixels = try #require(written.cgImage)
        #expect(pixels.width == 780, "\(name) is not 390pt @2x wide: \(pixels.width)")
        #expect(pixels.height > 400, "\(name) is unexpectedly short: \(pixels.height)")
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
