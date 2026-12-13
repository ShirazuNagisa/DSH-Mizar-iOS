import Foundation
import MizarKit
import SwiftUI
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
@Suite("Inline Markdown rendering")
struct InlineMarkdownRenderingTests {
    @Test("equal inputs share the render skip boundary")
    func equalInputsMatch() {
        let original = InlineMarkdownText(
            text: "A **finished** line",
            underlinePreviewLinks: false,
        )

        #expect(
            original
                == InlineMarkdownText(
                    text: "A **finished** line",
                    underlinePreviewLinks: false,
                )
        )
        #expect(
            original
                != InlineMarkdownText(
                    text: "A **finished** line.",
                    underlinePreviewLinks: false,
                )
        )
        #expect(
            original
                != InlineMarkdownText(
                    text: "A **finished** line",
                    underlinePreviewLinks: true,
                )
        )
    }

    @Test("the real inline parse keeps characters and text semantics")
    func realParseKeepsTextSemantics() throws {
        let source = "Hello **bold** `code` and [plain](https://example.com)"
        let parsed = try #require(InlineMarkdownText.attributedString(
            for: source,
            underlinePreviewLinks: true,
        ))

        #expect(String(parsed.characters) == "Hello bold code and plain")

        let bold = parsed.runs.first {
            String(parsed[$0.range].characters) == "bold"
        }
        #expect(
            bold?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        )

        let code = parsed.runs.first {
            String(parsed[$0.range].characters) == "code"
        }
        #expect(code?.inlinePresentationIntent?.contains(.code) == true)

        let web = parsed.runs.first {
            String(parsed[$0.range].characters) == "plain"
        }
        let webUnderline: Text.LineStyle? = web?.underlineStyle
        #expect(web?.link == URL(string: "https://example.com"))
        #expect(webUnderline == nil)
    }

    @Test("dark mode underlines only previewable local file links")
    func darkModeUnderlinesPreviewLinks() throws {
        let source = "[report](</tmp/report.pdf>) [web](https://example.com)"
        let dark = try #require(InlineMarkdownText.attributedString(
            for: source,
            underlinePreviewLinks: true,
        ))
        let light = try #require(InlineMarkdownText.attributedString(
            for: source,
            underlinePreviewLinks: false,
        ))

        let darkReport = dark.runs.first {
            String(dark[$0.range].characters) == "report"
        }
        let lightReport = light.runs.first {
            String(light[$0.range].characters) == "report"
        }
        let darkWeb = dark.runs.first {
            String(dark[$0.range].characters) == "web"
        }
        let darkReportUnderline: Text.LineStyle? = darkReport?.underlineStyle
        let lightReportUnderline: Text.LineStyle? = lightReport?.underlineStyle
        let darkWebUnderline: Text.LineStyle? = darkWeb?.underlineStyle

        #expect(darkReport?.link.flatMap(LocalFileLink.path(in:)) == "/tmp/report.pdf")
        #expect(darkReportUnderline == Text.LineStyle.single)
        #expect(lightReport?.link.flatMap(LocalFileLink.path(in:)) == "/tmp/report.pdf")
        #expect(lightReportUnderline == nil)
        #expect(darkWeb?.link == URL(string: "https://example.com"))
        #expect(darkWebUnderline == nil)
    }

    @Test("a streaming revision parses the current source, not the earlier one")
    func streamingRevisionUsesCurrentSource() throws {
        let unfinished = InlineMarkdownText(
            text: "A **half",
            underlinePreviewLinks: false,
        )
        let revised = InlineMarkdownText(
            text: "A **half** and a [report](</tmp/report.pdf>)",
            underlinePreviewLinks: true,
        )
        let parsed = try #require(InlineMarkdownText.attributedString(
            for: revised.text,
            underlinePreviewLinks: revised.underlinePreviewLinks,
        ))

        #expect(unfinished != revised)
        #expect(String(parsed.characters) == "A half and a report")
        let reportRun = parsed.runs.first {
            String(parsed[$0.range].characters) == "report"
        }
        let reportUnderline: Text.LineStyle? = reportRun?.underlineStyle
        #expect(
            reportUnderline == Text.LineStyle.single
        )
    }
}
