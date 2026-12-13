//
//  ShellState.swift
//  DSH-Mizar
//
//  Where the two drawers are, as one number.
//
//  `progress` runs from -1 to 1. At 0 the conversation is in front. Towards 1
//  the workspace sidebar comes out on the left and the conversation is pushed
//  right as a card; towards -1 the turn index comes out on the right and the
//  card is pushed left -- the same gesture, mirrored. One signed number rather
//  than two, so the two drawers can never both be out, and a drag that starts
//  with one closed simply decides by its direction which one it is opening.
//
//  Everything that moves -- the card's offset, its scale, its corner, the shade
//  over it, the toggle's glyph -- is a function of this one value, so a finger
//  dragging it and a spring settling it move every piece together and nothing
//  can get out of step.
//
//  The settle is velocity-matched: a flick carries its speed into the spring, so
//  the card leaves the finger at the speed it was thrown rather than stopping
//  and starting again.
//
//  Nothing in SwiftUI follows `progress`. The surfaces that draw it -- the
//  shell's UIKit container and the toggle's glyph -- attach here and are told
//  directly. A finger stores where the card should be. While the finger is
//  down, a display link that asks for 80–120 Hz draws that position once per
//  frame, and only when it changed. The link is gone before the settle's
//  keyframes play, and it never writes a view transform: the short follow
//  spring lagged a fast swipe, and a display link that wrote view geometry
//  every frame redrew the page. A settle is handed over once, as the whole
//  path of the spring, and Core Animation plays it. A SwiftUI value that
//  changed on every frame re-rendered the whole hosted tree -- eight
//  milliseconds and more a frame on an iPhone 16 Pro, which held the drawers
//  to 60 Hz -- and an animation SwiftUI handed off on its own could be left
//  drawn half way when the main thread was busy.
//

import SwiftUI

private func drawerProgressPermille(_ progress: CGFloat) -> Int {
    Int((Double(progress) * 1_000).rounded())
}

private func drawerDurationMicroseconds(_ interval: CFTimeInterval) -> Int {
    Int((interval * 1_000_000).rounded())
}

@MainActor
@Observable
final class ShellState {
    enum Side: Equatable {
        /// The workspace sidebar, on the left.
        case leading
        /// The turn index, on the right.
        case trailing
    }

    /// -1 the index out, 0 closed, 1 the sidebar out: where the drawers are
    /// drawn, or for a settle, where they are going. Values a little beyond
    /// either end while dragging are the rubber band. Not observed: nothing
    /// in SwiftUI may follow it frame by frame (see the top of this file).
    @ObservationIgnored private(set) var progress: CGFloat = 0
    /// Where `progress` is heading: the finger's position while dragging, the
    /// destination while settling. Every decision is made on this.
    @ObservationIgnored private var goal: CGFloat = 0
    /// The same fact for the code that runs between frames, where reading an
    /// observed property would re-render the row that reads it.
    let gate = DrawerMotionGate()
    @ObservationIgnored let perf: DrawerPerf
    @ObservationIgnored private let motion = DrawerMotion()
    /// Asks the display for 80–120 Hz only while a finger is down, and draws
    /// the position the finger stored. Invalidated before a settle plays.
    @ObservationIgnored private let dragFrames: DragFrames
    /// What draws the drawers.
    @ObservationIgnored private var surfaces: [WeakSurface] = []
    /// Whether every drawer is at rest. This is the single observed value for
    /// content that only needs the start and end of motion, never its frames.
    private(set) var drawersStill = true
    /// Whether a finger is on it right now.
    private(set) var isDragging = false
    /// Whether a spring is still carrying a drawer to its destination.
    ///
    /// A window presented *out of* a control must not come out while that
    /// control is moving. The one-time naming prompt is anchored to either the
    /// computer's name or the sidebar button, and a launch presented it during
    /// the sidebar's close: it dismissed itself under the finger before it could
    /// be answered, and the test that taps it caught a window with no buttons.
    /// The spring's duration is the moment this becomes false again.
    private(set) var isSettling = false
    @ObservationIgnored private var settleGeneration = 0
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// Which drawer the last settle left out, for the haptic and VoiceOver.
    private(set) var settled: Side?
    /// Whether the sidebar's settings sheet is on screen right now.
    ///
    /// The settings sheet is presented by the sidebar's hosting root, and the
    /// preview sheet by the shell's -- two windows out of two different
    /// controllers cannot both be on screen at once. So the sidebar reports what
    /// it presented here, and the preview host waits for a quiet moment (see
    /// `MizarShell`). Only a flag: nothing animates from it.
    var settingsPresented = false
    /// On a regular width the sidebar sits beside the conversation rather than
    /// under it; this is whether it is showing there.
    var pinnedVisible = true
    /// The same for the turn index, which on a regular width is a column of its
    /// own on the right.
    var indexPinnedVisible = false
    /// Whether there is a turn index to open: there is none on the home screen.
    var trailingAvailable = false
    /// How wide each drawer is, so a drag is measured in drawers.
    var leadingWidth: CGFloat = 320
    var trailingWidth: CGFloat = 300
    /// The whole window's width, for deciding whether both columns fit.
    var containerWidth: CGFloat = 1000
    /// The narrowest the conversation may be squeezed to by the iPad's columns
    /// before one of them steps aside for the other.
    private static let narrowestConversation: CGFloat = 460

