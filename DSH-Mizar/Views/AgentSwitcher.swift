//
//  AgentSwitcher.swift
//  DSH-Mizar
//
//  The agents one computer serves: a glass capsule over the session list that
//  grows into a glass card of them.
//
//  A desktop fronts DSH, Claude Code and Codex at the same time and they share
//  nothing -- not sessions, not working directories, not tool surfaces -- so
//  "this computer's list" is really "this agent on this computer". The capsule
//  names the one on screen and opens the card, which is the whole of the
//  switch: pick, and the socket is redialled with the choice, or the local
//  cache is opened when the agent or computer is offline.
//
//  The capsule and the card are one piece of Liquid Glass. They share a
//  `glassEffectID` inside one `GlassEffectContainer`, so opening is the
//  system's own morph -- the capsule's glass stretching into the card's -- and
//  closing is the same morph run backwards, rather than a window fading in
//  somewhere near the button. That is also why the capsule is drawn by the
//  sidebar's overlay rather than in its row: the two shapes must live in the
//  same container, and the card has to float over the session list. The row
//  keeps an invisible copy of the capsule so the layout, the interface tour and
//  the overlay all agree on where it is.
//
//  There is no mixed list: one connection is always one of the six targets.
//

import SwiftUI
import MizarKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Colours shared by the agent status text in the collapsed capsule and the
/// status badge in the expanded card.
enum AgentStatusStyle {
    /// Bright ink for "Online": system green on dark glass, and a deeper green
    /// on light glass so small labels stay crisp over translucent material.
    static let onlineInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.systemGreen
            : UIColor(red: 20 / 255, green: 138 / 255, blue: 56 / 255, alpha: 1)
    })

    /// Soft tinted fill behind the "Online" badge in the expanded card.
    static let onlineFill = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.systemGreen.withAlphaComponent(0.20)
            : UIColor.systemGreen.withAlphaComponent(0.15)
    })

    /// Muted ink for "Offline" in the collapsed capsule, noticeably dimmer
    /// than the bright "Online" label while still legible over Liquid Glass.
    static let offlineCapsuleInk = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.secondaryLabel.withAlphaComponent(0.70)
            : UIColor.secondaryLabel.withAlphaComponent(0.75)
    })
}

/// What the agent capsule shows: the agent's mark, its short name, and whether
/// it is online or offline right now.
struct AgentCapsuleLabel: View {
    let target: AgentTarget
    let online: Bool

