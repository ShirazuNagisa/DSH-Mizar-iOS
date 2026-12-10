import Testing
import QuartzCore
import SwiftUI
import UIKit
@testable import DSH_Mizar

/// The conversation page's top inset while the card scales and after it is home.
///
/// The page reads `ShellLayerContext.screenInsets`, which the container writes
/// from its own `safeAreaInsets`; the card hosting view's inset is not the
/// input. UIKit takes the safe area from a view's frame in the window,
/// transform included. A card at 94% is short by about 26 points, so the page
/// lays out too high; the shrink hides that, and returning home shows it, then
/// correcting the inset jumps the page down. The card's scale stays on the
/// layer, which does not change that inset.
@Suite("The card's safe area after a layer scale")
@MainActor
struct DrawerSafeAreaTests {
    @Test("scaling the card on its layer leaves the hosting view's top inset")
    func cardScaleLeavesTheTopInset() {
        let (window, root, card, host) = hostInWindow()
        defer { window.isHidden = true }
        root.view.layoutIfNeeded()
        let screenTop = host.view.safeAreaInsets.top
        let size = card.bounds.size

        let open = DrawerLook(progress: 1, leadingWidth: 320, trailingWidth: 300, size: size)
        DrawerContainerController.placeCard(open.cardTransform, on: card)
        root.view.layoutIfNeeded()
        #expect(abs(host.view.safeAreaInsets.top - screenTop) < 0.5)

        let home = DrawerLook(progress: 0, leadingWidth: 320, trailingWidth: 300, size: size)
        #expect(CATransform3DIsIdentity(home.cardTransform))
        DrawerContainerController.placeCard(home.cardTransform, on: card)
        root.view.layoutIfNeeded()
        #expect(abs(host.view.safeAreaInsets.top - screenTop) < 0.5)
    }

    /// The page's top inset is `context.screenInsets`, not the hosting view's
    /// own. A home-gesture return reports the scaled window's shorter top
    /// inset at the same size; taking it would put the bar under the island.
    /// The shell keeps the full one until the window itself changes size.
    @Test("a shorter top inset at the same window size does not move the page")
    func shortTopInsetAtTheSameSizeIsIgnored() {
        let (window, controller, context) = shellInWindow()
        defer { window.isHidden = true }
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        controller.viewSafeAreaInsetsDidChange()
        controller.view.layoutIfNeeded()
        let full = controller.view.safeAreaInsets.top
        #expect(full > 40)
        #expect(abs((context.screenInsets?.top ?? 0) - full) < 0.5)

        controller.additionalSafeAreaInsets.top = 0
        controller.viewSafeAreaInsetsDidChange()
        controller.view.layoutIfNeeded()
        #expect(controller.view.safeAreaInsets.top < full - 10)
        #expect(abs((context.screenInsets?.top ?? 0) - full) < 0.5)

        controller.additionalSafeAreaInsets.top = 59
        controller.viewSafeAreaInsetsDidChange()
        controller.view.layoutIfNeeded()
        #expect(abs((context.screenInsets?.top ?? 0) - full) < 0.5)
    }

    private func shellInWindow() -> (UIWindow, DrawerContainerController, ShellLayerContext) {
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
        return (window, controller, context)
    }

    private func hostInWindow() -> (UIWindow, UIViewController, UIView, UIHostingController<Color>) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.additionalSafeAreaInsets = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        root.view.frame = window.bounds

        let card = UIView(frame: root.view.bounds)
        root.view.addSubview(card)

        let host = UIHostingController(rootView: Color.clear)
        host.safeAreaRegions = .keyboard
        root.addChild(host)
        card.addSubview(host.view)
        host.view.frame = card.bounds
        host.didMove(toParent: root)
        return (window, root, card, host)
    }
}
