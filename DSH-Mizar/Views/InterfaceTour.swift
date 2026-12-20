//
//  InterfaceTour.swift
//  DSH-Mizar
//
//  The first-use interface guide: two short chapters drawn over the app's real
//  controls.
//

import SwiftUI
import UIKit

enum InterfaceTourAnchor: String, Hashable, Sendable {
    case mainCard
    case sidebarToggle
    case computerSelector
    case agentSelector
    case newControls
    case settings
    case sessionTitle
    case turnIndexToggle
    case turnsContent
    case model
    case composerField
    case enhance
    case commands
}

struct InterfaceTourDrawerRequest: Equatable {
    enum Destination: Equatable {
        case leading
        case trailing
        case closed
    }

    let id: Int
    let destination: Destination
}

@MainActor
@Observable
final class InterfaceTourCoordinator {
    static let shared = InterfaceTourCoordinator()

    enum Chapter: String, Sendable {
        case navigation
        case conversation
    }

    enum Step: String, CaseIterable, Sendable {
        case navigation
        case computer
        case agent
        case newControls
        case settings
        case turns
        case model
        case enhance
        case commands

        var chapter: Chapter {
            switch self {
            case .navigation, .computer, .agent, .newControls, .settings:
                .navigation
            case .turns, .model, .enhance, .commands:
                .conversation
            }
        }
    }

    struct Context: Equatable {
        var liveSessionSelected = false
        var isConnected = false
        var hasComputerAlternative = false
        var hasAgentAlternative = false
        var hasModelChoice = false
        var modelChoicePending = false
        var canAttach = false
        var canUseSkills = false
        var hasTurns = false
        var leadingVisible = false
        var trailingVisible = false
        var compact = true
        var blockingPresentation = false
        var drawersMoving = false
    }

    private enum Key {
        static let completed = "mizar.interfaceTour.completed"
        static let step = "mizar.interfaceTour.step"
        static let chapter = "mizar.interfaceTour.chapter"
        static let manualReplay = "mizar.interfaceTour.manualReplay"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let suppressesAutomaticTour: Bool
    @ObservationIgnored let anchors = InterfaceTourAnchorRegistry()
    @ObservationIgnored private var automaticStartTask: Task<Void, Never>?
    @ObservationIgnored private var capabilityWaitTask: Task<Void, Never>?

    private(set) var active = false
    private(set) var chapter: Chapter = .navigation
    private(set) var step: Step?
    private(set) var awaitingConversation = false
    private(set) var requestedDrawer: InterfaceTourDrawerRequest?
    private(set) var anchorRevision = 0
    private(set) var context = Context()
    private(set) var completed: Bool
    private(set) var manualReplay: Bool
    private(set) var composerFocused = false

    private var hostIsReady = false
    private var sceneIsActive = true
    private var modalPresented = false
    private var externalRouteSuppressed = false
    private enum EnhancementState {
        case unknown
        case available
        case unavailable
    }

    private var enhancementState: EnhancementState = .unknown
    private var drawerRequestID = 0
    private var didArmAutomaticStart = false
    private var navigationDrawerWasOpen = false

    init(
        defaults: UserDefaults = .standard,
        arguments: [String] = ProcessInfo.processInfo.arguments,
    ) {
        self.defaults = defaults
        suppressesAutomaticTour = Self.suppressesAutomaticTour(in: arguments)
        completed = defaults.bool(forKey: Key.completed)
        manualReplay = defaults.bool(forKey: Key.manualReplay)

        if let raw = defaults.string(forKey: Key.chapter),
           let stored = Chapter(rawValue: raw) {
            chapter = stored
        }
        if let raw = defaults.string(forKey: Key.step),
           let stored = Step(rawValue: raw) {
            step = stored
            chapter = stored.chapter
        }

        if Self.resetRequested(in: arguments) {
            completed = false
            manualReplay = true
            awaitingConversation = false
            chapter = .navigation
            step = .navigation
            persist()
        } else if !completed,
                  step?.chapter == .conversation,
                  !suppressesAutomaticTour {
            awaitingConversation = true
        }

        anchors.didChange = { [weak self] in
            self?.anchorRevision &+= 1
        }
    }

    var shouldAutomaticallyStart: Bool {
        guard !active, !externalRouteSuppressed, !suppressesAutomaticTour else {
            return false
        }
        return manualReplay || !completed
    }

    var isWaitingForConversation: Bool {
        awaitingConversation && !context.liveSessionSelected
    }

