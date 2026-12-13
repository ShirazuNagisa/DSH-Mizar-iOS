import QuartzCore
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

/// A finger-up handoff keeps the card at the release position until CA commits,
/// then reaches its target without exposing either endpoint early.
@MainActor
@Suite("Drawer playback continuity", .serialized)
struct DrawerPlaybackContinuityTests {
    private static let transformKey = "drawer.transform"

    @Test(arguments: ReleaseScenario.allCases)
    fileprivate func quickReleaseInstallsOneDirectionalTransformPath(
        _ scenario: ReleaseScenario,
    ) async throws {
        let scene = try shellInWindow(scenario)
        defer { tearDown(scene) }

        let path = try await releasePlayback(for: scenario, in: scene)
        let model = Double(scene.card.layer.transform.m41)
        let first = try #require(path.positions.first)
        let last = try #require(path.positions.last)

        #expect(path.animation.beginTime == 0)
        #expect(path.animation.fillMode == .both)
        #expect(!path.animation.isRemovedOnCompletion)
        #expect(path.animation.duration > 0)
        #expect(path.animation.calculationMode == .linear)
        #expect(scene.controller.drawerPlaybackStart == 0)
        #expect(abs(first - path.releaseTransform) < 0.5)
        #expect(abs(model - path.releaseTransform) < 0.5)
        #expect(abs(last - model) > 0.5)
        #expect(abs(last - first) > 10)

        let direction: Double = last > first ? 1 : -1
        let steps = zip(path.positions.dropFirst(), path.positions)
        #expect(steps.allSatisfy { next, previous in
            (next - previous) * direction >= -0.25
        })

        if scenario.side == .leading {
            #expect(path.positions.allSatisfy { $0 >= -0.5 })
        } else {
            #expect(path.positions.allSatisfy { $0 <= 0.5 })
        }

        if direction > 0 {
            let maximum = try #require(path.positions.max())
            #expect(maximum <= last + 0.5)
        } else {
            let minimum = try #require(path.positions.min())
            #expect(minimum >= last - 0.5)
        }

        if scenario.opens {
            #expect(last * Double(scenario.side.target) > abs(first) + 1)
            #expect(abs(last) > abs(first))
        } else {
            #expect(abs(last) < 0.5)
            #expect(abs(first) > abs(last))
        }
    }

    @Test(arguments: ReleaseScenario.allCases)
    fileprivate func naturalCompletionWritesTheTargetAndRemovesThePath(
        _ scenario: ReleaseScenario,
    ) async throws {
        let scene = try shellInWindow(scenario)
        defer { tearDown(scene) }
        _ = try await releasePlayback(for: scenario, in: scene)

        let completed = await eventually(timeout: .seconds(3)) {
            scene.shell.drawersStill
                && !scene.shell.isSettling
                && scene.card.layer.animation(forKey: Self.transformKey) == nil
        }
        #expect(completed)
        #expect(scene.controller.drawerPlaybackStart == nil)

        let target = targetTransform(for: scenario, in: scene)
        #expect(abs(Double(scene.card.layer.transform.m41) - target) < 0.5)
    }

    @Test("a held reverse grab keeps the finger position after the old deadline")
    func heldReverseGrabDoesNotReplayTheExpiredPath() async throws {
        let scene = try shellInWindow(.leadingOpen)
        defer { tearDown(scene) }
        let old = try startQuickLeadingOpen(in: scene)
        let oldDeadline = CACurrentMediaTime() + old.animation.duration + 0.05

        scene.shell.beginDrag()
        scene.shell.drag(by: -scene.shell.leadingWidth * 0.35)
        scene.shell.drawStoredDragFrame()
        let grabbed = Double(scene.card.layer.transform.m41)
        #expect(scene.shell.isDragging)
        #expect(scene.card.layer.animation(forKey: Self.transformKey) == nil)

        let oldGenerationExpired = await eventually(timeout: .seconds(old.animation.duration + 1)) {
            CACurrentMediaTime() >= oldDeadline
        }
        #expect(oldGenerationExpired)
        #expect(scene.shell.isDragging)
        #expect(scene.card.layer.animation(forKey: Self.transformKey) == nil)
        #expect(abs(Double(scene.card.layer.transform.m41) - grabbed) < 0.5)

        scene.shell.place(open: false)
    }

    @Test("a programmatic reverse finishes closed without an old writeback")
    func programmaticReverseSettlesClosed() async throws {
        let scene = try shellInWindow(.leadingOpen)
        defer { tearDown(scene) }
        _ = try startQuickLeadingOpen(in: scene)

        scene.shell.close()

        let replacement = try installedTransformPath(on: scene.card)
        let replacementFirst = try #require(replacement.positions.first)
        let replacementModel = Double(scene.card.layer.transform.m41)
        let oldTarget = cardTransform(progress: 1, in: scene)
        let newTarget = cardTransform(progress: 0, in: scene)

        #expect(abs(replacementFirst - replacementModel) < 0.5)
        #expect(abs(replacementModel - oldTarget) > 0.5)
        #expect(abs(replacementModel - newTarget) > 0.5)

        let completed = await eventually(timeout: .seconds(3)) {
            scene.shell.drawersStill
                && !scene.shell.isSettling
                && scene.card.layer.animation(forKey: Self.transformKey) == nil
        }
        #expect(completed)
        #expect(scene.controller.drawerPlaybackStart == nil)
        #expect(abs(Double(scene.card.layer.transform.m41) - newTarget) < 0.5)
    }

    private func releasePlayback(
        for scenario: ReleaseScenario,
        in scene: Scene,
    ) async throws -> InstalledPlayback {
        if !scenario.opens, scenario.side == .trailing {
            scene.shell.openTrailing()
            #expect(await eventually {
                scene.shell.drawersStill && !scene.shell.isSettling
            })
        } else if !scenario.opens {
            scene.shell.place(open: true)
        }

        scene.shell.beginDrag()
        scene.shell.drag(by: scenario.dragPoints)
        scene.shell.drawStoredDragFrame()
        scene.controller.view.layoutIfNeeded()

        let releasedProgress = scenario.side.target * scenario.releaseProgress
        let expectedRelease = cardTransform(progress: releasedProgress, in: scene)
        let released = Double(scene.card.layer.transform.m41)
        #expect(abs(released - expectedRelease) < 0.5)
        #expect(scene.controller.drawerPlaybackStart == nil)

        scene.shell.endDrag(velocity: scenario.velocity)
        let path = try installedTransformPath(on: scene.card)
        return InstalledPlayback(
            animation: path.animation,
            positions: path.positions,
            releaseTransform: released,
        )
    }

    private func startQuickLeadingOpen(in scene: Scene) throws -> InstalledPlayback {
        scene.shell.beginDrag()
        scene.shell.drag(by: scene.shell.leadingWidth * 0.7)
        scene.shell.drawStoredDragFrame()
        let released = Double(scene.card.layer.transform.m41)
        scene.shell.endDrag(velocity: 2500)
        let path = try installedTransformPath(on: scene.card)
        return InstalledPlayback(
            animation: path.animation,
            positions: path.positions,
            releaseTransform: released,
        )
    }

    private func targetTransform(for scenario: ReleaseScenario, in scene: Scene) -> Double {
        cardTransform(progress: scenario.opens ? scenario.side.target : 0, in: scene)
    }

    private func cardTransform(progress: CGFloat, in scene: Scene) -> Double {
        Double(DrawerLook(
            progress: progress,
            leadingWidth: scene.shell.leadingWidth,
            trailingWidth: scene.shell.trailingWidth,
            size: scene.controller.view.bounds.size,
        ).cardTransform.m41)
    }

    private func shellInWindow(_ scenario: ReleaseScenario) throws -> Scene {
        let window = UIWindow(
            frame: CGRect(
                x: 0,
                y: 0,
                width: scenario.deviceWidth,
                height: scenario.deviceHeight,
            ),
        )
        let shell = ShellState()
        shell.leadingWidth = scenario.leadingWidth
        shell.trailingWidth = scenario.trailingWidth
        shell.trailingAvailable = scenario.side == .trailing

        let controller = DrawerContainerController(
            shell: shell,
            context: ShellLayerContext(),
            sidebar: AnyView(Color.clear),
            plane: AnyView(Color.clear),
            card: AnyView(Color.clear),
        )
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.configure(
            compact: true,
            spread: false,
            spreadInsets: EdgeInsets(),
            leadingWidth: scenario.leadingWidth,
            trailingWidth: scenario.trailingWidth,
            pinnedVisible: false,
            indexColumnShown: false,
            reduceMotion: false,
            animated: false,
        )
        controller.view.layoutIfNeeded()

        let card = try #require(controller.cardHost.view.superview)
        return Scene(
            window: window,
            controller: controller,
            shell: shell,
            card: card,
        )
    }

    private func tearDown(_ scene: Scene) {
        if scene.shell.isDragging {
            scene.shell.endDrag(velocity: 0)
        }
        scene.shell.place(open: false)
        scene.window.isHidden = true
        scene.window.rootViewController = nil
    }

    private func installedTransformPath(
        on card: UIView,
    ) throws -> (animation: CAKeyframeAnimation, positions: [Double]) {
        let animation = try #require(
            card.layer.animation(forKey: Self.transformKey) as? CAKeyframeAnimation,
        )
        let values = try #require(animation.values)
        let transforms = values.compactMap {
            ($0 as? NSValue)?.caTransform3DValue
        }
        #expect(transforms.count == values.count)
        #expect(transforms.count > 1)
        return (
            animation,
            transforms.map { Double($0.m41) },
        )
    }
}

