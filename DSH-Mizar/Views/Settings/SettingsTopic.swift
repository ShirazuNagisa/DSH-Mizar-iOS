//
//  SettingsTopic.swift
//  DSH-Mizar
//
//  The settings directory: one case per shelf, in the order the shelves are
//  read on screen.
//
//  Apple Design draws that order as four groups. Classic draws the same order
//  as one list. The cases are the order either way, so a banner, a test and
//  the screen cannot disagree about which shelf comes first. Appearance stays
//  first because it is how the operator gets back to the other look.
//
//  Every case owns its title, its one-line summary, its symbol and the words
//  a search box can match in either language. The directory row and the page
//  it opens cannot disagree about what the shelf is called.
//

import MizarKit
import SwiftUI

/// One shelf of the settings screen.
enum SettingsTopic: String, CaseIterable, Identifiable {
    case appearance
    case notifications
    case sending
    case server
    case transfer
    case localAgent
    case files
    case logs
    case community
    case about

    var id: String { rawValue }

    /// Apple Design's four groups, in directory order.
    ///
    /// Flattening them is ``allCases``. Classic ignores the grouping and draws
    /// the cases as one section; the groups are only how the native page
    /// separates peers that answer different questions.
    static let appleGroups: [[SettingsTopic]] = [
        [.appearance, .notifications, .sending],
        [.server, .transfer, .localAgent],
        [.files, .logs],
        [.community, .about],
    ]

    /// The groups that survive a search, dropping any group that goes empty.
    static func filteredGroups(matching query: String) -> [[SettingsTopic]] {
        appleGroups.compactMap { group in
            let matched = group.filter { $0.matches(query) }
            return matched.isEmpty ? nil : matched
        }
    }

    /// What the directory row and the page's title bar both say.
    var title: LocalizedStringKey { LocalizedStringKey(stringLiteral: englishTitle) }

    /// What is on the shelf, in one line, for the classic directory.
    var summary: LocalizedStringKey { LocalizedStringKey(stringLiteral: englishSummary) }

    /// The one or two sentences under the Apple Design feature mark.
    var featureBlurb: LocalizedStringKey { LocalizedStringKey(stringLiteral: englishBlurb) }

    /// Its symbol in the directory badge.
    var symbol: String {
        switch self {
        case .appearance: "paintbrush"
        case .notifications: "bell.badge"
        case .sending: "paperplane"
        case .server: "server.rack"
        case .transfer: "network"
        case .localAgent: "cpu"
        case .files: "externaldrive"
        case .logs: "text.alignleft"
        case .community: "person.2"
        case .about: "info.circle"
        }
    }

    /// The badge's fill. Neighbours in a group take different colours, the
    /// way the system Settings list does.
    var badgeTint: Color {
        switch self {
        case .appearance: .blue
        case .notifications: .red
        case .sending: .orange
        case .server: .indigo
        case .transfer: .green
        case .localAgent: .purple
        case .files: .cyan
        case .logs: .gray
        case .community: .pink
        case .about: Color(red: 0.45, green: 0.48, blue: 0.54)
        }
    }

    /// The page behind the row.
    ///
    /// `@MainActor` because the page it builds is a view, and every view's
    /// initializer is main-actor-isolated: the directory is drawn on the main
    /// actor, and this is called from that draw.
    ///
    /// - Parameters:
    ///   - onDone: closes the settings sheet, handed down so every page can
    ///     offer the same way out.
    ///   - animationToken: restarts the About hero's one-shot assembly when
    ///     the sheet is presented again.
    /// - Returns: the topic's screen.
    @MainActor
    @ViewBuilder
    func page(onDone: (() -> Void)?, animationToken: Int = 0) -> some View {
        pageBody(onDone: onDone, animationToken: animationToken)
            // The shelf's identity, for the tests (and for a banner that opens
            // one): the title is localized, the id is not.
            .accessibilityIdentifier("settings.page.\(rawValue)")
    }

    /// The page itself, without the wrapper the identifier needs.
    @MainActor
    @ViewBuilder
    private func pageBody(onDone: (() -> Void)?, animationToken: Int) -> some View {
        switch self {
        case .appearance: AppearanceSettingsView(onDone: onDone)
        case .notifications: NotificationsSettingsView(onDone: onDone)
        case .sending: SendingSettingsView(onDone: onDone)
        case .server: ServerSettingsView(onDone: onDone)
        case .transfer: TransferSettingsView(onDone: onDone)
        case .localAgent: LocalAgentSettingsView(onDone: onDone)
        case .files: FilesSettingsView(onDone: onDone)
        case .community: CommunitySettingsView(onDone: onDone)
        case .logs: LogsSettingsView(onDone: onDone)
        case .about: AboutSettingsView(onDone: onDone, animationToken: animationToken)
        }
    }

