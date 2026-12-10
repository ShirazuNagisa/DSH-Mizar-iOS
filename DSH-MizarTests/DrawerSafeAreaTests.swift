import Testing
import QuartzCore
import SwiftUI
import UIKit
@testable import DSH_Mizar

/// The page's own safe area while the card scales and after it is home.
///
/// The card's content is placed from `ShellLayerContext.screenInsets`, which
/// the container writes from its own `safeAreaInsets`. UIKit chrome inside the
/// page -- a navigation bar, a composer -- takes the safe area from the card
/// hosting view instead, and UIKit works that out from the view's frame in the
/// window, an ancestor's layer transform included. A card at 94 % is short by
/// about 26 points, so a measurement taken while a drawer is out hands the page
/// the scaled frame's insets, and nothing measures again when the transform
/// goes away. `DrawerContainerController.restorePageSafeArea()` is that second
/// measurement.
@Suite("The card's safe area when it comes home")
@MainActor
struct DrawerSafeAreaTests {
    @Test("the page's safe area is measured again when the card is home")
    func pageSafeAreaIsMeasuredAgainWhenTheCardIsHome() {
        let (window, controller) = shellInWindow()
        defer { window.isHidden = true }
        let host = controller.cardHost.view!
        let full = host.safeAreaInsets.top
        #expect(full > 40)

        // The drawer out: the card is at 94 %, and the whole tree is laid out
        // -- which is what a return from the app switcher does to it.
        controller.show(progress: 1)
        let size = window.frame.size
        window.frame = CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height + 1))
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        #expect(host.safeAreaInsets.top < full - 10, "the page was not measured from the scaled card")

        // The drawer put away. The transform is gone, and the page has to be
        // measured again at its real size.
        controller.show(progress: 0)
        controller.view.layoutIfNeeded()
        #expect(abs(host.safeAreaInsets.top - full) < 0.5)
        #expect(abs(host.safeAreaInsets.bottom - controller.view.safeAreaInsets.bottom) < 0.5)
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
