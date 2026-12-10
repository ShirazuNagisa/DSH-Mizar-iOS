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
