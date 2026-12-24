//
//  MarkdownTableWidthTests.swift
//  DSH-MizarTests
//
//  Two columns used to claim 240pt each and run off a ~361pt phone. A table
//  that can sit at 72pt per column now uses the viewport. One that cannot
//  keeps the old widths and scrolls.
//

import MizarKit
import Testing
import UIKit
@testable import DSH_Mizar

@MainActor
@Suite("Markdown table widths")
struct MarkdownTableWidthTests {
    @Test("two columns fit a 361pt phone and the long column keeps the extra width")
    func twoColumnsFitThePhone() {
        let table = MarkdownTable(
            header: ["路径", "说明"],
            rows: [[
                "Sources/App/Conversation/MarkdownMessage.swift",
                "这一列要说明整件事。文字长到按每列 220pt 的上限，两列加上内边距会撑出约 361pt 的 iPhone 正文区，右半截被裁掉。长说明必须分到更大的宽度，窄路径则在格内换行。",
            ]],
            alignments: [.leading, .leading],
        )
        let width: CGFloat = 361
        let widths = MarkdownTableGrid.columnWidths(for: table, availableWidth: width)
        #expect(widths.count == 2)
        #expect(widths.allSatisfy { $0 >= 72 })
        #expect(widths.reduce(0, +) == width - 40)
        #expect(widths[1] > widths[0])
        #expect(MarkdownTableGrid.fits(table, availableWidth: width))
        let natural = MarkdownTableGrid.columnWidths(for: table)
        #expect(natural.reduce(0, +) + 40 > width)
    }

    @Test("four columns that cannot meet the minimum width keep the scrolling widths")
    func fourColumnsKeepScrolling() {
        let table = MarkdownTable(
            header: ["甲", "乙", "丙", "丁"],
            rows: [["a", "b", "c", "d"]],
            alignments: [.leading, .leading, .leading, .leading],
        )
        let width: CGFloat = 361
        let fitted = MarkdownTableGrid.columnWidths(for: table, availableWidth: width)
        let natural = MarkdownTableGrid.columnWidths(for: table)
        #expect(fitted == natural)
        #expect(fitted.allSatisfy { $0 >= 84 && $0 <= 220 })
        #expect(fitted.reduce(0, +) + 80 > width)
        #expect(!MarkdownTableGrid.fits(table, availableWidth: width))
    }

    @Test("an unknown viewport keeps the 84...220 band")
    func nilWidthKeepsTheBand() {
        let table = MarkdownTable(
            header: ["键", "说明"],
            rows: [["id", "短"]],
            alignments: [.leading, .leading],
        )
        let widths = MarkdownTableGrid.columnWidths(for: table, availableWidth: nil)
        #expect(widths == MarkdownTableGrid.columnWidths(for: table))
        #expect(widths.allSatisfy { $0 >= 84 && $0 <= 220 })
        #expect(!MarkdownTableGrid.fits(table, availableWidth: nil))
    }
}