    var chapterProgress: (current: Int, total: Int) {
        let steps = availableSteps(in: chapter)
        guard let step, let index = steps.firstIndex(of: step) else {
            return (0, steps.count)
        }
        return (index + 1, steps.count)
    }

    var isFinalStep: Bool {
        guard let step else { return false }
        let steps = availableSteps(in: chapter)
        return steps.last == step
    }

    var nextTitle: LocalizedStringKey {
        if step == .turns, !context.trailingVisible {
            return "Open Turns"
        }
        if isFinalStep {
            return chapter == .navigation ? "Continue" : "Done"
        }
        return "Next"
    }

    var targetAnchors: [InterfaceTourAnchor] {
        guard let step else { return [] }
        switch step {
        case .navigation:
            return [.sidebarToggle]
        case .computer:
            return [.computerSelector]
        case .agent:
            return [.agentSelector]
        case .newControls:
            return [.newControls]
        case .settings:
            return [.settings]
        case .turns:
            if context.trailingVisible {
                return [.turnsContent]
            }
            return context.compact ? [.sessionTitle] : [.turnIndexToggle]
        case .model:
            return [.model]
        case .enhance:
            return composerFocused ? [.enhance] : [.composerField]
        case .commands:
            return [.commands]
        }
    }

    var passThroughAnchors: [InterfaceTourAnchor] {
        guard let step else { return [] }
        if step == .navigation {
            return [.mainCard]
        }
        if step == .turns, !context.trailingVisible {
            return [.mainCard]
        }
        return []
    }

    var canSurface: Bool {
        active
            && hostIsReady
            && sceneIsActive
            && !modalPresented
            && !externalRouteSuppressed
            && !context.blockingPresentation
            && !context.drawersMoving
    }

    var canAdvance: Bool {
        active && !context.drawersMoving
    }

    func setHostReady(_ ready: Bool) {
        hostIsReady = ready
        if !ready {
            automaticStartTask?.cancel()
            automaticStartTask = nil
            didArmAutomaticStart = false
        }
        reconcile()
    }

    func setSceneActive(_ active: Bool) {
        sceneIsActive = active
        if !active {
            automaticStartTask?.cancel()
            automaticStartTask = nil
            didArmAutomaticStart = false
        }
        reconcile()
    }

    func setModalPresented(_ presented: Bool) {
        guard modalPresented != presented else { return }
        modalPresented = presented
        reconcile()
    }

    func suppressForExternalRoute() {
        externalRouteSuppressed = true
        automaticStartTask?.cancel()
        automaticStartTask = nil
        capabilityWaitTask?.cancel()
        capabilityWaitTask = nil
        active = false
    }

    func update(context next: Context) {
        let sessionChanged = context.liveSessionSelected != next.liveSessionSelected
        let sidebarJustOpened = active
            && step == .navigation
            && !navigationDrawerWasOpen
            && next.leadingVisible
        context = next
        if step == .navigation {
            navigationDrawerWasOpen = next.leadingVisible
        }
        if sessionChanged {
            enhancementState = .unknown
            composerFocused = false
        }
        if sidebarJustOpened {
            advanceFromNavigation()
            return
        }
        reconcile()
    }

    func reportEnhancementAvailable(_ available: Bool?) {
        let next: EnhancementState
        if let available {
            next = available ? .available : .unavailable
        } else {
            next = .unknown
        }
        guard enhancementState != next else { return }
        enhancementState = next
        reconcile()
    }

    func reportComposerFocused(_ focused: Bool) {
        guard composerFocused != focused else { return }
        composerFocused = focused
        reconcile()
    }

    func requestReplay() {
        defaults.set(false, forKey: Key.completed)
        completed = false
        manualReplay = true
        externalRouteSuppressed = false
        composerFocused = false
        enhancementState = .unknown
        awaitingConversation = false
        chapter = .navigation
        step = .navigation
        active = false
        persist()
        requestDrawer(.closed)
        reconcile()
    }

    func next() {
        guard canAdvance, let step else { return }

        if step == .turns, !context.trailingVisible {
            requestDrawer(.trailing)
            return
        }

        let steps = availableSteps(in: chapter)
        guard let index = steps.firstIndex(of: step) else {
            reconcile()
            return
        }

        if steps.indices.contains(index + 1) {
            show(steps[index + 1])
            return
        }

        if chapter == .navigation {
            guard context.liveSessionSelected else {
                waitForConversation(at: .turns)
                return
            }
            chapter = .conversation
            show(.turns)
        } else {
            finish()
        }
    }

