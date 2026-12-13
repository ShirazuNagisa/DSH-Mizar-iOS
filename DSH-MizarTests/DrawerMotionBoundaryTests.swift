import Foundation
import Observation
import QuartzCore
import SwiftUI
import Testing
@testable import DSH_Mizar

/// The observed drawer boundary changes only when motion actually starts and
/// stops. A finger-up handoff stays moving, a reverse grab replaces the old
/// settle, and the deadline comes from the DrawerPath that is actually playing.
@MainActor
@Suite("Drawer motion boundary", .serialized)
struct DrawerMotionBoundaryTests {
    enum DrawerSide: CaseIterable, Sendable {
        case leading
        case trailing

        var dragPoints: CGFloat {
            switch self {
            case .leading: 288
            case .trailing: -270
            }
        }

        var target: CGFloat {
            switch self {
            case .leading: 1
            case .trailing: -1
            }
        }
    }

    @Test("finger-up and reverse-grab do not invalidate every body")
    func releaseAndReverseGrabKeepOneObservedBoundary() async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        shell.leadingWidth = 320
        defer {
            if shell.isDragging {
                shell.endDrag(velocity: 0)
            }
        }

        #expect(shell.drawersStill)
        shell.beginDrag()
        shell.drag(by: 192)
        shell.drawStoredDragFrame()
        #expect(!shell.drawersStill)

        let oldChanges = ChangeCounter()
        let newChanges = ChangeCounter()
        armOldExpression(shell, changes: oldChanges)
        armNewBoundary(shell, changes: newChanges)

