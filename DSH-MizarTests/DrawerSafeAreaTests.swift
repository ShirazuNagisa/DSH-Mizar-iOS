import Testing
import QuartzCore
import SwiftUI
import UIKit
@testable import DSH_Mizar

/// The page's own safe area while the card scales and after it is home.
///
/// The card's content is placed from `ShellLayerContext.screenInsets`. The
/// page's *chrome* -- a navigation bar, a composer -- takes the safe area from
/// the card hosting view instead, and UIKit works that out from the view's
/// frame in the window, an ancestor's layer transform included. A card at 94 %
/// is short by about 26 points, so a measurement taken while a drawer is out
/// hands the page the scaled frame's insets. `pinPageSafeArea()` lifts the
/// shortfall with `additionalSafeAreaInsets` from the hosting controller's own
/// callback, so the page never draws with it.
@Suite("The card's safe area when it comes home")
@MainActor
struct DrawerSafeAreaTests {
    @Test("a measurement from the scaled card does not move the page")
    func aMeasurementFromTheScaledCardDoesNotMoveThePage() {
        let (window, controller) = shellInWindow()
        defer { window.isHidden = true }
        let host = controller.cardHost.view!
        let full = host.safeAreaInsets.top
        #expect(full > 40)

        // The page hears about its own safe area, before anything is drawn.
        let inner = controller.cardHost.onSafeAreaInsetsChange
        var callbacks = 0
        controller.cardHost.onSafeAreaInsetsChange = {
            callbacks += 1
            inner?()
        }

        // The drawer out: the card is at 94 %, and the whole tree is laid out
        // -- which is what a return from the app switcher does to it.
        controller.show(progress: 1)
        let size = window.frame.size
        window.frame = CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height + 1))
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()

        // UIKit measured the page from the scaled frame, said so, and the page
        // still reports the screen's insets -- without that, the bar would be
        // under the island.
        #expect(callbacks > 0, "the page was never told about its safe area")
        #expect(controller.cardHost.additionalSafeAreaInsets.top > 10, "the page was not measured short")
        #expect(abs(host.safeAreaInsets.top - full) < 0.5)
        #expect(abs(host.safeAreaInsets.bottom - controller.view.safeAreaInsets.bottom) < 0.5)

        // The drawer put away: the page keeps the same insets.
        controller.show(progress: 0)
        controller.view.layoutIfNeeded()
        #expect(abs(host.safeAreaInsets.top - full) < 0.5)
    }

    @Test("the vertical scroll indicator returns to the trailing edge after the left drawer closes")
    func verticalScrollIndicatorReturnsToTrailingEdgeAfterDrawerCloses() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first,
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let shell = ShellState()
        let context = ShellLayerContext()
        let cardState = DrawerCardScrollProbeState()
        let card = DrawerCardScrollProbeView(state: cardState)
        let controller = DrawerContainerController(
            shell: shell,
            context: context,
            sidebar: AnyView(Color.clear),
            plane: AnyView(Color.clear),
            card: AnyView(card),
        )
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.configure(
            compact: true,
            spread: false,
            spreadInsets: EdgeInsets(),
            leadingWidth: 330,
            trailingWidth: 300,
            pinnedVisible: false,
            indexColumnShown: false,
            reduceMotion: false,
            animated: false,
        )
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(60))

        // 1. Open the left drawer (+330pt right), THEN open a fresh session (just like
        // tapping a conversation row in the sidebar while the drawer is open).
        controller.show(progress: 1)
        controller.view.layoutIfNeeded()
        cardState.sessionId = "session-2"
        controller.cardHost.view.setNeedsLayout()
        controller.cardHost.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        let scrollView = try #require(findScrollView(in: controller.cardHost.view))
        scrollView.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        scrollView.flashScrollIndicators()
        scrollView.layoutIfNeeded()
        let whileOpenIndicator = try #require(verticalIndicator(in: scrollView))

        // 2. Close the left drawer back to 0 (identity transform), scroll, and inspect indicator X.
        controller.show(progress: 0)
        controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        scrollView.setContentOffset(CGPoint(x: 0, y: 240), animated: false)
        scrollView.flashScrollIndicators()
        scrollView.layoutIfNeeded()

        let afterIndicator = try #require(verticalIndicator(in: scrollView))
        #expect(
            afterIndicator.frame.maxX > 380,
            "vertical scroll indicator stayed stuck away from trailing edge: whileOpen=\(whileOpenIndicator.frame) after=\(afterIndicator.frame) bounds=\(scrollView.bounds) safeArea=\(scrollView.safeAreaInsets) adjusted=\(scrollView.adjustedContentInset)",
        )

        // 3. Also verify the animated `shell.open()` -> mount new session -> `shell.close()`
        // (`play(path)` -> `finishSettle()`) path where `isSettling` is still true inside `finishSettle()`.
        shell.open()
        try await Task.sleep(for: .milliseconds(450))
        cardState.sessionId = "session-3"
        controller.cardHost.view.setNeedsLayout()
        controller.cardHost.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(80))

        let animatedScrollView = try #require(findScrollView(in: controller.cardHost.view))
        animatedScrollView.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
        animatedScrollView.flashScrollIndicators()
        animatedScrollView.layoutIfNeeded()

        shell.close()
        try await Task.sleep(for: .milliseconds(550))
        animatedScrollView.setContentOffset(CGPoint(x: 0, y: 240), animated: false)
        animatedScrollView.flashScrollIndicators()
        animatedScrollView.layoutIfNeeded()

        let afterAnimatedIndicator = try #require(verticalIndicator(in: animatedScrollView))
        #expect(
            afterAnimatedIndicator.frame.maxX > 380,
            "animated drawer close left vertical scroll indicator displaced: \(afterAnimatedIndicator.frame)",
        )
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView { return scrollView }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) { return found }
        }
        return nil
    }

    private func verticalIndicator(in scrollView: UIScrollView) -> UIView? {
        scrollView.subviews
            .filter { String(describing: type(of: $0)).contains("ScrollIndicator") }
            .max(by: { $0.frame.height < $1.frame.height })
    }

    private func shellInWindow() -> (UIWindow, DrawerContainerController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let shell = ShellState()
        let context = ShellLayerContext()
        let controller = DrawerContainerController(
            shell: shell,
            context: context,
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
        return (window, controller)
    }
}

@MainActor
@Observable
private final class DrawerCardScrollProbeState {
    var sessionId: String? = nil
}

private struct DrawerCardScrollProbeView: View {
    @Bindable var state: DrawerCardScrollProbeState

    var body: some View {
        NavigationStack {
            Group {
                if let id = state.sessionId {
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(0..<40, id: \.self) { index in
                                Text(verbatim: "\(id) Row \(index)")
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .id(id)
                } else {
                    Color.clear
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .navigationTitle("Session")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