    func previous() {
        guard active, let step else { return }
        let steps = availableSteps(in: chapter)
        guard let index = steps.firstIndex(of: step) else { return }
        if index > 0 {
            show(steps[index - 1])
            return
        }
        if chapter == .conversation {
            chapter = .navigation
            show(.settings)
        }
    }

    func skipAll() {
        finish()
    }

    func finish() {
        automaticStartTask?.cancel()
        automaticStartTask = nil
        capabilityWaitTask?.cancel()
        capabilityWaitTask = nil
        active = false
        awaitingConversation = false
        completed = true
        manualReplay = false
        step = nil
        chapter = .navigation
        requestDrawer(.closed)
        persist()
    }

    func title(for step: Step) -> LocalizedStringKey {
        switch step {
        case .navigation: return "Move around"
        case .computer: return "Choose a computer"
        case .agent: return "Choose an agent"
        case .newControls: return "Start something new"
        case .settings: return "Settings live here"
        case .turns: return "Open the turn index"
        case .model: return "Choose the model"
        case .enhance: return "Improve the prompt"
        case .commands:
            if context.canAttach, context.canUseSkills {
                return "Commands and attachments"
            }
            return context.canAttach ? "Add photos or files" : "Choose Skill"
        }
    }

    func message(for step: Step) -> LocalizedStringKey {
        switch step {
        case .navigation:
            if context.compact {
                return "Drag the conversation card right to reveal the workspace list, or tap the sidebar button."
            }
            return "Use the sidebar button to show or hide the workspace column beside this conversation."
        case .computer:
            return "This name opens every available computer: account computers, saved pairings, and the on-device agent when it is ready."
        case .agent:
            return "This computer is connected to more than one usable agent. Switch here to change which set of sessions you are viewing."
        case .newControls:
            return "Create a workspace or start a session in the current environment."
        case .settings:
            return "Your account appears here when signed in. The same control opens settings for this phone and connection."
        case .turns:
            if context.trailingVisible {
                return context.hasTurns
                    ? "Tap a turn to jump to it."
                    : "Your turns will appear here as the conversation grows."
            }
            if context.compact {
                return "Open the conversation’s index by dragging the card left or tapping its title."
            }
            return "Use the turn-index button or the session title to show the index column beside the conversation."
        case .model:
            return "This capsule names the model for the next turn. Open it to choose from the catalogue this session can actually use."
        case .enhance:
            if composerFocused {
                return "The sparkles rewrite your draft with the prompt-enhancement backend selected in Settings. They become usable after you type."
            }
            return "Tap the composer to place the caret. The sparkles appear beside it when prompt enhancement is available."
        case .commands:
            if context.canAttach, context.canUseSkills {
                return "Add photos or files, and open the current agent’s commands and Skills."
            }
            if context.canAttach {
                return "Add photos or files this computer can attach to the next prompt."
            }
            return "Open the current connected agent’s commands and Skills."
        }
    }

    private func reconcile() {
        guard hostIsReady, sceneIsActive else {
            automaticStartTask?.cancel()
            automaticStartTask = nil
            return
        }

        if awaitingConversation, context.liveSessionSelected {
            awaitingConversation = false
            chapter = .conversation
            show(step ?? .turns)
            return
        }

        guard !modalPresented, !context.blockingPresentation else {
            automaticStartTask?.cancel()
            automaticStartTask = nil
            didArmAutomaticStart = false
            return
        }

        if active {
            normalizeCurrentStep()
            return
        }

        guard shouldAutomaticallyStart else {
            automaticStartTask?.cancel()
            automaticStartTask = nil
            return
        }
        armAutomaticStart()
    }

    private func armAutomaticStart() {
        guard !didArmAutomaticStart else { return }
        didArmAutomaticStart = true
        automaticStartTask?.cancel()
        automaticStartTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard let self, !Task.isCancelled else { return }
            self.didArmAutomaticStart = false
            guard self.hostIsReady,
                  self.sceneIsActive,
                  !self.modalPresented,
                  !self.context.blockingPresentation,
                  self.shouldAutomaticallyStart
            else { return }

            if self.awaitingConversation, !self.context.liveSessionSelected {
                return
            }
            let restored = self.step ?? .navigation
            self.chapter = restored.chapter
            self.show(restored)
        }
    }