    var body: some View {
        HStack(spacing: 6) {
            AgentMark(engine: target.engine, size: 14)
            Text(target.shortTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Circle()
                .fill(online ? AgentStatusStyle.onlineInk : AgentStatusStyle.offlineCapsuleInk)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .frame(height: 30)
        .contentShape(.capsule)
    }
}

/// The capsule and the card it grows into, drawn over the whole sidebar.
///
/// Laid over the sidebar rather than inside its row so the card can float over
/// the session list and any interaction outside the card can put it away. It is
/// placed by the row's invisible copy of the capsule, measured in global
/// coordinates so the two agree even though they sit in different parts of the
/// hierarchy.
struct AgentSwitcherOverlay: View {
    @Environment(AppModel.self) private var model
    /// The agent on screen.
    let target: AgentTarget
    let store: SidebarMorphStore

    @Namespace private var glass
    @State private var cardRectBox = AgentCardRectBox()

    /// The one identity the capsule and the card share, so they morph.
    private static let glassID = "agent.switcher"
    nonisolated private static let spaceName = "agent.switcher.space"
    /// The card's corner, concentric with the rows' highlight inside it.
    private static let cardRadius: CGFloat = 28
    private static let cardInset: CGFloat = 6

    var body: some View {
        let capsuleFrame = store.agentCapsuleFrame
        let isExpanded = store.agentExpanded
        GeometryReader { proxy in
            if capsuleFrame != .zero {
                let origin = proxy.frame(in: .global).origin
                ZStack(alignment: .topLeading) {
                    GlassEffectContainer(spacing: 0) {
                        if isExpanded {
                            card
                        } else {
                            capsule
                        }
                    }
                    .padding(.leading, capsuleFrame.minX - origin.x)
                    .padding(.top, capsuleFrame.minY - origin.y)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .coordinateSpace(name: Self.spaceName)
                .mizarFeedback(.impact(flexibility: .soft), trigger: store.agentExpanded)
                .background {
                    OutsideWindowTouchObserver(
                        excludedLocalRectProvider: { [cardRectBox] in cardRectBox.rect },
                        isActive: isExpanded,
                    ) {
                        collapse()
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Capsule

    private var capsule: some View {
        let online = model.isAgentAvailable(target)
        return Button {
            store.openAgentPicker()
        } label: {
            AgentCapsuleLabel(target: target, online: online)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .glassEffectID(Self.glassID, in: glass)
        .glassEffectTransition(.matchedGeometry)
        .accessibilityLabel(Text(target.shortTitle))
        .accessibilityValue(
            Text("\(target.experimentalTitle), \(online ? String(localized: "Online") : String(localized: "Offline"))"),
        )
        .accessibilityIdentifier("sessions.agent")
    }

    // MARK: - Card

    private var card: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.agentChoices) { choice in
                row(choice)
            }
        }
        .padding(Self.cardInset)
        .frame(minWidth: 210)
        // As wide as the widest row, and every row that wide, so the current
        // row's highlight is one even band and every status badge lines up on
        // the trailing edge.
        .fixedSize()
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cardRadius, style: .continuous))
        .glassEffectID(Self.glassID, in: glass)
        .glassEffectTransition(.matchedGeometry)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(Self.spaceName))
        } action: { frame in
            cardRectBox.rect = frame
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { _ in collapse() },
        )
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { collapse() }
    }

    /// One agent: its mark, its name, optional experimental badge, and a
    /// trailing online/offline status capsule. Every row stays bright and
    /// selectable so the operator can always switch into an offline agent to
    /// inspect its locally cached sessions.
    private func row(_ choice: AgentTarget) -> some View {
        let isCurrent = choice == target
        let online = model.isAgentAvailable(choice)
        return Button {
            collapse()
            model.beginAgentSwitch(choice)
        } label: {
            HStack(spacing: 8) {
                AgentMark(engine: choice.engine, size: 18)
                Text(choice.title)
                    .font(.subheadline.weight(isCurrent ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if choice.isExperimental {
                    ExperimentalBadge()
                }
                Spacer(minLength: 12)
                AgentStatusBadge(online: online)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isCurrent {
                    RoundedRectangle(
                        cornerRadius: Theme.concentric(Self.cardRadius, inset: Self.cardInset),
                        style: .continuous,
                    )
                    .fill(.fill.tertiary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pressable(scale: 0.98))
        .accessibilityLabel(Text(choice.experimentalTitle))
        .accessibilityIdentifier("agent.switch.\(choice.id)")
        .accessibilityValue(Text(online ? String(localized: "Online") : String(localized: "Offline")))
        // VoiceOver reads the highlight as part of the row rather than as a shape.
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    private func collapse() {
        store.collapseAgentPicker()
    }
}

/// "Experimental", as a quiet caption capsule. The agent's mark and name stay
/// the loudest things in the row; the badge only says the target is early.
struct ExperimentalBadge: View {
    var body: some View {
        Text("Experimental")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(.fill.tertiary, in: Capsule())
            .fixedSize()
    }
}

/// "Online" or "Offline", in the same small capsule scale as ``ExperimentalBadge``.
struct AgentStatusBadge: View {
    let online: Bool

    var body: some View {
        Text(online ? String(localized: "Online") : String(localized: "Offline"))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(online ? AgentStatusStyle.onlineInk : Color.secondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(
                online ? AnyShapeStyle(AgentStatusStyle.onlineFill) : AnyShapeStyle(.fill.tertiary),
                in: Capsule(),
            )
            .fixedSize()
    }
}

@MainActor
private final class AgentCardRectBox {
    var rect: CGRect = .zero
}

/// Watches the hosting window while an expanded card is on screen and collapses
/// it as soon as a touch begins anywhere outside the card's bounds --
/// including outside the sidebar and without blocking or cancelling the scroll
/// or swipe that touch starts.
struct OutsideWindowTouchObserver: UIViewRepresentable {
    var excludedLocalRectProvider: (() -> CGRect)? = nil
    var isActive: Bool = true
    let onOutsideTouch: () -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.excludedLocalRectProvider = excludedLocalRectProvider
        view.isObserverActive = isActive
        view.onOutsideTouch = onOutsideTouch
        return view
    }

    func updateUIView(_ uiView: ObserverView, context: Context) {
        uiView.excludedLocalRectProvider = excludedLocalRectProvider
        uiView.onOutsideTouch = onOutsideTouch
        uiView.isObserverActive = isActive
    }

    static func dismantleUIView(_ uiView: ObserverView, coordinator: ()) {
        uiView.detach()
    }

    @MainActor
    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        var excludedLocalRectProvider: (() -> CGRect)?
        var onOutsideTouch: (() -> Void)?
        var isObserverActive = true {
            didSet {
                guard oldValue != isObserverActive else { return }
                syncAttachment()
            }
        }
        private weak var attachedWindow: UIWindow?
        private var recognizer: OutsideTouchDismissRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncAttachment()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil {
                detach()
            }
        }

        private func syncAttachment() {
            if isObserverActive, let window {
                attach(to: window)
            } else {
                detach()
            }
        }

        private func attach(to window: UIWindow) {
            if attachedWindow === window, recognizer != nil { return }
            detach()
            let gesture = OutsideTouchDismissRecognizer { [weak self] point, inWindow in
                guard let self, self.isObserverActive, self.window === inWindow else { return }
                let localRect = self.excludedLocalRectProvider?() ?? self.bounds
                guard !localRect.isEmpty else { return }
                let cardRect = self.convert(localRect, to: inWindow)
                guard !cardRect.isEmpty, !cardRect.contains(point) else { return }
                self.onOutsideTouch?()
            }
            gesture.delegate = self
            window.addGestureRecognizer(gesture)
            attachedWindow = window
            recognizer = gesture
        }

        func detach() {
            if let recognizer, let attachedWindow {
                attachedWindow.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
            attachedWindow = nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer,
        ) -> Bool {
            true
        }
    }

    /// Passive touch-down observer on the window: never cancels or delays
    /// any other gesture, immediately fails itself after reporting the point.
    @MainActor
    final class OutsideTouchDismissRecognizer: UIGestureRecognizer {
        private let onTouchDown: (CGPoint, UIWindow) -> Void

        init(onTouchDown: @escaping (CGPoint, UIWindow) -> Void) {
            self.onTouchDown = onTouchDown
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            if let touch = touches.first, let window = view as? UIWindow {
                onTouchDown(touch.location(in: window), window)
            }
            state = .failed
        }
    }
}
