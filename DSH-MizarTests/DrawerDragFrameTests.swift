import Testing
import QuartzCore
@testable import DSH_Mizar

/// The finger stores a drawer position. A display link draws it, and only while
/// the finger is down. The settle's keyframes own the screen after that.
@Suite("The phone drawer's drag frames")
@MainActor
struct DrawerDragFrameTests {
    @Test("a touch stores the position and a frame draws it once")
    func aFrameDrawsTheStoredPosition() {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        shell.leadingWidth = 320
        defer { if shell.isRequestingDragFrames { shell.endDrag(velocity: 0) } }

        shell.beginDrag()
        shell.drag(by: 160)

        #expect(shell.isRequestingDragFrames)
        let rate = shell.requestedDragFrameRate
        #expect(rate?.minimum == 80)
        #expect(rate?.maximum == 120)
        #expect(rate?.preferred == 120)
        #expect(surface.shown == [0])

        shell.drawStoredDragFrame()
        #expect(surface.shown == [0, 0.5])

        shell.drawStoredDragFrame()
        #expect(surface.shown == [0, 0.5])

        shell.endDrag(velocity: 0)
        #expect(!shell.isRequestingDragFrames)
        #expect(shell.requestedDragFrameRate == nil)
        let shownBeforeLateFrame = surface.shown.count
        shell.drawStoredDragFrame()
        #expect(surface.shown.count == shownBeforeLateFrame)
        #expect(surface.played == 1)
    }

    @Test("letting go draws a position the link has not drawn yet, then the link is gone")
    func fingerUpFlushesTheUndrawnPosition() {
        let shell = ShellState()
        let surface = RecordingDrawer()
        shell.attach(surface)
        shell.leadingWidth = 320
        defer { if shell.isRequestingDragFrames { shell.endDrag(velocity: 0) } }

        shell.beginDrag()
        shell.drag(by: 160)
        shell.endDrag(velocity: 0)

        #expect(surface.shown == [0, 0.5])
        #expect(!shell.isRequestingDragFrames)
        #expect(surface.played == 1)
    }
}

private final class RecordingDrawer: DrawerSurface {
    var shown: [CGFloat] = []
    var played = 0

    func show(progress: CGFloat) {
        shown.append(progress)
    }

    func play(_ path: DrawerPath) {
        played += 1
    }

    func stopPlaying() {}
}