    init(perf: DrawerPerf = DrawerPerf()) {
        self.perf = perf
        dragFrames = DragFrames(perf: perf)
    }

    /// Whether both iPad columns fit beside a readable conversation.
    private var bothColumnsFit: Bool {
        containerWidth - leadingWidth - trailingWidth >= Self.narrowestConversation
    }
    /// Which workspaces are open, per computer, for the life of the process.
    ///
    /// Collapsed is the default -- the set starts empty -- because a list of
    /// five workspaces each holding a dozen sessions is not a list anybody can
    /// read. Kept here rather than in the sidebar so that a switch to another
    /// computer and back finds its groups as they were left.
    private var expandedByHost: [String: Set<String>] = [:]

    private var dragOrigin: CGFloat = 0

    /// Whether the sidebar is the one out.
    var settledOpen: Bool { settled == .leading }
    /// Whether the turn index is the one out.
    var trailingOpen: Bool { settled == .trailing }

    // MARK: Opening and closing

    func open() { settle(to: 1) }
    func openTrailing() {
        guard trailingAvailable else { return }
        settle(to: -1)
    }
    func close() { settle(to: 0) }

    func toggle(compact: Bool) {
        if compact {
            settle(to: settledOpen ? 0 : 1)
        } else {
            withMizarAnimation(.mizarSmooth) {
                pinnedVisible.toggle()
                // On a window too narrow for both, the column coming in asks
                // the other to step aside -- the way Mail trades its sidebar
                // for the message list.
                if pinnedVisible, !bothColumnsFit { indexPinnedVisible = false }
            }
        }
    }

    func toggleTrailing(compact: Bool) {
        if compact {
            if trailingOpen { close() } else { openTrailing() }
        } else {
            withMizarAnimation(.mizarSmooth) {
                indexPinnedVisible.toggle()
                if indexPinnedVisible, !bothColumnsFit { pinnedVisible = false }
            }
        }
    }

    /// Put it somewhere without animating, for the first frame.
    func place(open: Bool) {
        cancelSettleEnd()
        settleGeneration &+= 1
        goal = open ? 1 : 0
        motion.stop()
        _ = dragFrames.stop()
        setActivity(dragging: false, settling: false)
        gate.still = true
        show(goal)
        stopPlaying()
        settled = open ? .leading : nil
    }

    // MARK: Dragging