@MainActor
private struct Scene {
    let window: UIWindow
    let controller: DrawerContainerController
    let shell: ShellState
    let card: UIView
}

private struct InstalledPlayback {
    let animation: CAKeyframeAnimation
    let positions: [Double]
    let releaseTransform: Double
}

private enum DrawerSide: String, CaseIterable, Sendable {
    case leading
    case trailing

    var target: CGFloat {
        switch self {
        case .leading: 1
        case .trailing: -1
        }
    }
}

private enum ReleaseScenario: String, CaseIterable, Sendable {
    case leadingOpen
    case trailingOpen
    case leadingClose
    case trailingClose

    var side: DrawerSide {
        switch self {
        case .leadingOpen, .leadingClose: .leading
        case .trailingOpen, .trailingClose: .trailing
        }
    }

    var opens: Bool {
        switch self {
        case .leadingOpen, .trailingOpen: true
        case .leadingClose, .trailingClose: false
        }
    }

    var deviceWidth: CGFloat {
        switch self {
        case .leadingOpen, .trailingClose: 320
        case .trailingOpen, .leadingClose: 350
        }
    }

    var deviceHeight: CGFloat {
        deviceWidth <= 320 ? 568 : 844
    }

    var leadingWidth: CGFloat {
        deviceWidth <= 320 ? 288 : 320
    }

    var trailingWidth: CGFloat {
        deviceWidth <= 320 ? 270 : 300
    }

    var releaseProgress: CGFloat {
        switch self {
        case .leadingOpen: 0.54
        case .trailingOpen: 0.61
        case .leadingClose: 0.68
        case .trailingClose: 0.57
        }
    }

    var velocity: CGFloat {
        switch self {
        case .leadingOpen: 2500
        case .trailingOpen: -3600
        case .leadingClose: -4500
        case .trailingClose: 4100
        }
    }

    var dragPoints: CGFloat {
        let width = side == .leading ? leadingWidth : trailingWidth
        let released = side.target * releaseProgress
        if opens {
            return released * width
        }
        return CGFloat(released - side.target) * width
    }
}

@MainActor
private func eventually(
    timeout: Duration = .seconds(2),
    _ condition: @MainActor () -> Bool,
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if condition() {
            return true
        }
        do {
            try await Task.sleep(for: .milliseconds(5))
        } catch {
            return false
        }
    }
    return condition()
}
