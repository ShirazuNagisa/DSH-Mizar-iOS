//
//  InterfaceTourAppearanceTests.swift
//  DSH-MizarTests
//
//  The tour's own appearance, checked where it is decided: the first frame is
//  already in its final place, the whole surface fades in once, repeat layout
//  does not replay that fade, and the mask follows the appearance. The tests
//  drive the real overlay in a window; they do not read the source.
//

import Foundation
import QuartzCore
import Testing
import UIKit
@testable import DSH_Mizar

@Suite("Interface tour appearance", .serialized)
@MainActor
struct InterfaceTourAppearanceTests {
    @Test("the first frame is placed before it fades, once")
    func firstFrameIsPlacedThenFades() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)

        let chrome = try #require(Chrome(overlay))
        #expect(!chrome.root.isHidden)
        #expect(chrome.root.alpha == 1, "a zero model alpha would block touches while the fade runs")
        #expect(!chrome.card.frame.isEmpty)
        #expect(chrome.card.frame.origin != .zero, "the card was not placed before it became visible")
        #expect(chrome.card.alpha == 1)
        let cardGeometryAnimations = chrome.cardGeometryAnimations
        #expect(
            cardGeometryAnimations.isEmpty,
            "the card must arrive in place, but geometry animations exist: \(cardGeometryAnimations)",
        )
        let dimLayer = try #require(chrome.dimLayer)
        #expect(
            dimLayer.animation(forKey: Chrome.pathAnimationKey) == nil,
            "the cutout must be in place without a path animation",
        )

        let fade = try #require(chrome.appearanceAnimation)
        #expect(abs(fade.duration - 0.22) < 0.001)
        #expect((fade.fromValue as? NSNumber)?.doubleValue == 0)
        #expect((fade.toValue as? NSNumber)?.doubleValue == 1)

        // Pass-through is live from the first frame, during the fade.
        let anchorPoint = fixture.anchorCenter(in: overlay.view)
        #expect(overlay.view.hitTest(anchorPoint, with: nil) == nil)
    }

    @Test("moving the anchor during the first fade updates the card in place")
    func firstFadeAnchorMoveUpdatesInPlace() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)

        let chrome = try #require(Chrome(overlay))
        let originalCard = chrome.card
        let originalFrame = originalCard.frame
        _ = try #require(chrome.appearanceAnimation, "the first fade must still be visible")

        fixture.moveNavigationAnchor(
            to: CGRect(x: 300, y: 500, width: 44, height: 44),
        )
        overlay.render(reduceMotion: false)

        let updatedChrome = try #require(Chrome(overlay))
        #expect(fixture.coordinator.step == .navigation)
        #expect(updatedChrome.card === originalCard)
        #expect(
            !updatedChrome.card.frame.equalTo(originalFrame),
            "moving the anchor must exercise a same-step geometry update",
        )
        let cardGeometryAnimations = updatedChrome.cardGeometryAnimations
        #expect(
            cardGeometryAnimations.isEmpty,
            "the same-step layout animated the card: \(cardGeometryAnimations)",
        )
        let dimLayer = try #require(updatedChrome.dimLayer)
        #expect(dimLayer.animation(forKey: Chrome.pathAnimationKey) == nil)
    }

    @Test("an off-screen target hides the covering chrome instead of blocking the drawer")
    func offscreenTargetHidesCoveringChrome() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)
        #expect(!overlay.view.isHidden)

        // The target has been pushed fully past the trailing edge, but its
        // eight-point cutout halo still reaches into the window. That halo must
        // not keep the dim mask and card on screen over the sidebar.
        fixture.moveNavigationAnchor(to: CGRect(x: 407, y: 80, width: 120, height: 47))
        overlay.render(reduceMotion: false)

        #expect(overlay.view.isHidden, "an off-screen target left the blocking chrome up")
        #expect(!overlay.view.isUserInteractionEnabled)
        // The containing view's hit test must now fall through to what is
        // underneath instead of landing on the hidden tour overlay.
        let hit = overlay.view.superview?.hitTest(CGPoint(x: 20, y: 20), with: nil)
        #expect(hit !== overlay.view)
    }

    @Test("a target whose centre is still on screen keeps the chrome visible")
    func partiallyVisibleTargetKeepsChrome() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)

        fixture.moveNavigationAnchor(to: CGRect(x: 370, y: 80, width: 44, height: 44))
        overlay.render(reduceMotion: false)

        #expect(!overlay.view.isHidden, "a mostly visible target lost its highlight")
        #expect(overlay.view.isUserInteractionEnabled)
    }

    @Test("a repeated layout does not replay the appearance")
    func repeatedLayoutDoesNotReplay() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)

        let chrome = try #require(Chrome(overlay))
        let placed = chrome.card.frame
        let fadeFinished = await eventually {
            chrome.appearanceAnimation == nil
        }
        try #require(fadeFinished, "the fade outlived its 0.22 s")

        overlay.render(reduceMotion: false)
        #expect(chrome.appearanceAnimation == nil, "a repeat render replayed the fade")
        #expect(chrome.card.frame.equalTo(placed))

        overlay.view.layoutIfNeeded()
        #expect(chrome.appearanceAnimation == nil, "a layout pass replayed the fade")
    }

    @Test("after the chrome is hidden, it fades in again from its new place")
    func hiddenChromeFadesInAgain() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)

        let chrome = try #require(Chrome(overlay))
        fixture.coordinator.finish()
        overlay.render(reduceMotion: false)
        #expect(chrome.root.isHidden, "finishing the tour left the mask on screen")

        fixture.coordinator.requestReplay()
        // Snapshot cases run alongside this suite and can occupy the main actor.
        let restarted = await eventually(timeout: 20) {
            fixture.coordinator.active
        }
        try #require(restarted, "the replay did not become active")
        overlay.render(reduceMotion: false)

        let replayedChrome = try #require(Chrome(overlay))
        #expect(replayedChrome.root === chrome.root)
        #expect(replayedChrome.card !== chrome.card, "the replay reused the unloaded card")
        #expect(chrome.card.superview == nil, "the old card was left in the view tree")
        #expect(replayedChrome.card.superview != nil)
        #expect(!replayedChrome.root.isHidden)
        #expect(!replayedChrome.card.frame.isEmpty)
        let cardGeometryAnimations = replayedChrome.cardGeometryAnimations
        #expect(
            cardGeometryAnimations.isEmpty,
            "the returning card animated its geometry: \(cardGeometryAnimations)",
        )
        let dimLayer = try #require(replayedChrome.dimLayer)
        #expect(dimLayer.animation(forKey: Chrome.pathAnimationKey) == nil)
        let fade = try #require(replayedChrome.appearanceAnimation)
        #expect(abs(fade.duration - 0.22) < 0.001)
    }

    @Test("repeating the same layout keeps an in-flight mask path animation")
    func stepChangeMaskAnimationSurvivesRepeatedLayout() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)

        let chrome = try #require(Chrome(overlay))
        let dimLayer = try #require(chrome.dimLayer)
        #expect(dimLayer.animation(forKey: Chrome.pathAnimationKey) == nil)

        fixture.registerNewControlsAnchor()
        fixture.coordinator.next()
        #expect(fixture.coordinator.step == .newControls)
        overlay.render(reduceMotion: false)

        let pathAnimation = try #require(
            dimLayer.animation(forKey: Chrome.pathAnimationKey) as? CABasicAnimation,
            "changing steps did not animate the mask to the new target",
        )
        #expect(pathAnimation.keyPath == "path")

        let beginTime = pathAnimation.beginTime
        overlay.view.setNeedsLayout()
        overlay.view.layoutIfNeeded()
        let retainedAnimation = try #require(
            dimLayer.animation(forKey: Chrome.pathAnimationKey) as? CABasicAnimation,
            "same-geometry layout canceled the in-flight mask path animation",
        )
        #expect(retainedAnimation.beginTime == beginTime)
        #expect(retainedAnimation.duration == pathAnimation.duration)
    }

    @Test("Reduce Motion shows the tour without fading it")
    func reducedMotionSkipsTheFade() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay(reduceMotion: true)
        overlay.render(reduceMotion: true)

        let chrome = try #require(Chrome(overlay))
        #expect(!chrome.root.isHidden)
        #expect(!chrome.card.frame.isEmpty)
        #expect(chrome.appearanceAnimation == nil)
        let dimLayer = try #require(chrome.dimLayer)
        #expect(dimLayer.animation(forKey: Chrome.pathAnimationKey) == nil)
    }

    @Test("the mask follows the appearance")
    func maskFollowsTheAppearance() async throws {
        let fixture = try await Fixture.make()
        defer { fixture.tearDown() }
        let overlay = fixture.attachOverlay()
        overlay.render(reduceMotion: false)
        let chrome = try #require(Chrome(overlay))

        fixture.window.overrideUserInterfaceStyle = .dark
        fixture.window.layoutIfNeeded()
        overlay.render(reduceMotion: false)
        let dimLayer = try #require(chrome.dimLayer)
        let darkApplied = await eventually {
            overlay.render(reduceMotion: false)
            return abs((dimLayer.fillColor?.alpha ?? 0) - 0.62) < 0.01
        }
        try #require(darkApplied)

        fixture.window.overrideUserInterfaceStyle = .light
        fixture.window.layoutIfNeeded()
        overlay.render(reduceMotion: false)
        let lightApplied = await eventually {
            overlay.render(reduceMotion: false)
            return abs((dimLayer.fillColor?.alpha ?? 0) - 0.40) < 0.01
        }
        try #require(lightApplied)
    }

    #if DEBUG
    @Test("ordinary debug fixtures do not restore a conversation tour")
    func ordinaryFixtureSuppressesRestoredConversationTour() async throws {
        let fixture = try makeRestoredConversationFixture(
            arguments: ["DSH-Mizar", "-mizarFixture"],
        )
        defer { fixture.tearDown() }

        #expect(!fixture.coordinator.shouldAutomaticallyStart)
        #expect(!fixture.coordinator.isWaitingForConversation)

        fixture.coordinator.update(context: liveSessionContext)
        fixture.coordinator.setHostReady(true)
        try await Task.sleep(for: .milliseconds(400))

        #expect(fixture.coordinator.step == .turns)
        #expect(!fixture.coordinator.active)
    }
    #endif

    @Test("the tour fixture explicitly opts into a restored conversation")
    func explicitTourFixtureRestoresConversation() throws {
        let fixture = try makeRestoredConversationFixture(
            arguments: [
                "DSH-Mizar",
                "-mizarFixture",
                "-mizarTestInterfaceTour",
            ],
        )
        defer { fixture.tearDown() }

        fixture.coordinator.update(context: liveSessionContext)
        fixture.coordinator.setHostReady(true)

        #expect(fixture.coordinator.step == .turns)
        #expect(fixture.coordinator.active)
    }

    @Test("a real launch waits for a session before restoring conversation")
    func realLaunchWaitsBeforeRestoringConversation() throws {
        let fixture = try makeRestoredConversationFixture(
            arguments: ["DSH-Mizar"],
        )
        defer { fixture.tearDown() }

        fixture.coordinator.setHostReady(true)
        #expect(!fixture.coordinator.active)
        #expect(fixture.coordinator.isWaitingForConversation)

        fixture.coordinator.update(context: liveSessionContext)
        #expect(fixture.coordinator.step == .turns)
        #expect(fixture.coordinator.active)
    }

    private var liveSessionContext: InterfaceTourCoordinator.Context {
        var context = InterfaceTourCoordinator.Context()
        context.liveSessionSelected = true
        return context
    }

    private func makeRestoredConversationFixture(
        arguments: [String],
    ) throws -> RestoredConversationFixture {
        let suiteName = "InterfaceTourRestoredConversationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(false, forKey: "mizar.interfaceTour.completed")
        defaults.set(
            InterfaceTourCoordinator.Step.turns.rawValue,
            forKey: "mizar.interfaceTour.step",
        )

        return RestoredConversationFixture(
            suiteName: suiteName,
            defaults: defaults,
            coordinator: InterfaceTourCoordinator(
                defaults: defaults,
                arguments: arguments,
            ),
        )
    }
}