    private func normalizeCurrentStep() {
        guard let step else {
            active = false
            return
        }
        if chapter == .conversation, !context.liveSessionSelected {
            waitForConversation(at: self.step ?? .turns)
            return
        }
        if step == .model, context.modelChoicePending {
            wait(at: step)
            return
        }
        if step == .enhance, enhancementState == .unknown {
            wait(at: step)
            return
        }

        let steps = availableSteps(in: chapter)
        guard !steps.contains(step) else { return }
        if let index = Step.allCases.firstIndex(of: step),
           let next = Step.allCases.dropFirst(index + 1).first(where: {
               $0.chapter == chapter
                   && (steps.contains($0) || isPendingStep($0))
           }) {
            show(next)
        } else if chapter == .navigation {
            waitForConversation(at: .turns)
        } else {
            finish()
        }
    }

    private func show(_ next: Step) {
        if next.chapter == .conversation, !context.liveSessionSelected {
            waitForConversation(at: next)
            return
        }
        if next == .model, context.modelChoicePending {
            wait(at: next)
            return
        }
        if next == .model, !context.hasModelChoice, !context.modelChoicePending {
            advancePastUnavailable(next)
            return
        }
        if next == .enhance, enhancementState == .unknown {
            wait(at: next)
            return
        }
        if next == .enhance, enhancementState == .unavailable {
            advancePastUnavailable(next)
            return
        }
        if !availableSteps(in: next.chapter).contains(next) {
            if isPendingStep(next) {
                wait(at: next)
            } else {
                advancePastUnavailable(next)
            }
            return
        }

        chapter = next.chapter
        step = next
        active = true
        awaitingConversation = false
        navigationDrawerWasOpen = next == .navigation && context.leadingVisible
        capabilityWaitTask?.cancel()
        capabilityWaitTask = nil
        persist()

        switch next {
        case .computer, .agent, .newControls, .settings:
            requestDrawer(.leading)
        case .model, .commands:
            requestDrawer(.closed)
        case .enhance:
            requestDrawer(.closed)
        case .navigation, .turns:
            break
        }
    }

    private func availableSteps(in chapter: Chapter) -> [Step] {
        switch chapter {
        case .navigation:
            var steps: [Step] = [.navigation]
            if context.hasComputerAlternative {
                steps.append(.computer)
            }
            if context.hasAgentAlternative {
                steps.append(.agent)
            }
            steps.append(.newControls)
            steps.append(.settings)
            return steps
        case .conversation:
            guard context.liveSessionSelected else { return [] }
            var steps: [Step] = [.turns]
            if context.hasModelChoice || context.modelChoicePending {
                steps.append(.model)
            }
            if enhancementState == .available || enhancementState == .unknown {
                steps.append(.enhance)
            }
            if context.canAttach || context.canUseSkills {
                steps.append(.commands)
            }
            return steps
        }
    }

    private func isPendingStep(_ step: Step) -> Bool {
        switch step {
        case .model:
            context.modelChoicePending
        case .enhance:
            enhancementState == .unknown
        default:
            false
        }
    }

    private func advancePastUnavailable(_ unavailable: Step) {
        let steps = availableSteps(in: chapter)
        guard let index = Step.allCases.firstIndex(of: unavailable),
              let next = Step.allCases.dropFirst(index + 1).first(where: {
                  $0.chapter == .conversation && steps.contains($0)
              })
        else {
            finish()
            return
        }
        show(next)
    }

    private func wait(at next: Step) {
        chapter = next.chapter
        step = next
        active = false
        awaitingConversation = false
        capabilityWaitTask?.cancel()
        capabilityWaitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, self.step == next, !self.active else { return }
            if next == .enhance {
                self.enhancementState = .unavailable
            }
            self.advancePastUnavailable(next)
        }
        persist()
    }

    private func waitForConversation(at next: Step) {
        capabilityWaitTask?.cancel()
        capabilityWaitTask = nil
        chapter = .conversation
        step = next
        active = false
        awaitingConversation = true
        persist()
    }

    private func advanceFromNavigation() {
        let steps = availableSteps(in: .navigation)
        guard let index = steps.firstIndex(of: .navigation),
              steps.indices.contains(index + 1) else {
            waitForConversation(at: .turns)
            return
        }
        show(steps[index + 1])
    }

    private func requestDrawer(_ destination: InterfaceTourDrawerRequest.Destination) {
        drawerRequestID &+= 1
        requestedDrawer = InterfaceTourDrawerRequest(
            id: drawerRequestID,
            destination: destination,
        )
    }

    private func persist() {
        defaults.set(completed, forKey: Key.completed)
        defaults.set(manualReplay, forKey: Key.manualReplay)
        defaults.set(chapter.rawValue, forKey: Key.chapter)
        if let step {
            defaults.set(step.rawValue, forKey: Key.step)
        } else {
            defaults.removeObject(forKey: Key.step)
        }
    }

    private static func resetRequested(in arguments: [String]) -> Bool {
        #if DEBUG
        arguments.contains("-mizarResetInterfaceTour")
        #else
        false
        #endif
    }

    /// Existing UI fixtures use `-mizar…` launch arguments. An ordinary debug
    /// launch has none, while the tour's own fixture opts in explicitly.
    private static func suppressesAutomaticTour(in arguments: [String]) -> Bool {
        #if DEBUG
        let hasFixtureArgument = arguments.contains { $0.hasPrefix("-mizar") }
        return hasFixtureArgument && !arguments.contains("-mizarTestInterfaceTour")
        #else
        false
        #endif
    }
}

