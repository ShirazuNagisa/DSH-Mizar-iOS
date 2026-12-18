//
//  AppleDesignPerfBenchmarkTests.swift
//  DSH-MizarTests
//
//  Opt-in (`MIZAR_RUN_120HZ_PERF=1`) real-device ProMotion 120Hz benchmark for
//  every refactored Apple Design frontend surface. Normal test runs skip in <1ms.
//

import Foundation
import MizarKit
import QuartzCore
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct AppleDesignPerfBenchmarkTests {
    @Test("measures real 120Hz frame cadence and CPU across all refactored Apple Design surfaces")
    func measureRefactoredSurfaces() async throws {
        guard ProcessInfo.processInfo.environment["MIZAR_RUN_120HZ_PERF"] == "1" else {
            return
        }
        let scene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first,
        )
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let maxRate = window.screen.maximumFramesPerSecond
        print("PERF_ENV device=\(UIDevice.current.model) os=\(UIDevice.current.systemVersion) maxFPS=\(maxRate) size=\(Int(window.bounds.width))x\(Int(window.bounds.height))")

        // 1. Settings Micro-Animations (AppearanceSettingsView: 3 simultaneous TimelineViews)
        try await runScenario("1_settings_appearance_demos", window: window) { hostWindow in
            let model = makeBenchmarkModel()
            let host = UIHostingController(
                rootView: NavigationStack { AppearanceSettingsView().environment(model) },
            )
            hostWindow.rootViewController = host
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(250))

            let collector = ProMotionFrameCollector()
            collector.start()
            try await Task.sleep(for: .milliseconds(2_200))
            return collector.stop()
        }

        // 2. Home Dashboard 365-day Heatmap Scrubbing (HomeYearCard + UsageHeatmap)
        try await runScenario("2_home_heatmap_scrub", window: window) { hostWindow in
            let overview = makeYearOverview()
            let probe = HeatmapScrubProbe(overview: overview)
            let host = UIHostingController(rootView: HeatmapScrubHost(probe: probe))
            hostWindow.rootViewController = host
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))

            let collector = ProMotionFrameCollector()
            collector.start()
            for step in 0..<96 {
                probe.selection = HeatmapAddress(column: step % 53, row: step % 7)
                probe.tick &+= 1
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(8))
            }
            probe.selection = nil
            probe.tick &+= 1
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            return collector.stop()
        }

        // 3. Sidebar Liquid Glass Morph Overlay (open/close cycles across slots)
        try await runScenario("3_sidebar_morph_overlay", window: window) { hostWindow in
            let model = makeBenchmarkModel()
            let store = SidebarMorphStore()
            store.updatePinnedFrame(.syncProgress, CGRect(x: 270, y: 66, width: 40, height: 40))
            store.updatePinnedFrame(.newSession, CGRect(x: 270, y: 122, width: 40, height: 40))
            store.updatePinnedFrame(.connection, CGRect(x: 16, y: 760, width: 170, height: 44))
            store.updatePinnedFrame(.balance, CGRect(x: 200, y: 760, width: 44, height: 44))
            store.updatePinnedFrame(.settingsMenu, CGRect(x: 260, y: 760, width: 44, height: 44))

            let host = UIHostingController(
                rootView: ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    SidebarMorphOverlay(
                        store: store,
                        refreshing: false,
                        connectionStatus: "Connected",
                        connectionRoute: "LAN · 4 ms",
                        onTapRefresh: {},
                        onOpenAccount: {},
                        onOpenSettings: {},
                    )
                    .environment(model)
                },
            )
            hostWindow.rootViewController = host
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))

            let collector = ProMotionFrameCollector()
            collector.start()
            let kinds: [SidebarMorphKind] = [.connection, .balance, .settingsMenu, .newSession, .syncProgress]
            for kind in kinds {
                store.open(kind)
                try await Task.sleep(for: .milliseconds(240))
                store.collapse()
                try await Task.sleep(for: .milliseconds(220))
            }
            return collector.stop()
        }

        // 4. Apple Composer Floating Rail & Morph Overlay (blur transition + typing + card morph)
        try await runScenario("4_composer_rail_morph", window: window) { hostWindow in
            let model = makeBenchmarkModel()
            let bridge = AppleComposerBridge()
            bridge.anchors.updateFrame(.commands, CGRect(x: 12, y: 750, width: 44, height: 44))
            bridge.anchors.updateFrame(.model, CGRect(x: 180, y: 706, width: 92, height: 32))
            bridge.anchors.updateFrame(.context, CGRect(x: 280, y: 706, width: 52, height: 32))
            bridge.anchors.updateFrame(.permission, CGRect(x: 340, y: 706, width: 40, height: 32))
            bridge.anchors.updateFrame(.enhance, CGRect(x: 136, y: 706, width: 32, height: 32))
            bridge.modelLabel = "deepseek-v4.1"
            bridge.contextPercent = 42
            bridge.permissionTitle = "Auto"

            let host = UIHostingController(
                rootView: ZStack {
                    Color(.systemBackground).ignoresSafeArea()
                    AppleComposerOverlay(bridge: bridge)
                        .environment(model)
                }
                .coordinateSpace(.named(SessionDetailView.space)),
            )
            hostWindow.rootViewController = host
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))

            let collector = ProMotionFrameCollector()
            collector.start()
            for cycle in 0..<6 {
                bridge.showsRail = true
                bridge.blankDraft = (cycle % 2 == 0)
                bridge.contextPercent = 40 + cycle
                try await Task.sleep(for: .milliseconds(160))
                bridge.showingCommands = true
                try await Task.sleep(for: .milliseconds(180))
                bridge.showingCommands = false
                bridge.showsRail = false
                try await Task.sleep(for: .milliseconds(160))
            }
            return collector.stop()
        }

        // 5. Settings Home Scroll (inset-grouped + bottom Liquid Glass search capsule)
        try await runScenario("5_settings_home_scroll", window: window) { hostWindow in
            let model = makeBenchmarkModel()
            let host = UIHostingController(rootView: SettingsView().environment(model))
            hostWindow.rootViewController = host
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(250))

            let scrollView = findScrollView(in: host.view)
            let collector = ProMotionFrameCollector()
            collector.start()
            for step in 0..<80 {
                let y = CGFloat(step) * 4.5
                scrollView?.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: .milliseconds(10))
            }
            for step in stride(from: 80, through: 0, by: -2) {
                let y = CGFloat(step) * 4.5
                scrollView?.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: .milliseconds(10))
            }
            return collector.stop()
        }
    }

    private func runScenario(
        _ name: String,
        window: UIWindow,
        body: (UIWindow) async throws -> PerfReport,
    ) async throws {
        let report = try await body(window)
        print(
            String(
                format: "PERF_RESULT name=%@ frames=%d fps=%.1f p50=%.2fms p95=%.2fms p99=%.2fms max=%.2fms pct120Hz=%.1f%% hitches17ms=%d cpuMs=%.1f",
                name,
                report.frameCount,
                report.achievedFPS,
                report.p50Ms,
                report.p95Ms,
                report.p99Ms,
                report.maxMs,
                report.percent120Hz,
                report.hitchesOver17ms,
                report.processCpuMs,
            ),
        )
    }

    private func makeBenchmarkModel() -> AppModel {
        let suite = "perf-bench-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = AppSettings(storage: UserDefaultsSettingsStorage(defaults: defaults))
        return AppModel(conversations: InMemoryConversationCache(), settings: settings)
    }

    private func makeYearOverview() -> UsageOverview {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let today = Date()
        var days: [UsageDay] = []
        days.reserveCapacity(365)
        for offset in 0..<365 {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let msgs = (offset * 7 + 3) % 24
            let inTok = msgs * 1_450
            let outTok = msgs * 620
            var hours = Array(repeating: 0, count: 24)
            hours[offset % 24] = msgs
            days.append(
                UsageDay(
                    date: formatter.string(from: date),
                    messages: msgs,
                    inputTokens: inTok,
                    outputTokens: outTok,
                    hours: hours,
                    models: [ModelUsage(model: "deepseek-v4.1", messages: msgs, inputTokens: inTok, outputTokens: outTok)],
                ),
            )
        }
        return UsageOverview(sessions: 148, days: days)
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) { return found }
        }
        return nil
    }
}