    /// Whether a horizontal drag in this direction can change the drawers.
    ///
    /// One sign, one answer: a drawer that is already out can only be put
    /// away, and a closed shell can open the sidebar to the right or the turn
    /// index to the left. The pan asks this when the axis first becomes clear,
    /// not once per touch, so a gesture can be reversed during an animation.
    ///
    /// - Parameter dx: positive towards the sidebar, negative towards the index.
    /// - Returns: whether the shell should take the drag.
    func canDrag(towards dx: CGFloat) -> Bool {
        if goal > 0.01 {
            // Sidebar out or arriving: only left puts it back.
            return dx < 0
        }
        if goal < -0.01 {
            // Index out or arriving: only right puts it back.
            return dx > 0
        }
        return dx > 0 || trailingAvailable
    }

    func beginDrag() {
        if perf.enabled {
            perf.nextGesture()
            perf.event("touch.begin", drawerProgressPermille(progress))
        }
        cancelSettleEnd()
        setActivity(dragging: true, settling: false)
        // Where the card is drawn, not where the settle was going. The finger
        // adds to that, so grabbing a card mid-flight does not jump it to the
        // settle's destination.
        if let state = motion.interruptPath(playbackStart: firstDrawerPlaybackStart()) {
            dragOrigin = state.position
            show(state.position)
        } else {
            dragOrigin = progress
        }
        stopPlaying()
        settleGeneration &+= 1
        resignKeyboard()
        // The card is already at `progress`. A later finger position equal to
        // some earlier drag must still draw: the settle has moved the card
        // since that value was last on screen.
        dragFrames.arm(drawn: progress)
        dragFrames.start(drawing: { [weak self] value in
            self?.show(value)
        })
    }

    /// Follow the finger.
    ///
    /// The touch only stores the position. `dragFrames` draws it on the next
    /// frame, so the display is asked for 80–120 Hz for as long as the finger
    /// is down. There is no spring under the touch: one used to lag a fast
    /// swipe, and drawing from the touch itself never asked ProMotion to leave
    /// 60 Hz. The release still springs, in `settle`.
    ///
    /// - Parameter points: the horizontal translation since the drag began.
    func drag(by points: CGFloat) {
        let raw = dragOrigin + fraction(points)
        // A drag that started with a drawer out may close it but not carry on
        // through into the other one; a drag that started closed may open
        // either, the index only where there is one.
        let low: CGFloat = dragOrigin > 0.01 || !trailingAvailable ? 0 : -1
        let high: CGFloat = dragOrigin < -0.01 ? 0 : 1
        // Past either end the card still moves, less the further it goes: the
        // edge is felt, not hit.
        let banded: CGFloat
        if raw > high {
            banded = high + rubberBand(raw - high)
        } else if raw < low {
            banded = low - rubberBand(low - raw)
        } else {
            banded = raw
        }
        goal = banded
        dragFrames.store(banded)
        if perf.enabled {
            perf.event("touch.store", drawerProgressPermille(banded))
        }
    }

    /// Draw the position the finger stored, if it is new.
    ///
    /// The display link draws by this same rule. A test calls it so the check
    /// does not have to wait for the screen.
    func drawStoredDragFrame() {
        guard isDragging, let value = dragFrames.take() else { return }
        show(value)
    }

    /// Whether a finger-down display link is currently asking for frames.
    var isRequestingDragFrames: Bool { dragFrames.isRunning }

    /// The frame-rate range the finger-down link asked for, while it is running.
    var requestedDragFrameRate: CAFrameRateRange? { dragFrames.rateIfRunning }

