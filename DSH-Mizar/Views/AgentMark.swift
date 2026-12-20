//
//  AgentMark.swift
//  DSH-Mizar
//
//  Each agent's own mark, in the colour that mark is known by.
//
//  The drawings are filled template vectors, so one asset serves every size
//  and the colour is decided here. DSH is DeepSeek's whale, Claude is the
//  sunburst, and Codex is OpenAI's knot -- the mark Codex ships with. OpenCode
//  is the tall squared O from its brand mark. Grok is the black-hole ring cut
//  by a slash. Antigravity is the rising-apex chevron over its levitating base.
//  A mark is per engine, not per surface: CC GUI and CC CLI are both Claude,
//  and the name beside the mark says which.
//

import SwiftUI
import UIKit

/// One agent's mark, coloured as the agent's own product colours it.
struct AgentMark: View {
    let engine: AgentEngine
    var size: CGFloat = 16

    var body: some View {
        Image(engine.markAssetName)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(engine.markStyle)
            .accessibilityHidden(true)
    }
}

extension AgentEngine {
    /// The template vector in the asset catalogue.
    var markAssetName: String {
        switch self {
        case .dsh: return "AgentMarkDSH"
        case .claude: return "AgentMarkClaude"
        case .codex: return "AgentMarkCodex"
        case .opencode: return "AgentMarkOpenCode"
        case .grok: return "AgentMarkGrok"
        case .antigravity: return "AgentMarkAntigravity"
        }
    }

    /// The colour the mark is drawn in.
    ///
    /// DeepSeek's blue and Claude's terracotta are their products' own. OpenAI
    /// draws its knot in plain ink, which would be the one grey mark in a row
    /// of coloured ones, so Codex takes the blue-to-violet of its app icon.
    /// OpenCode's squared O and Grok's ring are monochrome brand marks: the
    /// dark ink on a light row, white on a dark row, so the silhouette stays
    /// the brand's and still reads on Liquid Glass. Antigravity takes a crisp
    /// cyan-cobalt gradient, distinct from every other mark in the picker.
    var markStyle: AnyShapeStyle {
        switch self {
        case .dsh:
            AnyShapeStyle(Color(red: 77 / 255, green: 107 / 255, blue: 254 / 255))
        case .claude:
            AnyShapeStyle(Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255))
        case .opencode:
            Self.monochromeMark(light: UIColor(red: 33 / 255, green: 30 / 255, blue: 30 / 255, alpha: 1))
        case .grok:
            Self.monochromeMark(light: .black)
        case .antigravity:
            AnyShapeStyle(
                LinearGradient(
                    colors: [
                        Color(red: 56 / 255, green: 144 / 255, blue: 255 / 255),
                        Color(red: 20 / 255, green: 200 / 255, blue: 225 / 255),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing,
                ),
            )
        case .codex:
            AnyShapeStyle(
                LinearGradient(
                    colors: [
                        Color(red: 92 / 255, green: 135 / 255, blue: 255 / 255),
                        Color(red: 168 / 255, green: 102 / 255, blue: 255 / 255),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing,
                ),
            )
        }
    }

    /// A monochrome brand mark: its own dark ink in light mode, white in dark
    /// mode. A fixed black silhouette disappears on dark glass.
    private static func monochromeMark(light: UIColor) -> AnyShapeStyle {
        AnyShapeStyle(Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? .white : light
        }))
    }
}
