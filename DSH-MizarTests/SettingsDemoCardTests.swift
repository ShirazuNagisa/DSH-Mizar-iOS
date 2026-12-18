//
//  SettingsDemoCardTests.swift
//  DSH-MizarTests
//
//  Layout and visual-render checks for the Settings education cards. Every
//  card — in each toggled state — has to fit a 320- and a 350-point column at
//  both normal and accessibility5 Dynamic Type without overflowing its width.
//
//  The contact-sheet export is opt-in (`MIZAR_EXPORT_DEMO_PREVIEWS=1`) so normal
//  test runs never write outside the sandbox.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@Suite(.serialized)
@MainActor
struct SettingsDemoCardTests {
    private enum Scheme: String, CaseIterable {
        case light
        case dark
    }

    private struct CardCase {
        let name: String
        let light: Bool
        let build: @MainActor () -> AnyView
    }

    private static func cases() -> [CardCase] {
        [
            CardCase(name: "appearance-apple", light: true) {
                AnyView(SettingsDemoCatalog.appearanceStyle(style: .appleDesign, previewPhase: 0.52))
            },
            CardCase(name: "appearance-classic", light: true) {
                AnyView(SettingsDemoCatalog.appearanceStyle(style: .classic, previewPhase: 0.52))
            },
            CardCase(name: "guided-on", light: true) {
                AnyView(SettingsDemoCatalog.guidedSend(guided: true, previewPhase: 0.32))
            },
            CardCase(name: "guided-off", light: true) {
                AnyView(SettingsDemoCatalog.guidedSend(guided: false, previewPhase: 0.44))
            },
            CardCase(name: "hold-on", light: true) {
                AnyView(SettingsDemoCatalog.holdToDictate(enabled: true, previewPhase: 0.46))
            },
            CardCase(name: "hold-off", light: false) {
                AnyView(SettingsDemoCatalog.holdToDictate(enabled: false, previewPhase: 0.46))
            },
            CardCase(name: "drawer-on", light: true) {
                AnyView(SettingsDemoCatalog.drawerSwipe(enabled: true, previewPhase: 0.28))
            },
            CardCase(name: "drawer-off", light: false) {
                AnyView(SettingsDemoCatalog.drawerSwipe(enabled: false, previewPhase: 0.25))
            },
            CardCase(name: "live-on", light: true) {
                AnyView(SettingsDemoCatalog.liveActivity(enabled: true, previewPhase: 0.80))
            },
            CardCase(name: "live-off", light: false) {
                AnyView(SettingsDemoCatalog.liveActivity(enabled: false, previewPhase: 0.80))
            },
            CardCase(name: "transfer-lan-p2p", light: true) {
                AnyView(SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: true,
                    directConnection: true,
                    previewPhase: 0.45,
                ))
            },
            CardCase(name: "transfer-lan-only", light: true) {
                AnyView(SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: true,
                    directConnection: false,
                    previewPhase: 0.45,
                ))
            },
            CardCase(name: "transfer-p2p-only", light: true) {
                AnyView(SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: false,
                    directConnection: true,
                    previewPhase: 0.45,
                ))
            },
            CardCase(name: "transfer-relay-only", light: true) {
                AnyView(SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: false,
                    directConnection: false,
                    previewPhase: 0.45,
                ))
            },
        ]
    }

    @Test("every demo card fits 320 and 350 points at both type sizes")
    func everyDemoCardFitsNarrowColumns() {
        let widths: [CGFloat] = [320, 350]
        let typeSizes: [DynamicTypeSize] = [.large, .accessibility5]

        for cardCase in Self.cases() {
            for scheme in Scheme.allCases {
                for width in widths {
                    for typeSize in typeSizes {
                        let colorScheme: ColorScheme = scheme == .dark ? .dark : .light
                        let card = cardCase.build()
                            .environment(\.dynamicTypeSize, typeSize)
                            .environment(\.colorScheme, colorScheme)
                        let controller = UIHostingController(rootView: card)
                        let fitting = controller.sizeThatFits(
                            in: CGSize(width: width, height: 20_000),
                        )
                        let label = "\(cardCase.name) \(scheme.rawValue) \(Int(width))pt \(typeSize)"
                        #expect(fitting.width.isFinite, "\(label): non-finite width \(fitting)")
                        #expect(fitting.height.isFinite, "\(label): non-finite height \(fitting)")
                        #expect(fitting.width > 0, "\(label): zero width")
                        #expect(fitting.height > 0, "\(label): zero height")
                        #expect(
                            fitting.width <= width + 0.5,
                            "\(label): width overflow \(fitting.width) > \(width)",
                        )
                        #expect(
                            fitting.height >= 84,
                            "\(label): stage shorter than 84pt: \(fitting.height)",
                        )
                        #expect(
                            fitting.height < 2_000,
                            "\(label): unexpectedly tall card: \(fitting.height)",
                        )
                    }
                }
            }
        }
    }

    @Test("demo copy exists in both localizations")
    func demoCopyIsLocalized() throws {
        let keys = [
            "Two interface languages",
            "Switch between Apple Design and Classic anytime.",
            "Guide while running",
            "Send directly into an active turn, or hold until it finishes.",
            "Hold to speak",
            "Press and hold the input field to dictate, slide up to cancel.",
            "Swipe for sidebars",
            "Swipe across the screen to open workspaces or turns.",
            "Track on the Lock Screen",
            "Follow a running task from the Lock Screen and Dynamic Island.",
            "Automatic fastest route",
            "Use local network or direct links first, falling back to relay.",
        ]
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let appDirectory = testsDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("DSH-Mizar")
        for language in ["en", "zh-Hans"] {
            let url = appDirectory
                .appendingPathComponent("\(language).lproj")
                .appendingPathComponent("Localizable.strings")
            let text = try String(contentsOf: url, encoding: .utf8)
            for key in keys {
                #expect(text.contains("\"\(key)\" ="), "\(language) is missing \(key)")
            }
        }
    }

    @Test("renders preview contact sheets when MIZAR_EXPORT_DEMO_PREVIEWS=1")
    func renderPreviewSheetForCommanderInspection() throws {
        guard ProcessInfo.processInfo.environment["MIZAR_EXPORT_DEMO_PREVIEWS"] == "1" else {
            return
        }
        let outputDirectory = URL(
            fileURLWithPath: "/Users/shirazunagisa/.gemini/antigravity/brain/93c7dc0c-3971-4669-abb1-ce550f7c282f/scratch",
            isDirectory: true,
        )
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        for scheme in Scheme.allCases {
            let colorScheme: ColorScheme = scheme == .dark ? .dark : .light
            let sheet = DemoPreviewSheet(colorScheme: colorScheme)
            let host = UIHostingController(rootView: sheet)
            let fitting = host.sizeThatFits(in: CGSize(width: 350, height: 20_000))
            let height = max(1, ceil(fitting.height))

            let renderer = ImageRenderer(
                content: sheet.frame(width: 350, height: height),
            )
            renderer.scale = 2
            renderer.proposedSize = ProposedViewSize(width: 350, height: height)
            renderer.isOpaque = true
            guard let image = renderer.uiImage, let png = image.pngData() else {
                Issue.record("Could not render \(scheme.rawValue) demo preview sheet")
                continue
            }
            let url = outputDirectory.appendingPathComponent(
                "wave2-demo-cards-\(scheme.rawValue).png",
            )
            try png.write(to: url, options: .atomic)
            let written = try #require(UIImage(contentsOfFile: url.path))
            let pixels = try #require(written.cgImage)
            #expect(pixels.width == 700, "\(scheme.rawValue) sheet is not 350pt @2x wide")
            #expect(pixels.height > 400, "\(scheme.rawValue) sheet is unexpectedly short")
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }
}