@MainActor
final class InterfaceTourAnchorRegistry {
    private final class Anchor {
        weak var view: UIView?

        init(view: UIView) {
            self.view = view
        }
    }

    private var anchors: [InterfaceTourAnchor: [Anchor]] = [:]
    var didChange: (() -> Void)?

    func register(_ view: UIView, for identifiers: [InterfaceTourAnchor]) {
        unregister(view)
        for identifier in identifiers {
            anchors[identifier, default: []].append(Anchor(view: view))
        }
        didChange?()
    }

    func unregister(_ view: UIView) {
        var changed = false
        for identifier in Array(anchors.keys) {
            let oldCount = anchors[identifier]?.count ?? 0
            anchors[identifier]?.removeAll { $0.view == nil || $0.view === view }
            if anchors[identifier]?.isEmpty == true {
                anchors.removeValue(forKey: identifier)
            }
            changed = changed || oldCount != (anchors[identifier]?.count ?? 0)
        }
        if changed {
            didChange?()
        }
    }

    func updateLayout() {
        didChange?()
    }

    func rects(
        for identifiers: [InterfaceTourAnchor],
        in window: UIWindow,
    ) -> [CGRect] {
        identifiers.flatMap { identifier in
            (anchors[identifier] ?? []).compactMap { anchor in
                guard let view = anchor.view, view.window === window, !view.isHidden, view.alpha > 0.01 else {
                    return nil
                }
                let rect = view.convert(view.bounds, to: window)
                return rect.isNull || rect.isEmpty ? nil : rect
            }
        }
    }
}

private struct InterfaceTourAnchorReporter: UIViewRepresentable {
    let identifiers: [InterfaceTourAnchor]
    @Environment(InterfaceTourCoordinator.self) private var coordinator: InterfaceTourCoordinator?

    func makeUIView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: ReporterView, context: Context) {
        view.coordinator = coordinator
        view.identifiers = identifiers
        view.registerIfNeeded()
    }

    static func dismantleUIView(_ view: ReporterView, coordinator: ()) {
        view.coordinator?.anchors.unregister(view)
    }

    final class ReporterView: UIView {
        weak var coordinator: InterfaceTourCoordinator?
        var identifiers: [InterfaceTourAnchor] = []
        private var registered: [InterfaceTourAnchor] = []
        private var lastBounds: CGRect = .null

        func registerIfNeeded() {
            guard let coordinator else { return }
            if registered != identifiers {
                coordinator.anchors.register(self, for: identifiers)
                registered = identifiers
            }
            lastBounds = bounds
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            registerIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if bounds != lastBounds {
                lastBounds = bounds
                coordinator?.anchors.updateLayout()
            }
        }
    }
}

extension View {
    func interfaceTourAnchor(_ identifier: InterfaceTourAnchor) -> some View {
        interfaceTourAnchors([identifier])
    }

