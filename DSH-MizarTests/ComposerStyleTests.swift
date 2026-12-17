//
//  ComposerStyleTests.swift
//  DSH-MizarTests
//
//  The Appearance shelf's choice, and the pictures that explain it.
//
//  The stored value is what Wave 2's composer will read. An absent key and a
//  value this build does not know both have to come back as Apple Design —
//  Classic is a choice the operator makes, not the fallback a bad write gets.
//

import Foundation
import SwiftUI
import UIKit
import Testing
@testable import DSH_Mizar

@MainActor
struct ComposerStyleTests {
    @Test("a fresh install and an unknown value are Apple Design")
    func defaultsToAppleDesign() {
        let name = "composer-style-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(ComposerStyle.storageKey == "mizar.composerStyle")
        #expect(ComposerStyle.allCases == [.appleDesign, .classic])
        #expect(ComposerStyle.resolved(in: defaults) == .appleDesign)

        defaults.set("not-a-style", forKey: ComposerStyle.storageKey)
        #expect(ComposerStyle.resolved(in: defaults) == .appleDesign)

        defaults.set(ComposerStyle.classic.rawValue, forKey: ComposerStyle.storageKey)
        #expect(ComposerStyle.resolved(in: defaults) == .classic)

        defaults.set(ComposerStyle.appleDesign.rawValue, forKey: ComposerStyle.storageKey)
        #expect(ComposerStyle.resolved(in: defaults) == .appleDesign)
    }

    @Test("appearance is the first shelf and is not a relay banner target")
    func appearanceLeadsTheDirectory() throws {
        #expect(SettingsTopic.allCases.map(\.rawValue) == [
            "appearance",
            "notifications",
            "sending",
            "server",
            "transfer",
            "localAgent",
            "files",
            "logs",
            "community",
            "about",
        ])
        #expect(SettingsTopic.appearance.symbol == "paintbrush")
        try AppSourceContract.expectFragments(
            ["case .appearance: AppearanceSettingsView(onDone: onDone)"],
            in: "DSH-Mizar/Views/Settings/SettingsTopic.swift",
            describing: "the appearance page",
        )
        try AppSourceContract.expectFragments(
            [
                "settings.appearance.composer.\\(style.rawValue)",
                "withMizarAnimation(.mizarSnappy)",
                ".mizarFeedback(.selection, trigger: selection)",
                "SettingsSectionHeader(\"Interface style\")",
                "Apple Design is liquid glass for the whole app.",
                "Changes apply right away. You can switch back to Classic at any time.",
            ],
            in: "DSH-Mizar/Views/Settings/AppearanceSettingsView.swift",
            describing: "the composer pictures",
        )
    }

    @Test("the two pictures paint")
    func picturesPaint() throws {
        let rendered = try SnapshotHarness.render(
            ComposerStyleProbe(selection: .appleDesign),
            size: CGSize(width: 340, height: 200),
            scale: 2,
        )
        let ink = inkPixels(of: rendered)
        #expect(ink > 400, "the composer pictures painted \(ink) ink pixels")
    }
}

/// A binding the picker can write, without the `List` ImageRenderer cannot draw.
private struct ComposerStyleProbe: View {
    @State var selection: ComposerStyle

    var body: some View {
        ComposerStylePicker(selection: $selection)
            .padding(12)
    }
}

/// Pixels that are not the white paper the harness draws on.
private func inkPixels(of image: UIImage) -> Int {
    guard let cg = image.cgImage else { return 0 }
    let width = cg.width
    let height = cg.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return 0 }
    var ink = 0
    for index in stride(from: 0, to: bytes.count, by: 4) {
        let red = bytes[index]
        let green = bytes[index + 1]
        let blue = bytes[index + 2]
        if red < 245 || green < 245 || blue < 245 { ink += 1 }
    }
    return ink
}