    /// Let go.
    ///
    /// The display link is stopped before the settle's keyframes are added,
    /// and the last stored position is drawn while the gesture is still a
    /// move, so the spring leaves from where the finger is.
    ///
    /// - Parameter velocity: the finger's speed in points per second.
    func endDrag(velocity: CGFloat) {
        let flushSpan = perf.begin("release.flush")
        if let pending = dragFrames.stop() {
            show(pending)
            if perf.enabled {
                perf.event(
                    "release.flush",
                    1,
                    drawerProgressPermille(pending),
                )
            }
        } else if perf.enabled {
            perf.event(
                "release.flush",
                0,
                0,
            )
        }
        perf.end(flushSpan)
        let speed = fraction(velocity)
        // Where a flick would carry it, a tenth of a second on. Deciding on the
        // projection rather than the position is what lets a short quick flick
        // open a drawer and a long slow drag that changes its mind close it.
        let projected = goal + speed * 0.12
        let target: CGFloat
        // A flick that closes one drawer never throws the card on into the
        // other: only a drag that began closed, or on that side, may end there.
        if projected > 0.5, dragOrigin > -0.01 {
            target = 1
        } else if projected < -0.5, trailingAvailable, dragOrigin < 0.01 {
            target = -1
        } else {
            target = 0
        }
        settle(to: target, velocity: speed)
    }

    // MARK: Drawing

    /// Draw the drawers from now on, starting where they are.
    func attach(_ surface: DrawerSurface) {
        surfaces.removeAll { $0.surface == nil || $0.surface === surface }
        surfaces.append(WeakSurface(surface: surface))
        surface.show(progress: progress)
    }

    private func firstDrawerPlaybackStart() -> CFTimeInterval? {
        for entry in surfaces {
            if let start = entry.surface?.drawerPlaybackStart {
                return start
            }
        }
        return nil
    }

    private func show(_ value: CGFloat) {
        progress = value
        for entry in surfaces { entry.surface?.show(progress: value) }
    }

    private func play(_ path: DrawerPath) {
        progress = path.target
        for entry in surfaces { entry.surface?.play(path) }
    }

    private func stopPlaying() {
        for entry in surfaces { entry.surface?.stopPlaying() }
    }

    /// Points as a fraction of the drawer they move.
    private func fraction(_ points: CGFloat) -> CGFloat {
        // The side is the one the card is already towards, or the one the
        // finger is heading for when it is closed.
        let towardsTrailing = goal < -0.001 || (abs(goal) <= 0.001 && points < 0)
        return points / max(1, towardsTrailing ? trailingWidth : leadingWidth)
    }

    /// - Parameter velocity: the finger's, in progress per second, when thrown;
    ///   `nil` keeps whatever speed the drawers already have.
    private func settle(to target: CGFloat, velocity: CGFloat? = nil) {
        if drawersStill, progress == target {
            if target != 0 { resignKeyboard() }
            return
        }
        // From where the drawers are drawn right now and as fast as they are
        // moving: mid-drag, mid-settle or still.
        let interrupted = motion.interruptPath(playbackStart: firstDrawerPlaybackStart())
        let now = interrupted ?? (position: progress, velocity: 0)
        let distance = target - now.position
        let launch = abs(distance) > 0.001 ? velocity ?? now.velocity : 0
        if target != 0 { resignKeyboard() }
        goal = target
        // The finger's display link does not run under the keyframes.
        _ = dragFrames.stop()
        // Still moving, before `stopPlaying` draws. The finger is already up,
        // so `isDragging` is false. This frame stays a move: at rest the
        // sidebars go through `UIView.transform` and their trees lay out.
        // The card scale stays on the layer. A view transform on the card
        // shortens the page's safe area, and the page jumps down once it
        // is home.
        cancelSettleEnd()
        settleGeneration &+= 1
        let generation = settleGeneration
        setActivity(dragging: false, settling: true)
        // A programmatic interruption starts the replacement at the CA clock's
        // current point, not at the old animation's target model.
        if interrupted != nil {
            show(now.position)
        }
        stopPlaying()
        let buildSpan = perf.begin("release.build")
        let path = DrawerPath(from: now.position, to: target, velocity: launch, reduced: Motion.reduced)
        perf.end(buildSpan)
        if perf.enabled {
            perf.event("release.build", path.samples.count)
        }
        motion.playing(path)
        let playSpan = perf.begin("release.play")
        if path.samples.count > 1 {
            play(path)
        } else {
            show(target)
        }
        if perf.enabled {
            perf.event("release.play", path.samples.count)
        }
        perf.end(playSpan)
        settled = target > 0.5 ? .leading : (target < -0.5 ? .trailing : nil)
        scheduleSettleEnd(path: path, generation: generation)
    }