// MARK: - Contact sheet

@MainActor
private struct DemoPreviewSheet: View {
    let colorScheme: ColorScheme

    private var background: Color {
        colorScheme == .dark
            ? Color(red: 0.055, green: 0.06, blue: 0.075)
            : Color(red: 0.949, green: 0.953, blue: 0.965)
    }

    private var surface: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(colorScheme == .dark ? "Wave 2 Demo Cards · Dark" : "Wave 2 Demo Cards · Light")
                .font(.headline)
                .foregroundStyle(.primary)

            row("Appearance · Apple Design", phase: 0.54) {
                SettingsDemoCatalog.appearanceStyle(style: .appleDesign, previewPhase: 0.54)
            }
            row("Appearance · Classic", phase: 0.56) {
                SettingsDemoCatalog.appearanceStyle(style: .classic, previewPhase: 0.56)
            }
            row("Guided Send · ON", phase: 0.32) {
                SettingsDemoCatalog.guidedSend(guided: true, previewPhase: 0.32)
            }
            row("Guided Send · OFF (queued)", phase: 0.44) {
                SettingsDemoCatalog.guidedSend(guided: false, previewPhase: 0.44)
            }
            row("Hold to Dictate · ON", phase: 0.46) {
                SettingsDemoCatalog.holdToDictate(enabled: true, previewPhase: 0.46)
            }
            row("Hold to Dictate · OFF", phase: nil) {
                SettingsDemoCatalog.holdToDictate(enabled: false)
            }
            row("Drawer Swipe · ON", phase: 0.28) {
                SettingsDemoCatalog.drawerSwipe(enabled: true, previewPhase: 0.28)
            }
            row("Drawer Swipe · OFF", phase: 0.25) {
                SettingsDemoCatalog.drawerSwipe(enabled: false, previewPhase: 0.25)
            }
            row("Live Activity · ON", phase: 0.80) {
                SettingsDemoCatalog.liveActivity(enabled: true, previewPhase: 0.80)
            }
            row("Live Activity · OFF", phase: nil) {
                SettingsDemoCatalog.liveActivity(enabled: false)
            }
            row("Transfer · LAN + P2P", phase: 0.45) {
                SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: true,
                    directConnection: true,
                    previewPhase: 0.45,
                )
            }
            row("Transfer · LAN only", phase: 0.45) {
                SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: true,
                    directConnection: false,
                    previewPhase: 0.45,
                )
            }
            row("Transfer · P2P only", phase: 0.45) {
                SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: false,
                    directConnection: true,
                    previewPhase: 0.45,
                )
            }
            row("Transfer · Relay only", phase: 0.45) {
                SettingsDemoCatalog.transferRoute(
                    localNetworkFirst: false,
                    directConnection: false,
                    previewPhase: 0.45,
                )
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Global Interface Picker · Animated Previews")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    AppleDesignInterfaceDemo(previewPhase: 0.48)
                        .frame(maxWidth: .infinity)
                        .frame(height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    ClassicInterfaceDemo(previewPhase: 0.48)
                        .frame(maxWidth: .infinity)
                        .frame(height: 112)
                        .background(
                            Color.primary.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous),
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .padding(10)
                .background(
                    surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                )
            }
        }
        .padding(16)
        .frame(width: 350, alignment: .leading)
        .background(background)
        .environment(\.colorScheme, colorScheme)
        .environment(\.dynamicTypeSize, .large)
    }

    private func row<Illustration: View>(
        _ label: String,
        phase: Double?,
        @ViewBuilder card: () -> SettingsDemoCard<Illustration>,
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            card()
                .padding(12)
                .background(
                    surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                )
        }
    }
}