// MARK: - Harness

@MainActor
private struct RestoredConversationFixture {
    let suiteName: String
    let defaults: UserDefaults
    let coordinator: InterfaceTourCoordinator

    func tearDown() {
        coordinator.setHostReady(false)
        defaults.removePersistentDomain(forName: suiteName)
    }
}

/// The overlay's three surfaces, found through its view tree so the test does
/// not depend on private storage.
@MainActor
private struct Chrome {
    static let pathAnimationKey = "interfaceTour.path"
    static let appearanceAnimationKey = "interfaceTour.appearance"

    let root: UIView
    let dim: UIView
    let card: UIView

    init?(_ controller: UIViewController) {
        let root = controller.view!
        guard let dim = root.subviews.first(where: { view in
            view.layer.sublayers?.contains { $0 is CAShapeLayer } ?? false
        }) else { return nil }
        guard let card = root.subviews.first(where: { $0 !== dim }) else { return nil }
        self.root = root
        self.dim = dim
        self.card = card
    }

    var dimLayer: CAShapeLayer? {
        dim.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.first
    }

    var appearanceAnimation: CABasicAnimation? {
        root.layer.animation(forKey: Self.appearanceAnimationKey) as? CABasicAnimation
    }

    var cardGeometryAnimations: [String] {
        guard let keys = card.layer.animationKeys() else { return [] }
        return keys.flatMap { key -> [String] in
            guard let animation = card.layer.animation(forKey: key) else { return [] }
            return Self.geometryAnimations(animation, layerKey: key)
        }
    }

