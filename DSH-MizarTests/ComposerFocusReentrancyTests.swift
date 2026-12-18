//
//  ComposerFocusReentrancyTests.swift
//  DSH-MizarTests
//
//  Regression lock for the iOS 26/27 AttributeGraph deadlock caused by calling
//  `UITextView.becomeFirstResponder()` / `resignFirstResponder()` synchronously
//  inside `ComposerTextInput.updateUIView(_:context:)`, and for stale
//  `wantsFocus == true` frames bouncing focus back when opening the sidebar.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct ComposerFocusReentrancyTests {
    @Test("updateUIView never calls becomeFirstResponder or resignFirstResponder synchronously")
    func updateUIViewDefersFirstResponderChanges() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/ComposerView.swift")
        let start = try #require(source.range(of: "func updateUIView(_ editor: ComposerEditorView, context: Context)"))
        let end = try #require(source.range(of: "final class ComposerEditorView: UITextView", range: start.upperBound..<source.endIndex))
        let updateBody = String(source[start.lowerBound..<end.lowerBound])

        #expect(
            !updateBody.contains("editor.becomeFirstResponder()"),
            "Calling becomeFirstResponder() synchronously in updateUIView re-enters AttributeGraph on iOS 26/27",
        )
        #expect(
            !updateBody.contains("editor.resignFirstResponder()"),
            "Calling resignFirstResponder() synchronously in updateUIView re-enters AttributeGraph on iOS 26/27",
        )
    }

    @Test("opening a drawer clears composerFocused and guards auto-focus in SessionDetailView")
    func drawerOpenClearsComposerFocusContract() throws {
        let source = try AppSourceContract.text(at: "DSH-Mizar/Views/Conversation/SessionDetailView.swift")
        #expect(
            source.contains("shell.isDragging || shell.isSettling || shell.settled != nil"),
            "SessionDetailView must dismiss composer panels and focus when a drawer opens or settles",
        )
    }

    @Test("stale wantsFocus=true after resignFirstResponder does not bounce focus back")
    func staleWantsFocusDoesNotBounceAfterSidebarResign() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first,
        )
        let box = FocusHarnessState()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let host = UIHostingController(rootView: FocusHarnessView(state: box))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        let editor = try #require(findEditor(in: host.view))

        // 1. SwiftUI asks for focus: must NOT become first responder synchronously
        // during the update pass, and must become first responder on the next turn.
        box.wantsFocus = true
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(!editor.isFirstResponder, "becomeFirstResponder ran synchronously during updateUIView")

        try await Task.sleep(for: .milliseconds(80))
        #expect(editor.isFirstResponder, "deferred focus change should focus the editor")

        // 2. Simulate tapping the top-left sidebar button: UIKit resigns first responder
        // BEFORE SwiftUI has consumed onFocusChanged(false), and a stale render arrives
        // while `wantsFocus` is still `true`.
        _ = editor.resignFirstResponder()
        #expect(!editor.isFirstResponder)

        // Trigger a SwiftUI re-render while `box.wantsFocus` is STILL `true`.
        box.tick += 1
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #expect(!editor.isFirstResponder, "stale wantsFocus=true synchronously re-focused the editor")

        try await Task.sleep(for: .milliseconds(80))
        #expect(!editor.isFirstResponder, "stale wantsFocus=true bounced focus back after sidebar resign")
    }

    private func findEditor(in view: UIView) -> ComposerEditorView? {
        if let editor = view as? ComposerEditorView { return editor }
        for subview in view.subviews {
            if let found = findEditor(in: subview) { return found }
        }
        return nil
    }
}

@MainActor
@Observable
private final class FocusHarnessState {
    var text = ""
    var wantsFocus = false
    var tick = 0
}

private struct FocusHarnessView: View {
    @Bindable var state: FocusHarnessState

    var body: some View {
        VStack {
            Text(verbatim: "\(state.tick)")
            ComposerTextInput(
                text: $state.text,
                expanded: false,
                wantsFocus: state.wantsFocus,
                onFocusChanged: { state.wantsFocus = $0 },
                onMeasuredHeight: { _ in },
            )
            .frame(height: 44)
        }
    }
}