        let pathCountBeforeRelease = surface.paths.count
        shell.endDrag(velocity: 0)
        let releasePath = try #require(
            surface.paths.dropFirst(pathCountBeforeRelease).first,
        )

        #expect(oldChanges.count > 0)
        #expect(newChanges.count == 0)
        #expect(!shell.drawersStill)
        #expect(shell.isSettling)

        let oldCountBeforeReverse = oldChanges.count
        let newCountBeforeReverse = newChanges.count
        armOldExpression(shell, changes: oldChanges)
        armNewBoundary(shell, changes: newChanges)

        shell.beginDrag()
        #expect(oldChanges.count > oldCountBeforeReverse)
        #expect(newChanges.count == newCountBeforeReverse)
        #expect(shell.isDragging)
        #expect(!shell.drawersStill)

        let oldDeadlineReached = await eventually {
            CACurrentMediaTime() >= releasePath.endTime
        }
        #expect(oldDeadlineReached)
        #expect(shell.isDragging)
        #expect(!shell.drawersStill)

        let boundaryGate = GateSnapshot()
        armGateAfterStillBoundary(shell, snapshot: boundaryGate)
        shell.drag(by: -320)
        shell.endDrag(velocity: 0)
        #expect(await eventually { shell.drawersStill })
        #expect(await eventually { boundaryGate.value != nil })
        #expect(boundaryGate.value == false)
        #expect(await eventually { shell.gate.still })
    }

    @Test("an unsubmitted settle is grabbed at its path head")
    func unsubmittedSettleReverseGrabStartsAtPathHead() async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        defer { shell.place(open: false) }

        surface.drawerPlaybackStart = 0
        shell.open()
        let path = try #require(surface.paths.last)

        try await Task.sleep(for: .milliseconds(80))
        shell.beginDrag()

        let grabbed = try #require(surface.progresses.last)
        #expect(abs(grabbed - path.start) < 0.01)
        #expect(abs(grabbed - path.target) > 0.1)
    }

    @Test("a reverse grab follows a delayed CA playback clock")
    func delayedPlaybackReverseGrabUsesCAClock() async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        defer { shell.place(open: false) }

        let futureStart = CACurrentMediaTime() + 10
        surface.drawerPlaybackStart = futureStart
        shell.open()
        let path = try #require(surface.paths.last)
        #expect(futureStart > path.endTime)

        try await Task.sleep(for: .milliseconds(240))
        let fakeStart = CACurrentMediaTime() - 0.12
        surface.drawerPlaybackStart = fakeStart
        let grabbedAt = CACurrentMediaTime()
        shell.beginDrag()

        let grabbed = try #require(surface.progresses.last)
        let expected = path.state(
            at: path.beginTime + grabbedAt - fakeStart,
        ).position
        #expect(fakeStart > path.beginTime)
        #expect(abs(path.state(at: grabbedAt).position - expected) > 0.08)
        #expect(abs(grabbed - expected) < 0.08)
        #expect(grabbed > path.start + 0.05)
        #expect(grabbed < path.target - 0.05)
    }

    @Test("delayed playback cannot finish early or let an old generation stop a new settle")
    func delayedPlaybackKeepsItsDeadlineAndGeneration() async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        defer { shell.place(open: false) }

        let delayedStart = CACurrentMediaTime() + 1.2
        surface.drawerPlaybackStart = delayedStart
        shell.open()
        let delayedPath = try #require(surface.paths.last)
        #expect(!shell.drawersStill)

        #expect(await eventually(timeout: .seconds(2)) {
            CACurrentMediaTime() >= delayedPath.endTime
        })
        #expect(shell.isSettling)
        #expect(!shell.drawersStill)

        surface.drawerPlaybackStart = 0
        shell.beginDrag()
        shell.drag(by: 192)
        shell.drawStoredDragFrame()
        shell.endDrag(velocity: 0)
        let replacement = try #require(surface.paths.last)

        #expect(await eventually(timeout: .seconds(2)) { shell.drawersStill })
        #expect(CACurrentMediaTime() >= replacement.endTime)
        #expect(!shell.isSettling)

        let oldDeadline = max(delayedPath.beginTime, delayedStart) + delayedPath.duration
        #expect(await eventually(timeout: .seconds(3)) {
            CACurrentMediaTime() >= oldDeadline + 0.1
        })
        #expect(shell.drawersStill)
        #expect(!shell.isSettling)
    }

    @Test(arguments: DrawerSide.allCases)
    func realGesturePathsKeepTheBoundaryUntilTheirOwnEnd(
        _ side: DrawerSide,
    ) async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        shell.leadingWidth = 320
        shell.trailingWidth = 300
        shell.trailingAvailable = side == .trailing
        defer {
            if shell.isDragging {
                shell.endDrag(velocity: 0)
            }
        }

        shell.beginDrag()
        shell.drag(by: side.dragPoints)
        shell.drawStoredDragFrame()
        shell.endDrag(velocity: 0)

        let path = try #require(surface.paths.last)
        #expect(path.target == side.target)
        #expect(!shell.drawersStill)
        #expect(await eventually { shell.drawersStill })
        #expect(CACurrentMediaTime() >= path.endTime)
        #expect(!shell.isDragging)
        #expect(!shell.isSettling)
    }

    @Test("a direct settle keeps moving through its playback end")
    func directSettleUsesPathDeadline() async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)

        shell.open()
        let path = try #require(surface.paths.last)
        #expect(shell.drawersStill == false)
        #expect(shell.isSettling)

        #expect(await eventually { shell.drawersStill })
        #expect(CACurrentMediaTime() >= path.endTime)
        #expect(!shell.isSettling)
    }

    @Test("a zero-duration close never leaves the still boundary")
    func zeroDurationCloseStaysStill() {
        let shell = ShellState()
        let changes = ChangeCounter()
        armNewBoundary(shell, changes: changes)

        shell.close()

        #expect(shell.drawersStill)
        #expect(changes.count == 0)
        #expect(!shell.isDragging)
        #expect(!shell.isSettling)
        #expect(shell.gate.still)
    }

    @Test("DrawersStill falls back without a shell and follows drawer states")
    func propertyWrapperTracksTheEnvironmentShell() {
        let shell = ShellState()
        defer { shell.place(open: false) }

        let withoutShell = renderDrawersStill()
        #expect(withoutShell.rendered)
        #expect(withoutShell.value == true)

        let atRest = renderDrawersStill(environment: shell)
        #expect(atRest.rendered)
        #expect(atRest.value == true)

        shell.beginDrag()
        let dragging = renderDrawersStill(environment: shell)
        #expect(dragging.rendered)
        #expect(dragging.value == false)

        shell.drag(by: 192)
        shell.drawStoredDragFrame()
        shell.endDrag(velocity: 0)
        #expect(!shell.drawersStill)
        #expect(shell.isSettling)

        let releasing = renderDrawersStill(environment: shell)
        #expect(releasing.rendered)
        #expect(releasing.value == false)
    }

    @Test("place clears a settle and its old deadline")
    func placeClearsTheOldSettleDeadline() async throws {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)

        shell.open()
        let path = try #require(surface.paths.last)
        #expect(!shell.drawersStill)

        shell.place(open: false)
        #expect(shell.drawersStill)
        #expect(!shell.isDragging)
        #expect(!shell.isSettling)
        #expect(shell.gate.still)

        #expect(await eventually { CACurrentMediaTime() >= path.endTime })
        #expect(shell.drawersStill)
        #expect(!shell.isSettling)
    }

    private func armOldExpression(
        _ shell: ShellState,
        changes: ChangeCounter,
    ) {
        withObservationTracking {
            _ = !shell.isDragging && !shell.isSettling
        } onChange: {
            MainActor.assumeIsolated {
                changes.record()
            }
        }
    }

    private func armNewBoundary(
        _ shell: ShellState,
        changes: ChangeCounter,
    ) {
        withObservationTracking {
            _ = shell.drawersStill
        } onChange: {
            MainActor.assumeIsolated {
                changes.record()
            }
        }
    }

    private func armGateAfterStillBoundary(
        _ shell: ShellState,
        snapshot: GateSnapshot,
    ) {
        withObservationTracking {
            _ = shell.drawersStill
        } onChange: {
            MainActor.assumeIsolated {
                snapshot.capture(shell.gate.still)
            }
        }
    }
}