    private static func geometryAnimations(
        _ animation: CAAnimation,
        layerKey: String,
    ) -> [String] {
        if let group = animation as? CAAnimationGroup {
            return (group.animations ?? []).flatMap {
                geometryAnimations($0, layerKey: layerKey)
            }
        }
        guard let property = animation as? CAPropertyAnimation else { return [] }
        if let keyPath = property.keyPath, isGeometryKeyPath(keyPath) {
            return ["\(layerKey) [keyPath=\(keyPath)]"]
        }
        if isGeometryKeyPath(layerKey) {
            return ["\(layerKey) [keyPath=\(property.keyPath ?? "nil")]"]
        }
        return []
    }

    private static func isGeometryKeyPath(_ keyPath: String) -> Bool {
        ["frame", "position", "bounds", "transform"].contains {
            keyPath == $0 || keyPath.hasPrefix("\($0).")
        }
    }
}

@MainActor
private final class Fixture {
    let suiteName: String
    let defaults: UserDefaults
    let window: UIWindow
    let host: UIViewController
    let coordinator: InterfaceTourCoordinator
    let anchor: UIView
    let newControlsAnchor: UIView
    private var overlays: [InterfaceTourOverlayController] = []

    init(
        suiteName: String,
        defaults: UserDefaults,
        window: UIWindow,
        host: UIViewController,
        coordinator: InterfaceTourCoordinator,
        anchor: UIView,
        newControlsAnchor: UIView,
    ) {
        self.suiteName = suiteName
        self.defaults = defaults
        self.window = window
        self.host = host
        self.coordinator = coordinator
        self.anchor = anchor
        self.newControlsAnchor = newControlsAnchor
    }

