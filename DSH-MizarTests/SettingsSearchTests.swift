//
//  SettingsSearchTests.swift
//  DSH-MizarTests
//
//  The Apple Design directory's search box, and the trailing values beside
//  its rows. Both are pure: a query either keeps a shelf or it does not, and
//  a status word follows the switches rather than the view that draws them.
//

import Testing
@testable import DSH_Mizar

@MainActor
struct SettingsSearchTests {
    @Test("an empty query keeps every shelf, in the four groups")
    func emptyQueryMatchesEverything() {
        for topic in SettingsTopic.allCases {
            #expect(topic.matches(""))
            #expect(topic.matches("   "))
        }
        #expect(SettingsTopic.filteredGroups(matching: "") == SettingsTopic.appleGroups)
        #expect(SettingsTopic.appleGroups.map { $0.map(\.rawValue) } == [
            ["appearance", "notifications", "sending"],
            ["server", "transfer", "localAgent"],
            ["files", "logs"],
            ["community", "about"],
        ])
        #expect(SettingsTopic.appleGroups.flatMap { $0 } == Array(SettingsTopic.allCases))
        #expect(SettingsTopic.allCases.first == .appearance)
    }

    @Test("search matches english, chinese, and keywords")
    func searchMatchesBothLanguages() {
        #expect(SettingsTopic.appearance.matches("Appearance"))
        #expect(SettingsTopic.appearance.matches("外观"))
        #expect(SettingsTopic.appearance.matches("界面风格"))
        #expect(SettingsTopic.appearance.matches("apple"))
        #expect(SettingsTopic.appearance.matches("经典"))
        #expect(SettingsTopic.appearance.matches("液态玻璃"))
        #expect(SettingsTopic.sending.matches("触感"))
        #expect(SettingsTopic.sending.matches("haptics"))
        #expect(SettingsTopic.sending.matches("手势"))
        #expect(SettingsTopic.sending.matches("交互"))
        #expect(!SettingsTopic.notifications.matches("触感"))
        #expect(!SettingsTopic.notifications.matches("haptics"))
        #expect(SettingsTopic.sending.matches("排队"))
        #expect(SettingsTopic.server.matches("自建"))
        #expect(SettingsTopic.transfer.matches("局域网"))
        #expect(SettingsTopic.localAgent.matches("本机"))
        #expect(SettingsTopic.files.matches("缓存"))
        #expect(SettingsTopic.logs.matches("导出"))
        #expect(SettingsTopic.community.matches("QQ"))
        #expect(SettingsTopic.about.matches("鸣谢"))
        #expect(SettingsTopic.allCases.filter { $0.matches("外观") } == [.appearance])
        #expect(SettingsTopic.filteredGroups(matching: "日志").flatMap { $0 } == [.logs])
        #expect(SettingsTopic.filteredGroups(matching: "zzzz-no-such-setting").isEmpty)
    }

    @Test("directory status follows the live switches")
    func statusLabels() {
        var context = SettingsStatusContext(
            style: .appleDesign,
            enabledNotifications: 4,
            notificationCount: 4,
            guidedSend: true,
            selfHosted: false,
            localNetworkFirst: true,
            directConnection: false,
            localAgentInUse: false,
        )
        #expect(SettingsTopic.appearance.statusLabel(in: context) == .appleDesign)
        context.style = .classic
        #expect(SettingsTopic.appearance.statusLabel(in: context) == .classic)
        #expect(SettingsTopic.notifications.statusLabel(in: context) == .on)
        context.enabledNotifications = 0
        #expect(SettingsTopic.notifications.statusLabel(in: context) == .off)
        context.enabledNotifications = 2
        #expect(SettingsTopic.notifications.statusLabel(in: context) == .partial)
        #expect(SettingsTopic.sending.statusLabel(in: context) == .guided)
        context.guidedSend = false
        #expect(SettingsTopic.sending.statusLabel(in: context) == .queued)
        #expect(SettingsTopic.server.statusLabel(in: context) == .official)
        context.selfHosted = true
        #expect(SettingsTopic.server.statusLabel(in: context) == .selfHosted)
        #expect(SettingsTopic.transfer.statusLabel(in: context) == .lanFirst)
        context.directConnection = true
        #expect(SettingsTopic.transfer.statusLabel(in: context) == .lanAndP2P)
        context.localNetworkFirst = false
        #expect(SettingsTopic.transfer.statusLabel(in: context) == .p2p)
        context.directConnection = false
        #expect(SettingsTopic.transfer.statusLabel(in: context) == .relay)
        #expect(SettingsTopic.localAgent.statusLabel(in: context) == .off)
        context.localAgentInUse = true
        #expect(SettingsTopic.localAgent.statusLabel(in: context) == .inUse)
        #expect(SettingsTopic.files.statusLabel(in: context) == .empty)
        #expect(SettingsTopic.logs.statusLabel(in: context) == .empty)
        #expect(SettingsTopic.community.statusLabel(in: context) == .empty)
        #expect(SettingsTopic.about.statusLabel(in: context) == .empty)
    }

    @Test("the stored style name is still the composer's key")
    func storageStaysCompatible() {
        #expect(AppDesignStyle.storageKey == ComposerStyle.storageKey)
        #expect(AppDesignStyle.storageKey == "mizar.composerStyle")
        #expect(AppDesignStyle.appleDesign == ComposerStyle.appleDesign)
        #expect(AppDesignStyle.classic == ComposerStyle.classic)
    }

    @Test("Apple settings search is a bottom liquid-glass capsule, not a top searchable bar")
    func searchCapsuleIsAtTheBottom() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Settings/SettingsView.swift")
        #expect(!source.contains(".searchable("))
        #expect(!source.contains(".scrollEdgeEffectStyle(.soft, for: .bottom)"))
        try AppSourceContract.expectFragments(
            [
                ".safeAreaBar(edge: .bottom, spacing: 0)",
                ".scrollDismissesKeyboard(.interactively)",
                "TextField(\"Search settings\", text: $query)",
                "magnifyingglass",
                ".font(.system(size: 16, weight: .medium))",
                "xmark.circle.fill",
                ".liquidCapsule(interactive: true)",
                ".frame(height: 48)",
                ".padding(.horizontal, 16)",
                "ContentUnavailableView.search(text: query)",
                "settings.search.field",
                "settings.search.clear",
                "settings.search.cancel",
                "Cancel search",
                "@FocusState private var searchFocused: Bool",
                ".focused($searchFocused)",
                "GlassEffectContainer(spacing: 10)",
                "HStack(spacing: 10)",
                ".padding(.horizontal, 20)",
                ".padding(.top, 6)",
                ".padding(.bottom, 10)",
                ".frame(width: 48, height: 48)",
                ".liquidSurface(in: Circle(), interactive: true)",
                "settings.topic.",
            ],
            in: "DSH-Mizar/Views/Settings/SettingsView.swift",
            describing: "the bottom Liquid Glass settings search",
        )
    }
}