private struct PerfReport {
    let frameCount: Int
    let achievedFPS: Double
    let p50Ms: Double
    let p95Ms: Double
    let p99Ms: Double
    let maxMs: Double
    let percent120Hz: Double
    let hitchesOver17ms: Int
    let processCpuMs: Double
}

@MainActor
private final class ProMotionFrameCollector: NSObject {
    private var link: CADisplayLink?
    private var timestamps: [CFTimeInterval] = []
    private var cpuStart: Double = 0

    func start() {
        timestamps.removeAll(keepingCapacity: true)
        cpuStart = Self.processCpuSeconds()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        timestamps.append(link.timestamp)
    }

    func stop() -> PerfReport {
        link?.invalidate()
        link = nil
        let cpuMs = (Self.processCpuSeconds() - cpuStart) * 1_000
        guard timestamps.count >= 2 else {
            return PerfReport(
                frameCount: timestamps.count,
                achievedFPS: 0,
                p50Ms: 0,
                p95Ms: 0,
                p99Ms: 0,
                maxMs: 0,
                percent120Hz: 0,
                hitchesOver17ms: 0,
                processCpuMs: cpuMs,
            )
        }
        var deltas: [Double] = []
        deltas.reserveCapacity(timestamps.count - 1)
        for index in 1..<timestamps.count {
            deltas.append((timestamps[index] - timestamps[index - 1]) * 1_000)
        }
        let sorted = deltas.sorted()
        let totalSeconds = max(0.001, timestamps.last! - timestamps.first!)
        let fps = Double(deltas.count) / totalSeconds
        func pct(_ p: Double) -> Double {
            let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
            return sorted[idx]
        }
        let count120 = deltas.filter { $0 <= 9.5 }.count
        let hitches = deltas.filter { $0 > 17.0 }.count
        return PerfReport(
            frameCount: deltas.count,
            achievedFPS: fps,
            p50Ms: pct(0.50),
            p95Ms: pct(0.95),
            p99Ms: pct(0.99),
            maxMs: sorted.last ?? 0,
            percent120Hz: Double(count120) * 100.0 / Double(deltas.count),
            hitchesOver17ms: hitches,
            processCpuMs: cpuMs,
        )
    }

    private static func processCpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
        let sys = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
        return user + sys
    }
}

@MainActor
@Observable
private final class HeatmapScrubProbe {
    let overview: UsageOverview
    let model: UsageHeatmapModel
    var selection: HeatmapAddress?
    var tick: Int = 0
    init(overview: UsageOverview) {
        self.overview = overview
        self.model = UsageHeatmapModel.make(days: overview.days, span: 371)
    }
}

private struct HeatmapScrubHost: View {
    @Bindable var probe: HeatmapScrubProbe
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HomeYearCard(overview: probe.overview, loading: false)
                UsageHeatmap(
                    model: probe.model,
                    selection: probe.selection,
                    onScrub: { _ in },
                    onEnd: {},
                )
                .padding(18)
            }
            .padding(16)
        }
    }
}