    func interfaceTourAnchors(_ identifiers: [InterfaceTourAnchor]) -> some View {
        background {
            InterfaceTourAnchorReporter(identifiers: identifiers)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct InterfaceTourOverlayHost: View {
    @Environment(InterfaceTourCoordinator.self) private var coordinator: InterfaceTourCoordinator?

    @ViewBuilder
    var body: some View {
        if let coordinator, coordinator.active {
            InterfaceTourOverlayPresenter(
                coordinator: coordinator,
                revision: coordinator.anchorRevision,
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
    }
}

private struct InterfaceTourOverlayPresenter: UIViewControllerRepresentable {
    let coordinator: InterfaceTourCoordinator
    let revision: Int

    func makeUIViewController(context: Context) -> InterfaceTourOverlayPresenterController {
        InterfaceTourOverlayPresenterController(
            coordinator: coordinator,
            reduceMotion: context.environment.accessibilityReduceMotion,
        )
    }

    func updateUIViewController(
        _ controller: InterfaceTourOverlayPresenterController,
        context: Context,
    ) {
        _ = revision
        controller.update(
            active: coordinator.active,
            reduceMotion: context.environment.accessibilityReduceMotion,
        )
    }

    static func dismantleUIViewController(
        _ controller: InterfaceTourOverlayPresenterController,
        coordinator: ()
    ) {
        controller.detach()
    }
}

@MainActor
private final class InterfaceTourOverlayPresenterController: UIViewController {
    private let coordinator: InterfaceTourCoordinator
    private var reduceMotion: Bool
    private var active = true
    private var overlay: InterfaceTourOverlayController?
    private weak var attachedRoot: UIViewController?

    init(coordinator: InterfaceTourCoordinator, reduceMotion: Bool) {
        self.coordinator = coordinator
        self.reduceMotion = reduceMotion
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        syncPresentation()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        detach()
    }

    func update(active: Bool, reduceMotion: Bool) {
        self.active = active
        self.reduceMotion = reduceMotion
        syncPresentation()
    }

    func detach() {
        guard let overlay else { return }
        overlay.view.removeFromSuperview()
        overlay.removeFromParent()
        self.overlay = nil
        attachedRoot = nil
    }

    private func syncPresentation() {
        guard isViewLoaded else { return }
        guard active, let root = view.window?.rootViewController else {
            detach()
            return
        }

        if attachedRoot !== root {
            detach()
            let overlay = InterfaceTourOverlayController(
                coordinator: coordinator,
                reduceMotion: reduceMotion,
            )
            root.addChild(overlay)
            overlay.view.frame = root.view.bounds
            overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            root.view.addSubview(overlay.view)
            overlay.didMove(toParent: root)
            self.overlay = overlay
            attachedRoot = root
        }
        overlay?.render(reduceMotion: reduceMotion)
    }
}

@MainActor
final class InterfaceTourOverlayController: UIViewController {
    private final class RootView: UIView {
        weak var cardView: UIView?
        var cutout = CGRect.null
        var passThroughRects: [CGRect] = []

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            // Never answer a touch after the chrome has stood down. The guard
            // also holds when UIKit (or a test) calls this view directly rather
            // than through the window's own hit test.
            guard !isHidden, isUserInteractionEnabled, alpha > 0.01 else { return nil }
            if let cardView, cardView.frame.contains(point),
               let cardHit = cardView.hitTest(convert(point, to: cardView), with: event) {
                return cardHit
            }
            if cutout.contains(point) || passThroughRects.contains(where: { $0.contains(point) }) {
                return nil
            }
            return self
        }
    }

    private let coordinator: InterfaceTourCoordinator
    private let root = RootView()
    private let dim = UIView()
    private let dimLayer = CAShapeLayer()
    private var cardHost: UIHostingController<AnyView>?
    private var reduceMotion = false
    private var modalPresented = false
    private var lastStep: InterfaceTourCoordinator.Step?
    private var pollTask: Task<Void, Never>?
    private var keyboardFrame: CGRect = .null
    /// Whether the mask and card are on screen. The first frame after `false`
    /// is placed without a transition and fades in as one surface.
    private var chromePresented = false

    init(coordinator: InterfaceTourCoordinator, reduceMotion: Bool) {
        self.coordinator = coordinator
        self.reduceMotion = reduceMotion
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        root.isHidden = true
        root.isUserInteractionEnabled = false
        root.accessibilityElementsHidden = true

        root.backgroundColor = .clear
        dim.backgroundColor = .clear
        dim.isUserInteractionEnabled = false
        dim.layer.addSublayer(dimLayer)
        dimLayer.fillRule = .evenOdd
        applyDimColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyDimColor()
        }
        root.addSubview(dim)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardChanged(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardChanged(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil,
        )
    }

    override func loadView() {
        view = root
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if coordinator.active {
            startPolling()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pollTask?.cancel()
        pollTask = nil
    }

    func render(reduceMotion: Bool) {
        guard isViewLoaded else { return }
        self.reduceMotion = reduceMotion
        applyDimColor()
        let modal = Self.modalPresented(from: view.window?.rootViewController)
        if modal != modalPresented {
            modalPresented = modal
            coordinator.setModalPresented(modal)
        }
        if coordinator.active {
            startPolling()
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
        layoutChrome()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        dim.frame = root.bounds
        dimLayer.frame = dim.bounds
        layoutChrome()
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                self.render(reduceMotion: self.reduceMotion)
            }
        }
    }

    private func layoutChrome() {
        let window = view.window
        let shouldShow = coordinator.canSurface && !modalPresented && window != nil
        guard let step = coordinator.step, shouldShow, let window else {
            hideChrome()
            return
        }

        let anchorRects = coordinator.anchors.rects(for: coordinator.targetAnchors, in: window)
            .map { window.convert($0, to: root) }
            .filter { !$0.isEmpty }
        guard let target = anchorRects.first.map({
            anchorRects.dropFirst().reduce($0) { $0.union($1) }
        }), Self.targetIsOnScreen(target, in: root.bounds) else {
            hideChrome()
            return
        }

        let cutout = target
            .insetBy(dx: -8, dy: -8)
            .intersection(root.bounds)
        guard !cutout.isEmpty else {
            hideChrome()
            return
        }

        let passRects = coordinator.anchors.rects(for: coordinator.passThroughAnchors, in: window)
            .map { window.convert($0, to: root) }
            .filter { !$0.isEmpty }
        let card = ensureCardHost()
        root.isHidden = false
        root.isUserInteractionEnabled = true
        root.accessibilityElementsHidden = false
        card.isHidden = false
        card.accessibilityElementsHidden = false
        root.cutout = cutout
        root.passThroughRects = passRects

        let path = UIBezierPath(rect: root.bounds)
        path.append(
            UIBezierPath(
                roundedRect: cutout,
                cornerRadius: min(18, cutout.height / 2),
            ),
        )
        let isFirstAppearance = !chromePresented
        let animateChromeLayout = !isFirstAppearance
            && (lastStep != step
                || root.layer.animation(forKey: Self.appearAnimationKey) == nil)
        animateDim(to: path.cgPath, animated: animateChromeLayout)
        layoutCard(
            card,
            awayFrom: cutout,
            stepChanged: lastStep != step,
            animated: animateChromeLayout,
        )

        if isFirstAppearance {
            chromePresented = true
            revealChrome()
        }

        if lastStep != step {
            lastStep = step
            UIAccessibility.post(notification: .layoutChanged, argument: card)
        }
    }

    private func ensureCardHost() -> UIView {
        if let cardHost, cardHost.parent === self {
            return cardHost.view
        }
        let host = UIHostingController(
            rootView: AnyView(InterfaceTourCard(coordinator: coordinator)),
        )
        addChild(host)
        host.view.backgroundColor = .clear
        root.cardView = host.view
        root.addSubview(host.view)
        host.didMove(toParent: self)
        cardHost = host
        return host.view
    }

    private func hideChrome() {
        chromePresented = false
        lastStep = nil
        root.layer.removeAnimation(forKey: Self.appearAnimationKey)
        dimLayer.removeAnimation(forKey: Self.pathAnimationKey)
        root.isHidden = true
        root.isUserInteractionEnabled = false
        root.accessibilityElementsHidden = true
        root.cardView?.isHidden = true
        root.cardView?.accessibilityElementsHidden = true
        root.cutout = .null
        root.passThroughRects = []
        if let cardHost {
            cardHost.willMove(toParent: nil)
            cardHost.view.removeFromSuperview()
            cardHost.removeFromParent()
            self.cardHost = nil
            root.cardView = nil
        }
    }

    private func layoutCard(
        _ card: UIView,
        awayFrom cutout: CGRect,
        stepChanged: Bool,
        animated: Bool,
    ) {
        let safe = view.safeAreaInsets
        let keyboardTop = keyboardFrame.isNull
            ? root.bounds.maxY
            : root.convert(keyboardFrame, from: view.window).minY
        let top = safe.top + 12
        let bottom = min(root.bounds.maxY - safe.bottom - 12, keyboardTop - 12)
        guard bottom > top else {
            card.isHidden = true
            return
        }

        let width = min(420, root.bounds.width - 32)
        let fitting = card.systemLayoutSizeFitting(
            CGSize(width: width, height: .greatestFiniteMagnitude),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel,
        )
        let height = min(max(1, fitting.height), bottom - top)
        let below = cutout.maxY + 16
        let above = cutout.minY - 16 - height
        let y: CGFloat
        if below + height <= bottom {
            y = below
        } else if above >= top {
            y = above
        } else {
            y = max(top, bottom - height)
        }
        let x = min(max(16, cutout.midX - width / 2), root.bounds.maxX - width - 16)
        let frame = CGRect(x: x, y: y, width: width, height: height)
        if card.frame.equalTo(frame), card.alpha == 1 {
            return
        }

        guard animated else {
            // Arriving (or arriving again after `hideChrome`): the card belongs
            // at its final place before anything is drawn. Animating the frame
            // from UIKit's default origin is what used to slide it in from the
            // corner, away from the cutout it explains.
            UIView.performWithoutAnimation {
                card.frame = frame
                card.alpha = 1
            }
            return
        }

        if reduceMotion {
            card.frame = frame
            if stepChanged {
                card.alpha = 0
                UIView.animate(
                    withDuration: Self.reducedFadeDuration,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction],
                ) {
                    card.alpha = 1
                }
            } else {
                card.alpha = 1
            }
        } else {
            UIView.animate(
                withDuration: Self.morphDuration,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.25,
                options: [.beginFromCurrentState, .allowUserInteraction],
            ) {
                card.frame = frame
                card.alpha = 1
            }
        }
    }

    private func revealChrome() {
        // Model alpha stays 1 so hit testing, pass-through and VoiceOver are
        // live from the first frame; only the layer's presentation fades. An
        // actual `alpha = 0` would leave the whole overlay untappable for the
        // length of the animation.
        root.alpha = 1
        root.layer.removeAnimation(forKey: Self.appearAnimationKey)
        guard !reduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = Self.appearDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        root.layer.add(fade, forKey: Self.appearAnimationKey)
    }

    /// The tour's own mask: darker than the app-wide scrim so the highlighted
    /// control is the only thing the eye lands on. Only this overlay uses it;
    /// `Theme.scrim` stays the menus' and drawers' value.
    private func applyDimColor() {
        let color = traitCollection.userInterfaceStyle == .dark
            ? Self.darkScrim
            : Self.lightScrim
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.fillColor = color.cgColor
        CATransaction.commit()
    }

    /// Whether the tour's target is still somewhere the operator can see.
    ///
    /// The highlight is padded by eight points so the control has air around it.
    /// When the target itself has left the window -- the sidebar pushed the
    /// conversation card aside while the step's target lives on that card -- that
    /// padding can still reach a few points into the window. Treating the padded
    /// cutout as visible kept the dim mask and the card on screen over the
    /// sidebar the operator had just opened, and the overlay then swallowed every
    /// touch meant for the sidebar: the tour looked stuck and the app frozen.
    /// Require the target itself to be on screen before the covering chrome is
    /// shown; a target whose centre is outside the overlay is unreachable.
    static func targetIsOnScreen(_ target: CGRect, in bounds: CGRect) -> Bool {
        guard !target.isNull, target.width > 0, target.height > 0 else { return false }
        let centre = CGPoint(x: target.midX, y: target.midY)
        return bounds.contains(centre) && !target.intersection(bounds).isEmpty
    }

    private func animateDim(to path: CGPath, animated: Bool) {
        if chromePresented, !reduceMotion, dimLayer.path == path {
            return
        }
        if !animated || reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dimLayer.removeAnimation(forKey: Self.pathAnimationKey)
            dimLayer.path = path
            CATransaction.commit()
            return
        }
        let previous = dimLayer.presentation()?.path ?? dimLayer.path
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dimLayer.path = path
        CATransaction.commit()
        guard let previous else { return }
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = previous
        animation.toValue = path
        animation.duration = Self.morphDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dimLayer.add(animation, forKey: Self.pathAnimationKey)
    }

    @objc private func keyboardChanged(_ note: Notification) {
        if note.name == UIResponder.keyboardWillHideNotification {
            keyboardFrame = .null
        } else if let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            keyboardFrame = frame
        }
        render(reduceMotion: reduceMotion)
    }

    private static func modalPresented(from root: UIViewController?) -> Bool {
        guard let root else { return false }
        var controller = root
        while let presented = controller.presentedViewController {
            controller = presented
        }
        return controller !== root
    }

    /// These mirror the UIKit durations represented by `mizarFade` and
    /// `mizarMorphIn`; SwiftUI's `Animation` values cannot be read as times.
    private static let reducedFadeDuration: TimeInterval = 0.22
    private static let morphDuration: TimeInterval = 0.32
    private static let appearDuration: TimeInterval = 0.22
    private static let pathAnimationKey = "interfaceTour.path"
    private static let appearAnimationKey = "interfaceTour.appearance"
    private static let lightScrim = UIColor(white: 0, alpha: 0.40)
    private static let darkScrim = UIColor(white: 0, alpha: 0.62)
}