    /// Set the complete authoritative motion state in one place. The observed
    /// boundary is derived only after both flags are updated, so drag-to-play
    /// and reverse grabs keep it false without a duplicate notification.
    private func setActivity(dragging: Bool, settling: Bool) {
        if isDragging != dragging {
            isDragging = dragging
        }
        if isSettling != settling {
            isSettling = settling
        }
        if isDragging || isSettling {
            if gate.still {
                gate.still = false
            }
            if drawersStill {
                drawersStill = false
            }
        } else if !drawersStill {
            drawersStill = true
        }
    }

    private func cancelSettleEnd() {
        settleTask?.cancel()
        settleTask = nil
    }

    /// Wait for CA's actual delayed start once, at the path's original deadline.
    private func scheduleSettleEnd(path: DrawerPath, generation: Int) {
        guard path.duration > 0 else {
            finishSettle(generation: generation, endTime: path.endTime)
            return
        }
        settleTask = Task { @MainActor [weak self] in
            do {
                try await Self.wait(until: path.endTime)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, settleGeneration == generation else { return }

            let deadline = max(path.beginTime, firstDrawerPlaybackStart() ?? 0) + path.duration
            do {
                try await Self.wait(until: deadline)
            } catch {
                return
            }
            guard !Task.isCancelled, settleGeneration == generation else { return }
            finishSettle(generation: generation, endTime: deadline)
        }
    }

    private static func wait(until deadline: CFTimeInterval) async throws {
        while true {
            let remaining = deadline - CACurrentMediaTime()
            guard remaining > 0 else { return }
            try await Task.sleep(for: .seconds(remaining))
        }
    }

    private func finishSettle(generation: Int, endTime: CFTimeInterval) {
        guard settleGeneration == generation, !isDragging, isSettling else { return }
        motion.stop()
        settleTask = nil
        if perf.enabled {
            perf.event(
                "settle.end",
                drawerDurationMicroseconds(CACurrentMediaTime() - endTime),
                drawerProgressPermille(progress),
            )
        }
        for entry in surfaces { entry.surface?.finishSettle() }
        setActivity(dragging: false, settling: false)
        let completedGeneration = settleGeneration
        // The object gate remains one turn behind the observed still boundary.
        Task { @MainActor [weak self] in
            guard let self,
                  settleGeneration == completedGeneration,
                  !isDragging,
                  !isSettling
            else { return }
            gate.still = true
        }
    }

    private func rubberBand(_ overshoot: CGFloat) -> CGFloat {
        let limit: CGFloat = 0.08
        return limit * (1 - 1 / (overshoot * 3 / limit + 1))
    }

    private func resignKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: Workspaces

    func expanded(for hostId: String?) -> Set<String> {
        expandedByHost[hostId ?? ""] ?? []
    }

    func setExpanded(_ expanded: Set<String>, for hostId: String?) {
        expandedByHost[hostId ?? ""] = expanded
    }
}

// MARK: - The springs

/// Something that draws the drawers: the shell's container, the toggle's glyph.
@MainActor
protocol DrawerSurface: AnyObject {
    /// Draw the drawers at this progress, now, without animating.
    func show(progress: CGFloat)
    /// Keep the visual model at the path's first sample and submit all samples
    /// for CA to begin when it commits the transaction.
    func play(_ path: DrawerPath)
    /// CA's media start time, 0 while unsubmitted, or nil without an animation.
    var drawerPlaybackStart: CFTimeInterval? { get }
    /// Commit the in-flight animation's endpoint and remove it atomically.
    func finishSettle()
    /// Stop a settle that is playing. The caller shows where it was next.
    func stopPlaying()
}

extension DrawerSurface {
    var drawerPlaybackStart: CFTimeInterval? { nil }
    func finishSettle() { stopPlaying() }
}

private struct WeakSurface {
    weak var surface: DrawerSurface?
}

/// A settle, as a curve: where the drawers are at every path-relative instant,
/// and the same curve sampled once per 120 Hz frame for Core
/// Animation to play.
///
/// The spring is the one SwiftUI ran, `interpolatingSpring(duration: 0.42,
/// bounce: 0)`: critically damped, so it has a closed form and the drawers'
/// position and speed at any instant are exact -- which is what lets a finger
/// take the card over mid-flight without a jump. Under Reduce Motion it is
/// `mizarFade`'s ease in and out over 0.22 s.
struct DrawerPath {
    static let rate: Double = 120
    private static let omega = 2 * Double.pi / 0.42
    private static let fadeDuration: Double = 0.22

