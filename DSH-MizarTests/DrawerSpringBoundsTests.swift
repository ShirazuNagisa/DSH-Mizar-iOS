import CoreGraphics
import Testing
@testable import DSH_Mizar

@Suite("Drawer spring bounds")
struct DrawerSpringBoundsTests {
    enum Direction: CaseIterable, Sendable {
        case leadingOpen
        case trailingOpen
        case leadingClose
        case trailingClose

        var start: CGFloat {
            switch self {
            case .leadingOpen: 0.35
            case .trailingOpen: -0.35
            case .leadingClose: 0.65
            case .trailingClose: -0.65
            }
        }

        var target: CGFloat {
            switch self {
            case .leadingOpen: 1
            case .trailingOpen: -1
            case .leadingClose, .trailingClose: 0
            }
        }

        var forwardVelocity: CGFloat { (target - start) * 10_000 }
    }

    private static let omega = CGFloat(2 * Double.pi / 0.42)

    @Test(arguments: Direction.allCases)
    func extremeVelocityStaysWithinTheSpringDomain(_ direction: Direction) {
        let distance = abs(direction.target - direction.start)
        let forward = DrawerPath(
            from: direction.start,
            to: direction.target,
            velocity: direction.forwardVelocity,
            reduced: false,
        )
        #expect(abs(abs(forward.velocity) - Self.omega * distance) < 1e-10)
        expectMonotonic(forward)

        let reverse = DrawerPath(
            from: direction.start,
            to: direction.target,
            velocity: -direction.forwardVelocity,
            reduced: false,
        )
        #expect(abs(reverse.velocity) < 1e-10)
        expectMonotonic(reverse)
    }

    @Test("a legal forward velocity is preserved")
    func legalForwardVelocityIsPreserved() {
        let velocity = Self.omega / 2
        let path = DrawerPath(from: 0, to: 1, velocity: velocity, reduced: false)

        #expect(abs(path.velocity - velocity) < 1e-10)
        expectMonotonic(path)
    }

    @Test("the same target has no launch")
    func sameTargetHasNoLaunch() {
        let path = DrawerPath(from: 1, to: 1, velocity: 10_000, reduced: false)

        #expect(path.velocity == 0)
        #expect(path.samples == [1])
    }

    private func expectMonotonic(_ path: DrawerPath) {
        let direction: CGFloat = path.target > path.start ? 1 : -1
        let lower = min(path.start, path.target)
        let upper = max(path.start, path.target)
        let initial = path.state(at: path.beginTime)
        #expect(path.samples.first == path.start)
        #expect(path.samples.last == path.target)
        #expect(abs(initial.position - path.start) < 1e-10)
        #expect(abs(initial.velocity - path.velocity) < 1e-10)
        #expect(path.samples.allSatisfy { $0 >= lower - 1e-10 && $0 <= upper + 1e-10 })
        #expect(zip(path.samples.dropFirst(), path.samples).allSatisfy { next, previous in
            (next - previous) * direction >= -1e-10
        })
    }
}
