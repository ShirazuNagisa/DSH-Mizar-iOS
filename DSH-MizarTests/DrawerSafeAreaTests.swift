import Testing
import QuartzCore
import SwiftUI
import UIKit
@testable import DSH_Mizar

/// The conversation page's top inset while the card scales and after it is home.
///
/// UIKit takes the safe area from a view's frame in the window, transform
/// included. A card at 94% is short by about 26 points, so the page lays out
/// too high; the shrink hides that, and returning home shows it, then
/// correcting the inset jumps the page down. The card's scale stays on the
/// layer, which does not change that inset.
@Suite("The card's safe area after a layer scale")
@MainActor
struct DrawerSafeAreaTests {
    @Test("scaling the card on its layer leaves the page's top inset")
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
