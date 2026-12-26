//
//  KittyPlaceholderBidiTests.swift
//
//  Mochi patch (kitty-placeholder-bidi): a Kitty Unicode placeholder cell
//  (U+10EEEE) carries its image row and column as combining marks. From row 53
//  on those marks are Hebrew, Arabic and Syriac points; they must not make the
//  row right-to-left, which drew the lower part of tall pictures mirrored.
//
#if os(macOS)
import Foundation
import AppKit
import Testing

@testable import SwiftTerm

final class KittyPlaceholderBidiTests: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}

    let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    /// One row of `cols` placeholder cells for image row `row`, the way Claude Code writes it.
    func placeholderRow(_ row: Int, cols: Int) -> String {
        let base = "\u{10EEEE}"
        let mark = String(UnicodeScalar(KittyPlaceholder.diacritics[row])!)
        let first = base + mark + String(UnicodeScalar(KittyPlaceholder.diacritics[0])!)
        return "\u{1b}[38;2;0;0;7m" + first + String(repeating: base + mark, count: cols - 1) + "\u{1b}[39m"
    }

    func layoutRow0(cols: Int, _ text: String) -> (Terminal, BidiRowLayout?) {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: cols, rows: 4))
        terminal.feed(text: text)
        let layout = TerminalBidi.layout(row: 0, buffer: terminal.buffer, cols: cols,
                                         terminal: terminal, font: font,
                                         hostPolicy: .respectTerminal)
        return (terminal, layout)
    }

    @Test func placeholderRowsNeverNeedBidi() {
        // Rows 35-52 use Hebrew accents, 53 a Hebrew point, 54+ Arabic and Syriac marks.
        for row in [0, 35, 52, 53, 54, 63, 85, 100, 120] {
            let (terminal, layout) = layoutRow0(cols: 12, placeholderRow(row, cols: 10))
            #expect(!TerminalBidi.mayNeedBidi(line: terminal.buffer.lines[0], cols: 12))
            #expect(layout == nil)
        }
    }

    @Test func placeholderProbeIsStrongLeftToRight() {
        let cell: Character = "\u{10EEEE}\u{0610}"
        #expect(TerminalBidi.probeScalar(for: cell) == 0x0041)
    }

    @Test func placeholdersKeepColumnOrderInRightToLeftRow() throws {
        // Real Hebrew text first, then picture cells: the row is RTL, but the
        // picture's own cells stay in left-to-right order.
        let (_, layout) = layoutRow0(cols: 12, "שלום " + placeholderRow(60, cols: 4))
        let l = try #require(layout)
        let picture = (5..<9).map { l.logicalToVisualCol[$0] }
        #expect(picture == picture.sorted())
        #expect(zip(picture, picture.dropFirst()).allSatisfy { $1 == $0 + 1 })
    }
}
#endif