@MainActor
private struct DrawersStillProbe: View {
    @DrawersStill private var drawersStill
    let recorder: DrawersStillRecorder

    var body: some View {
        let value = drawersStill
        recorder.record(value)
        return Color.black
            .frame(width: 4, height: 4)
    }
}

@MainActor
private func renderDrawersStill(
    environment shell: ShellState? = nil,
) -> (value: Bool?, rendered: Bool) {
    let recorder = DrawersStillRecorder()
    let probe = DrawersStillProbe(recorder: recorder)
    let content: AnyView
    if let shell {
        content = AnyView(probe.environment(shell))
    } else {
        content = AnyView(probe)
    }
    let renderer = ImageRenderer(content: content)
    renderer.proposedSize = ProposedViewSize(width: 4, height: 4)
    renderer.scale = 1
    let rendered = renderer.uiImage != nil
    return (recorder.value, rendered)
}

private final class RecordingDrawer: DrawerSurface {
    private(set) var paths: [DrawerPath] = []
    private(set) var progresses: [CGFloat] = []
    var drawerPlaybackStart: CFTimeInterval? = nil

    func show(progress: CGFloat) {
        progresses.append(progress)
    }

    func play(_ path: DrawerPath) {
        paths.append(path)
    }

    func stopPlaying() {}
}

@MainActor
private final class DrawersStillRecorder {
    private(set) var value: Bool?

    func record(_ value: Bool) {
        self.value = value
    }
}

@MainActor
private final class ChangeCounter {
    private(set) var count = 0

    func record() {
        count += 1
    }
}

@MainActor
private final class GateSnapshot {
    private(set) var value: Bool?

    func capture(_ value: Bool) {
        self.value = value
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
