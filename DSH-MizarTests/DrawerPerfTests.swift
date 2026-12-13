import Testing
import SwiftUI
import UIKit
@testable import DSH_Mizar

/// The drawer diagnostic is opt-in, and its test threshold changes only where
/// the live interaction state crosses. The release decision still uses the
/// projected target, which these tests exercise through the real shell.
@MainActor
@Suite("Drawer performance diagnostics", .serialized)
struct DrawerPerfTests {
    private let perfArgument = "-mizarDrawerPerf"
    private let thresholdArgument = "-mizarDrawerThreshold"

    enum ThresholdCase: Int, CaseIterable, Sendable {
        case thirtyFive = 35
        case midpoint = 50
        case sixtyFive = 65

        var argument: String? {
            self == .midpoint ? nil : String(rawValue)
        }

        var expected: CGFloat {
            CGFloat(rawValue) / 100.0
        }

        var below: CGFloat {
            CGFloat(rawValue - 1) / 100.0
        }

        var above: CGFloat {
            CGFloat(rawValue + 1) / 100.0
        }
    }

    @Test("the diagnostic starts disabled and its spans are inert")
    func theDiagnosticStartsDisabled() {
        let disabled = DrawerPerf(arguments: [])
        #expect(!disabled.enabled)
        #expect(disabled.interactionThreshold == 0.5)
        #expect(disabled.begin("drawer.test.disabled") == nil)

        let enabled = DrawerPerf(arguments: [perfArgument])
        #expect(enabled.enabled)
        enabled.event("drawer.test.enabled", -500, 42)
    }

    @Test("invalid, missing, and standalone threshold arguments fall back")
    func invalidThresholdArgumentsFallBack() {
        let unsupportedValue = DrawerPerf(arguments: [
            perfArgument, thresholdArgument, "40",
        ])
        #expect(unsupportedValue.enabled)
        #expect(unsupportedValue.interactionThreshold == 0.5)

        let malformedValue = DrawerPerf(arguments: [
            perfArgument, thresholdArgument, "not-a-number",
        ])
        #expect(malformedValue.enabled)
        #expect(malformedValue.interactionThreshold == 0.5)

        let missingValue = DrawerPerf(arguments: [
            perfArgument, thresholdArgument,
        ])
        #expect(missingValue.enabled)
        #expect(missingValue.interactionThreshold == 0.5)

        let withoutSwitch = DrawerPerf(arguments: [
            thresholdArgument, "35",
        ])
        #expect(!withoutSwitch.enabled)
        #expect(withoutSwitch.interactionThreshold == 0.5)
    }

    @Test("each gesture gets a new generation, including a reverse grab")
    func reverseGrabAdvancesTheGeneration() {
        let perf = DrawerPerf(arguments: [perfArgument])
        let shell = ShellState(perf: perf)
        defer {
            if shell.isRequestingDragFrames {
                shell.endDrag(velocity: 0)
            }
        }

        let beforeExplicitAdvance = perf.generation
        perf.nextGesture()
        #expect(perf.generation == beforeExplicitAdvance + 1)

        let beforeFirstDrag = perf.generation
        shell.beginDrag()
        #expect(perf.generation == beforeFirstDrag + 1)

        shell.drag(by: 192)
        shell.drawStoredDragFrame()
        shell.endDrag(velocity: 0)
        #expect(shell.isSettling)
        let beforeReverseGrab = perf.generation

        shell.beginDrag()
        #expect(perf.generation == beforeReverseGrab + 1)
    }

    @Test("closed drawer hosts are synchronized on the cold first draw")
    func coldStartSynchronizesClosedHosts() {
        let scene = shellInWindow(arguments: [])
        defer { scene.window.isHidden = true }

        #expect(!scene.controller.sidebarHost.view.isUserInteractionEnabled)
        #expect(scene.controller.sidebarHost.view.accessibilityElementsHidden)
        #expect(!scene.controller.planeHost.view.isUserInteractionEnabled)
        #expect(scene.controller.planeHost.view.accessibilityElementsHidden)
    }

    @Test(arguments: ThresholdCase.allCases)
    func eachThresholdMovesTheHostStateBoundary(_ thresholdCase: ThresholdCase) {
        var arguments = [perfArgument]
        if let value = thresholdCase.argument {
            arguments += [thresholdArgument, value]
        }
        let scene = shellInWindow(arguments: arguments)
        defer { scene.window.isHidden = true }

        #expect(scene.perf.interactionThreshold == thresholdCase.expected)
        for direction in [CGFloat(1), CGFloat(-1)] {
            for sample in [
                (reveal: thresholdCase.below, opens: false),
                (reveal: thresholdCase.expected, opens: false),
                (reveal: thresholdCase.above, opens: true),
            ] {
                scene.controller.show(progress: direction * sample.reveal)
                let leadingOpen = direction > 0 && sample.opens
                let trailingOpen = direction < 0 && sample.opens

                #expect(
                    scene.controller.sidebarHost.view.isUserInteractionEnabled == leadingOpen,
                )
                #expect(
                    scene.controller.sidebarHost.view.accessibilityElementsHidden == !leadingOpen,
                )
                #expect(
                    scene.controller.planeHost.view.isUserInteractionEnabled == trailingOpen,
                )
                #expect(
                    scene.controller.planeHost.view.accessibilityElementsHidden == !trailingOpen,
                )
            }
        }
    }

    @Test("release uses its projected target despite a stricter live threshold")
    func releaseProjectionIsIndependentOfTheLiveThreshold() {
        let scene = shellInWindow(arguments: [
            perfArgument, thresholdArgument, "65",
        ])
        defer {
            if scene.shell.isRequestingDragFrames {
                scene.shell.endDrag(velocity: 0)
            }
            scene.window.isHidden = true
        }

        scene.shell.leadingWidth = 320
        scene.shell.beginDrag()
        scene.shell.drag(by: 192)
        scene.shell.drawStoredDragFrame()

        #expect(scene.perf.interactionThreshold == 0.65)
        #expect(!scene.controller.sidebarHost.view.isUserInteractionEnabled)
        #expect(scene.controller.sidebarHost.view.accessibilityElementsHidden)

        scene.shell.endDrag(velocity: 0)

        #expect(scene.controller.sidebarHost.view.isUserInteractionEnabled)
        #expect(!scene.controller.sidebarHost.view.accessibilityElementsHidden)
        #expect(!scene.controller.planeHost.view.isUserInteractionEnabled)
    }

    private func shellInWindow(arguments: [String]) -> (
        window: UIWindow,
        controller: DrawerContainerController,
        shell: ShellState,
        perf: DrawerPerf
    ) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let perf = DrawerPerf(arguments: arguments)
        let shell = ShellState(perf: perf)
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
            leadingWidth: 320,
            trailingWidth: 300,
            pinnedVisible: false,
            indexColumnShown: false,
            reduceMotion: false,
            animated: false,
        )
        controller.view.layoutIfNeeded()
        return (window, controller, shell, perf)
    }
}