    static func make() async throws -> Fixture {
        let suiteName = "InterfaceTourAppearanceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)

        let coordinator = InterfaceTourCoordinator(defaults: defaults)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()

        let anchor = UIView(frame: CGRect(x: 24, y: 100, width: 44, height: 44))
        anchor.backgroundColor = .systemBlue
        host.view.addSubview(anchor)
        coordinator.anchors.register(anchor, for: [.sidebarToggle])

        let newControlsAnchor = UIView(
            frame: CGRect(x: 180, y: 180, width: 60, height: 44),
        )
        newControlsAnchor.backgroundColor = .systemGreen
        host.view.addSubview(newControlsAnchor)

        coordinator.update(context: InterfaceTourCoordinator.Context())
        coordinator.setHostReady(true)
        let fixture = Fixture(
            suiteName: suiteName,
            defaults: defaults,
            window: window,
            host: host,
            coordinator: coordinator,
            anchor: anchor,
            newControlsAnchor: newControlsAnchor,
        )
        // Snapshot cases run alongside this suite and can occupy the main actor.
        let started = await eventually(timeout: 20) {
            coordinator.active
        }
        if !started {
            fixture.tearDown()
        }
        try #require(started, "the automatic tour did not start")
        return fixture
    }

    func attachOverlay(reduceMotion: Bool = false) -> InterfaceTourOverlayController {
        let overlay = InterfaceTourOverlayController(
            coordinator: coordinator,
            reduceMotion: reduceMotion,
        )
        host.addChild(overlay)
        overlay.view.frame = host.view.bounds
        host.view.addSubview(overlay.view)
        overlay.didMove(toParent: host)
        overlay.view.layoutIfNeeded()
        overlays.append(overlay)
        return overlay
    }

    func registerNewControlsAnchor() {
        coordinator.anchors.register(newControlsAnchor, for: [.newControls])
    }

    func moveNavigationAnchor(to frame: CGRect) {
        anchor.frame = frame
        anchor.setNeedsLayout()
        anchor.layoutIfNeeded()
        coordinator.anchors.updateLayout()
    }

    func anchorCenter(in overlayView: UIView) -> CGPoint {
        let point = CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY)
        let inHost = host.view.convert(point, from: anchor)
        return overlayView.convert(inHost, from: host.view)
    }

    func tearDown() {
        coordinator.setHostReady(false)
        for overlay in overlays.reversed() {
            overlay.willMove(toParent: nil)
            overlay.view.removeFromSuperview()
            overlay.removeFromParent()
        }
        overlays.removeAll()
        window.overrideUserInterfaceStyle = .unspecified
        window.isHidden = true
        window.rootViewController = nil
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
private func eventually(
    timeout: TimeInterval = 2,
    pollInterval: Duration = .milliseconds(20),
    _ condition: @escaping @MainActor () -> Bool,
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        if condition() {
            return true
        }
        if Date() >= deadline {
            return false
        }
        do {
            try await Task.sleep(for: pollInterval)
        } catch {
            return false
        }
    }
}
