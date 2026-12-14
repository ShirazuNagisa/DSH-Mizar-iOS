//
//  AgentMark.swift
//  DSH-Mizar
//
//  The four agents' own marks -- the whale, the sunburst, the knot and the
//  terminal prompt -- in their own colours.
//
//  The paths are the desktop's (`AGI Mizar/ui/src/icons.tsx`), shipped as
//  template vectors in the asset catalogue so one drawing serves every size
//  and the colour is decided here. A mark is per engine, not per surface: CC
//  GUI and CC CLI are both Claude, and the name beside the mark says which.
//

import SwiftUI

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
        }
    }

    /// The colour the mark is drawn in.
    ///
    /// DeepSeek's blue and Claude's terracotta are their products' own. OpenAI
    /// draws its knot in plain ink, which would be the one grey mark in a row
    /// of coloured ones, so Codex takes the blue-to-violet of its app icon.
    /// OpenCode's prompt is a terminal glyph rather than a brand mark, so it is
    /// drawn in terminal green -- a colour no other row claims.
    var markStyle: AnyShapeStyle {
        switch self {
        case .dsh:
            AnyShapeStyle(Color(red: 77 / 255, green: 107 / 255, blue: 254 / 255))
        case .claude:
            AnyShapeStyle(Color(red: 217 / 255, green: 119 / 255, blue: 87 / 255))
        case .opencode:
            AnyShapeStyle(Color(red: 23 / 255, green: 163 / 255, blue: 122 / 255))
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
}