    let start: CGFloat
    let target: CGFloat
    let velocity: CGFloat
    let reduced: Bool
    /// Fallback when the surface cannot report CA's actual commit time.
    let beginTime: CFTimeInterval
    let duration: CFTimeInterval
    /// One value per frame, from `beginTime`; the last is `target`.
    let samples: [CGFloat]

    init(from start: CGFloat, to target: CGFloat, velocity: CGFloat, reduced: Bool) {
        self.start = start
        self.target = target
        let distance = Double(target - start)
        let direction: Double = distance < 0 ? -1 : 1
        let projected = Double(velocity) * direction
        // Keeping this projection within omega * distance keeps b = v0 + omega*x0
        // aligned with the initial offset, so the critically damped spring cannot cross.
        let bounded = distance == 0
            ? 0
            : min(max(0, projected), Self.omega * abs(distance))
        self.velocity = reduced ? 0 : CGFloat(bounded * direction)
        self.reduced = reduced
        beginTime = CACurrentMediaTime()
        var duration: Double = 0
        if abs(distance) > 0.0005 || abs(Double(self.velocity)) > 0.02 {
            if reduced {
                duration = Self.fadeDuration
            } else {
                // Until it is within half a thousandth and nearly still, as the
                // display-link spring stopped; never more than two seconds.
                let step = 1 / Self.rate
                var t = step
                while t < 2 {
                    let (x, v) = Self.spring(start - target, self.velocity, at: t)
                    if abs(x) < 0.0005, abs(v) < 0.02 { break }
                    t += step
                }
                duration = t
            }
        }
        let frames = Int((duration * Self.rate).rounded(.up))
        self.duration = Double(frames) / Self.rate
        var samples: [CGFloat] = []
        samples.reserveCapacity(frames + 1)
        for frame in 0...frames {
            samples.append(frame == frames ? target : CGFloat(Self.value(
                start: start, target: target, velocity: self.velocity, reduced: reduced,
                at: Double(frame) / Self.rate,
            ).position))
        }
        self.samples = samples
    }

    /// Where the drawers are, and how fast they move, at a media time.
    func state(at time: CFTimeInterval) -> (position: CGFloat, velocity: CGFloat) {
        let t = time - beginTime
        guard t < duration else { return (target, 0) }
        let state = Self.value(start: start, target: target, velocity: velocity, reduced: reduced, at: max(0, t))
        return (CGFloat(state.position), CGFloat(state.velocity))
    }

    var endTime: CFTimeInterval { beginTime + duration }

    private static func value(
        start: CGFloat,
        target: CGFloat,
        velocity: CGFloat,
        reduced: Bool,
        at t: Double,
    ) -> (position: Double, velocity: Double) {
        if reduced {
            let u = min(1, max(0, t / fadeDuration))
            let eased = u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2
            let slope = (u < 0.5 ? 4 * u : 2 * (-2 * u + 2)) / fadeDuration
            let distance = Double(target - start)
            return (Double(start) + distance * eased, distance * slope)
        }
        let (x, v) = spring(start - target, velocity, at: t)
        return (Double(target) + x, v)
    }