    /// Whether this shelf should stay on screen for a search box.
    ///
    /// An empty or blank query matches everything, so the directory can call
    /// this without a separate "is the box empty" branch in the test. Matching
    /// is case-insensitive and covers the English title, the Chinese title,
    /// both summaries, and a few words an operator would actually type.
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return true }
        return searchFields.contains { field in
            field.range(
                of: needle,
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            ) != nil
        }
    }

    /// The trailing value on an Apple Design directory row.
    func statusLabel(in context: SettingsStatusContext) -> SettingsStatusLabel {
        switch self {
        case .appearance:
            context.style == .classic ? .classic : .appleDesign
        case .notifications:
            if context.enabledNotifications <= 0 { .off }
            else if context.notificationCount > 0, context.enabledNotifications >= context.notificationCount { .on }
            else { .partial }
        case .sending:
            context.guidedSend ? .guided : .queued
        case .server:
            context.selfHosted ? .selfHosted : .official
        case .transfer:
            switch (context.localNetworkFirst, context.directConnection) {
            case (true, true): .lanAndP2P
            case (true, false): .lanFirst
            case (false, true): .p2p
            case (false, false): .relay
            }
        case .localAgent:
            context.localAgentInUse ? .inUse : .off
        case .files, .logs, .community, .about:
            .empty
        }
    }

    // MARK: - Search corpus

    /// English catalogue key. Also what an English search box matches.
    private var englishTitle: String {
        switch self {
        case .appearance: "Appearance"
        case .notifications: "Notifications & Live Activity"
        case .sending: "Sending Preferences"
        case .server: "Server"
        case .transfer: "Transfer"
        case .localAgent: "On-Device Agent (Experimental)"
        case .files: "Files & Cache"
        case .logs: "Logs"
        case .community: "Community"
        case .about: "About & More"
        }
    }

    private var chineseTitle: String {
        switch self {
        case .appearance: "外观"
        case .notifications: "通知与实时活动"
        case .sending: "消息发送偏好"
        case .server: "服务器"
        case .transfer: "传输"
        case .localAgent: "本地 Agent（实验性）"
        case .files: "本地文件与缓存"
        case .logs: "日志"
        case .community: "社区"
        case .about: "关于与更多"
        }
    }

    private var englishSummary: String {
        switch self {
        case .appearance: "Apple Design or Classic for the conversation and sidebar."
        case .notifications: "Notification kinds and the Live Activity."
        case .sending: "Sending, gestures, and haptic feedback."
        case .server: "The official relay, or a server you run yourself."
        case .transfer: "Local network first, and the P2P direct connection."
        case .localAgent: "Model configuration, and the sessions it keeps on this phone."
        case .files: "Previewed files, the file cache, and the local session data."
        case .logs: "Export a diagnostic log for one problem."
        case .community: "The project's website and the feedback group."
        case .about: "Version, source code, credits and the developer tools."
        }
    }

    private var chineseSummary: String {
        switch self {
        case .appearance: "会话页与左侧栏使用 Apple Design 或经典风格。"
        case .notifications: "通知类型与实时活动。"
        case .sending: "消息发送、手势与触感反馈。"
        case .server: "官方中继服务器，或你自己搭建的服务器。"
        case .transfer: "局域网优先与 P2P 直连。"
        case .localAgent: "模型配置，以及它在这台手机上保存的会话。"
        case .files: "预览过的文件、文件缓存与本地会话数据。"
        case .logs: "导出一次问题的诊断日志。"
        case .community: "项目网站与反馈群。"
        case .about: "版本、源代码、鸣谢与开发者工具。"
        }
    }

    private var englishBlurb: String {
        switch self {
        case .appearance: "Choose the style for the conversation view and sidebar."
        case .notifications: "Notifications and the Live Activity."
        case .sending: "Sending behavior, gestures, and haptic feedback."
        case .server: "The official relay, or a server you run."
        case .transfer: "Local network first, with an optional direct path."
        case .localAgent: "The agent on this phone, only while the app is open."
        case .files: "Cached files and the conversations kept on this phone."
        case .logs: "One diagnostic log for a single problem."
        case .community: "The project site and the feedback group."
        case .about: "Version, source, credits and the developer tools."
        }
    }

    private var keywords: [String] {
        switch self {
        case .appearance:
            [
                "interface style", "界面风格", "composer", "输入框",
                "apple design", "classic", "经典", "liquid glass", "液态玻璃", "外观",
                "theme", "主题", "dark", "light", "深色", "浅色", "自动", "颜色",
                "accent", "强调色", "color", "reading", "font", "text size", "阅读",
                "字号", "字体", "大小", "换行", "code", "typewriter", "打字", "动画",
            ]
        case .notifications:
            [
                "notifications", "通知", "live activity", "实时活动", "bell",
                "agent", "Agent", "按 agent", "filter", "过滤", "keyword", "关键词",
                "mute", "静音", "sensitive", "敏感", "内容", "content",
            ]
        case .sending:
            [
                "sending", "发送", "guided", "引导", "queue", "排队", "prompt", "增强",
                "voice", "语音", "语音输入", "dictation", "dictate", "听写",
                "gesture", "手势", "swipe", "左右滑", "侧栏", "sidebar", "drawer",
                "keyboard", "键盘", "focus", "自动聚焦",
                "haptics", "触感", "交互",
            ]
        case .server:
            ["server", "服务器", "official", "官方", "self-hosted", "自建", "relay", "中继"]
        case .transfer:
            [
                "transfer", "传输", "lan", "局域网", "p2p", "wifi", "direct", "直连",
                "route", "路径", "relay", "中继",
            ]
        case .localAgent:
            ["on-device", "本机", "本地", "agent", "model", "模型", "experimental", "实验"]
        case .files:
            [
                "files", "文件", "cache", "缓存", "session", "会话", "rebuild", "重建",
                "storage", "储存", "存储", "space", "空间", "clear", "清理", "占用",
            ]
        case .logs:
            ["logs", "日志", "export", "导出", "diagnostic", "诊断"]
        case .community:
            ["community", "社区", "website", "网站", "qq", "群"]
        case .about:
            ["about", "关于", "version", "版本", "credits", "鸣谢", "source", "源代码", "developer", "开发者"]
        }
    }

    private var searchFields: [String] {
        [englishTitle, chineseTitle, englishSummary, chineseSummary, englishBlurb] + keywords
    }
}

