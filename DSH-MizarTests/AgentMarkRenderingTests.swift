//
//  AgentMarkRenderingTests.swift
//  DSH-MizarTests
//
//  Every agent in the capsule and the expanded card draws `AgentMark`, which
//  loads a template vector from the asset catalogue. A mark that fails to load,
//  or that loads and then paints nothing, is the row with no icon.
//

import UIKit
import SwiftUI
import Testing
@testable import DSH_Mizar

@MainActor
struct AgentMarkRenderingTests {
    @Test func everyEngineHasADistinctCatalogueMark() {
        let names = AgentEngine.allCases.map(\.markAssetName)
        #expect(Set(names).count == AgentEngine.allCases.count)
        #expect(names == [
            "AgentMarkDSH",
            "AgentMarkClaude",
            "AgentMarkCodex",
            "AgentMarkOpenCode",
            "AgentMarkGrok",
            "AgentMarkAntigravity",
        ])
    }

    @Test func surfacesShareTheirEnginesMark() {
        #expect(AgentTarget(engine: .claude, surface: .gui).engine.markAssetName == "AgentMarkClaude")
        #expect(AgentTarget(engine: .claude, surface: .cli).engine.markAssetName == "AgentMarkClaude")
        #expect(AgentTarget(engine: .codex, surface: .gui).engine.markAssetName == "AgentMarkCodex")
        #expect(AgentTarget(engine: .codex, surface: .cli).engine.markAssetName == "AgentMarkCodex")
        #expect(AgentTarget(engine: .dsh, surface: nil).engine.markAssetName == "AgentMarkDSH")
        #expect(AgentTarget(engine: .opencode, surface: nil).engine.markAssetName == "AgentMarkOpenCode")
        #expect(AgentTarget(engine: .grok, surface: nil).engine.markAssetName == "AgentMarkGrok")
        #expect(
            AgentTarget(engine: .antigravity, surface: nil).engine.markAssetName
                == "AgentMarkAntigravity"
        )
    }

    @Test(arguments: AgentEngine.allCases)
    func theCatalogueMarkPaintsInk(_ engine: AgentEngine) throws {
        let image = try loadMark(named: engine.markAssetName)
        let side: CGFloat = 64
        let ink = try inkPixels(of: image, side: side)
        #expect(
            ink > 40 && ink < Int(side * side) / 2,
            "\(engine.markAssetName) painted \(ink) ink pixels",
        )
    }

    @Test(arguments: AgentEngine.allCases)
    func swiftUIDrawsTheMark(_ engine: AgentEngine) throws {
        let rendered = try SnapshotHarness.render(
            AgentMark(engine: engine, size: 32)
                .frame(width: 48, height: 48)
                .background(Color.white),
            size: CGSize(width: 48, height: 48),
            scale: 2,
        )
        let side = rendered.size.width * rendered.scale
        let ink = try inkPixels(of: rendered, side: side)
        #expect(
            ink > 40 && ink < Int(side * side) / 2,
            "SwiftUI \(engine.markAssetName) painted \(ink) ink pixels",
        )
    }

    private func loadMark(named name: String) throws -> UIImage {
        let candidates = [Bundle.main, Bundle(for: BundleToken.self)]
        for bundle in candidates {
            if let image = UIImage(named: name, in: bundle, compatibleWith: nil), image.size.width > 0 {
                return image
            }
        }
        Issue.record("UIImage(named: \(name)) was nil in \(candidates.map(\.bundlePath))")
        throw AgentMarkProbeError.missing
    }

    /// Pixels that are not the white paper the probe draws on.
    private func inkPixels(of image: UIImage, side: CGFloat) throws -> Int {
        let pixels = max(16, Int(side.rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixels, height: pixels), format: format)
        let bitmap = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
            // Catalogue marks are template masks and paint nothing until tinted.
            // A SwiftUI snapshot is already an opaque picture (white paper plus
            // the mark). Tinting that picture blacks out the paper, so a blank
            // icon would still count as ink.
            let source = image.renderingMode == .alwaysTemplate
                ? image.withTintColor(.black, renderingMode: .alwaysOriginal)
                : image
            source.draw(in: CGRect(x: 4, y: 4, width: pixels - 8, height: pixels - 8))
        }
        guard let cg = bitmap.cgImage else { throw AgentMarkProbeError.missing }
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
        guard drawn else { throw AgentMarkProbeError.missing }
        var ink = 0
        for index in stride(from: 0, to: bytes.count, by: 4) {
            let r = bytes[index]
            let g = bytes[index + 1]
            let b = bytes[index + 2]
            if r < 245 || g < 245 || b < 245 { ink += 1 }
        }
        return ink
    }
}

private enum AgentMarkProbeError: Error {
    case missing
}

/// An app type, so `Bundle(for:)` is the application bundle that owns the catalogue.
private final class BundleToken: NSObject {}