    /// The critically damped spring's offset from rest and its speed.
    private static func spring(_ x0: CGFloat, _ v0: CGFloat, at t: Double) -> (Double, Double) {
        let a = Double(x0)
        let b = Double(v0) + omega * a
        let decay = exp(-omega * t)
        return ((a + b * t) * decay, (b - omega * (a + b * t)) * decay)
    }
}

/// Frames for a finger that is down.
///
/// ProMotion stays at the cadence something has asked for. The touch callback
/// does not ask, so a drag that draws inside it keeps the phone near 60 Hz.
/// This link asks for 80–120 Hz, preferred 120, only while the finger is down.
/// It draws the stored position when that position changed, and it is
/// invalidated before the settle's keyframes are added. It does not integrate
/// a spring and it does not write `UIView.transform`.
@MainActor
private final class DragFrames: NSObject {
    private let perf: DrawerPerf
    private var link: CADisplayLink?
    private var stored: CGFloat?
    private var drawn: CGFloat?
    private var lastTimestamp: CFTimeInterval?
    private var onFrame: (CGFloat) -> Void = { _ in }

    init(perf: DrawerPerf) {
        self.perf = perf
        super.init()
    }

    var isRunning: Bool { link != nil }
    var rateIfRunning: CAFrameRateRange? { link?.preferredFrameRateRange }

    /// Begin asking for frames. `draw` runs on the main thread with a position
    /// that has not been drawn yet.
    func start(drawing: @escaping (CGFloat) -> Void) {
        onFrame = drawing
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The card is already showing `progress`. The next store draws only when
    /// the finger has moved somewhere else.
    func arm(drawn progress: CGFloat) {
        stored = progress
        drawn = progress
        lastTimestamp = nil
    }

    func store(_ progress: CGFloat) {
        stored = progress
    }

    /// Stop asking for frames. A position that was stored and not drawn yet
    /// comes back so the caller can draw it once before the settle.
    func stop() -> CGFloat? {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        return take()
    }

    func take() -> CGFloat? {
        guard let stored, stored != drawn else { return nil }
        drawn = stored
        return stored
    }

    @objc private func step(_ link: CADisplayLink) {
        let next = take()
        guard perf.enabled else {
            if let next { onFrame(next) }
            return
        }

        let spacing = lastTimestamp.map { link.timestamp - $0 } ?? 0
        lastTimestamp = link.timestamp
        guard let next else {
            perf.event(
                "drag.frame.skip",
                drawerDurationMicroseconds(spacing),
                drawerProgressPermille(stored ?? drawn ?? 0),
            )
            return
        }

        perf.event(
            "drag.frame",
            drawerDurationMicroseconds(spacing),
            drawerProgressPermille(next),
        )
        let showSpan = perf.begin("drag.frame.show")
        onFrame(next)
        perf.end(showSpan)
    }
}

/// Where a settle Core Animation is playing, so a finger can take the card
/// over at the position and speed the render server has actually reached.
///
/// The drag itself does not come through here. A display-link spring under
/// the finger (`interactiveSpring(response: 0.14, dampingFraction: 0.86)`)
/// lagged a fast swipe by about `2ζv/ω` — tens of points at a flick — and
/// wrote the card's geometry every frame.
@MainActor
private final class DrawerMotion {
    private var path: DrawerPath?

    /// Remember a settle Core Animation is now playing.
    func playing(_ path: DrawerPath) {
        self.path = path
    }

    /// End a settle that is still playing. `nil` keeps the construction-time
    /// fallback, 0 means unsubmitted, and a media time is CA's actual start.
    func interruptPath(
        playbackStart: @autoclosure () -> CFTimeInterval?,
    ) -> (position: CGFloat, velocity: CGFloat)? {
        guard let path else { return nil }
        self.path = nil
        let start = playbackStart() ?? path.beginTime
        let elapsed = start == 0 ? 0 : max(0, CACurrentMediaTime() - start)
        guard elapsed < path.duration else { return nil }
        return path.state(at: path.beginTime + elapsed)
    }

    func stop() {
        path = nil
    }
}