// MARK: - Directory status

/// What the directory needs in order to write a trailing value, without the
/// view having to know each shelf's storage.
struct SettingsStatusContext: Equatable, Sendable {
    var style: ComposerStyle
    var enabledNotifications: Int
    var notificationCount: Int
    var guidedSend: Bool
    var selfHosted: Bool
    var localNetworkFirst: Bool
    var directConnection: Bool
    var localAgentInUse: Bool
}

/// The trailing word on an Apple Design directory row.
enum SettingsStatusLabel: Equatable, Sendable {
    case appleDesign
    case classic
    case on
    case off
    case partial
    case guided
    case queued
    case official
    case selfHosted
    case lanFirst
    case lanAndP2P
    case p2p
    case relay
    case inUse
    case empty

    /// The localized word. Empty draws no trailing text.
    var text: String {
        switch self {
        case .appleDesign: String(localized: "Apple Design")
        case .classic: String(localized: "Classic")
        case .on: String(localized: "On")
        case .off: String(localized: "Off")
        case .partial: String(localized: "Partial")
        case .guided: String(localized: "Guided")
        case .queued: String(localized: "Queued")
        case .official: String(localized: "Official")
        case .selfHosted: String(localized: "Self-hosted")
        case .lanFirst: String(localized: "Local network first")
        case .lanAndP2P: String(localized: "LAN first · P2P")
        case .p2p: String(localized: "P2P")
        case .relay: String(localized: "Relay")
        case .inUse: String(localized: "In use")
        case .empty: ""
        }
    }
}

/// One classic directory row: the shelf's symbol, its name, and one line about it.
struct SettingsTopicRow: View {
    let topic: SettingsTopic

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: topic.symbol)
                .font(.body)
                .foregroundStyle(Theme.accentText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(topic.title)
                    .foregroundStyle(Theme.accentText)
                Text(topic.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

/// One Apple Design directory row: a colour badge, the name, and the live value.
struct SettingsDirectoryRow: View {
    let topic: SettingsTopic
    let status: String

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(systemImage: topic.symbol, tint: topic.badgeTint, size: 29)
            Text(topic.title)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if !status.isEmpty {
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Where a server-sent banner's button goes.
///
/// The relay names a settings page by the shelf's own id. `account` is the one
/// that is not a shelf -- it is the row above the directory -- so it opens the
/// directory and stops there. A name this build does not know never reaches
/// here: the banner hides a button it cannot place.
extension AnnouncementTarget {
    /// The shelf to push, or `nil` for the directory itself.
    var settingsTopic: SettingsTopic? {
        switch self {
        case .account: nil
        case .notifications: .notifications
        case .sending: .sending
        case .server: .server
        case .transfer: .transfer
        case .localAgent: .localAgent
        case .files: .files
        case .community: .community
        case .logs: .logs
        case .about: .about
        }
    }
}
