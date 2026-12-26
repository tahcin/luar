//
//  WideWrapTests.swift
//
//  A wide glyph that reaches the right margin with one cell left moves to the
//  next row whole. The cell it skips must become a blank in the current style:
//  before, it kept whatever was drawn there earlier (a letter, an inverse
//  cell), which showed as a stray cell at the edge, and a widening reflow then
//  joined that stale cell into the middle of the text.
//

import Foundation
import Testing

@testable import SwiftTerm

@Suite final class WideWrapTests: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {}

    private func makeTerminal(cols: Int = 10, rows: Int = 4) -> Terminal {
        Terminal(delegate: self,
                 options: TerminalOptions(cols: cols, rows: rows, scrollback: 10))
    }

    private func row(_ terminal: Terminal, _ index: Int) -> String {
        terminal.buffer.translateBufferLineToString(
            lineIndex: terminal.buffer.yDisp + index, trimRight: true,
            skipNullCellsFollowingWide: true).replacingOccurrences(of: "\0", with: " ")
    }

    /// Rows 0 and 1, one character per cell ("." for a null), for failure messages.
    private func dump(_ terminal: Terminal) -> String {
        (0..<2).map { r in
            (0..<terminal.cols).map { c -> String in
                let d = terminal.getCharData(col: c, row: r)!
                return d.code == 0 ? "." : String(d.getCharacter())
            }.joined()
        }.joined(separator: "|")
    }

    private func isBlank(_ terminal: Terminal, _ col: Int, _ row: Int) -> Bool {
        !terminal.getLine(row: row)!.hasContent(index: col)
    }

    private func cell(_ terminal: Terminal, _ col: Int, _ row: Int) -> CharData {
        terminal.getCharData(col: col, row: row)!
    }

    /// Old text in the last column does not survive a wide glyph wrapping past it.
    @Test func staleLetterInLastColumnIsBlanked() {
        let t = makeTerminal()
        t.feed(text: "ABCDEFGHIJ\r123456789中")
        #expect(isBlank(t, 9, 0), "\(dump(t))")
        #expect(row(t, 0) == "123456789", "\(row(t, 0).debugDescription)")
        #expect(row(t, 1) == "中", "\(row(t, 1).debugDescription)")
        #expect(t.buffer.lines[t.buffer.yBase + 1].isWrapped)
    }

    /// An inverse cell left at the edge (the "stray black cell") is replaced by a plain blank.
    @Test func staleInverseCellIsReplacedInTheCurrentStyle() {
        let t = makeTerminal()
        t.feed(text: "\u{1b}[1;10H\u{1b}[7m \u{1b}[m\u{1b}[1;1H123456789中")
        let edge = cell(t, 9, 0)
        #expect(isBlank(t, 9, 0), "\(dump(t))")
        #expect(!edge.attribute.style.contains(.inverse))
        #expect(edge.attribute == CharData.defaultAttr, "\(edge.attribute)")
    }

    /// The blank takes the pen's colours, so a background run reaches the edge.
    @Test func blankCarriesTheCurrentBackground() {
        let t = makeTerminal()
        t.feed(text: "\u{1b}[41m123456789中\u{1b}[m")
        let edge = cell(t, 9, 0)
        #expect(edge.code == 0, "\(dump(t))")
        #expect(edge.attribute.bg == .ansi256(code: 1))
        #expect(cell(t, 0, 1).attribute.bg == .ansi256(code: 1))
    }

    /// The bulk scalar path (a run of wide glyphs) blanks the skipped cell too.
    @Test func wideRunBlanksTheSkippedCell() {
        let t = makeTerminal()
        t.feed(text: "ABCDEFGHIJKLMNOPQRST\u{1b}[1;1Hx中中中中中中")
        #expect(isBlank(t, 9, 0), "\(dump(t))")
        #expect(row(t, 0) == "x中中中中", "\(row(t, 0).debugDescription)")
        #expect(row(t, 1) == "中中OPQRST", "\(row(t, 1).debugDescription)")
    }

    /// Widening joins the rows back without the old letter between them (reflow leaves
    /// the cursor's own lines alone, so the cursor moves on first).
    @Test func wideningRejoinsWithoutStaleCell() {
        let t = makeTerminal()
        t.feed(text: "ABCDEFGHIJ\r123456789中文\r\n")
        t.resize(cols: 20, rows: 4)
        #expect(row(t, 0) == "123456789中文", "\(row(t, 0).debugDescription) / \(row(t, 1).debugDescription)")
    }

    /// A wide glyph whose tail sits in the last column loses its head when the cursor
    /// is put on that tail and a wide glyph wraps from there.
    @Test func wideGlyphUnderTheCursorIsNotLeftHalf() {
        let t = makeTerminal()
        t.feed(text: "\u{1b}[1;9H字\u{1b}[1;10H中")
        #expect(isBlank(t, 8, 0), "\(dump(t))")
        #expect(cell(t, 8, 0).width == 1)
        #expect(isBlank(t, 9, 0), "\(dump(t))")
        #expect(row(t, 1) == "中", "\(row(t, 1).debugDescription)")
    }

    /// With left/right margins, only the cells up to the right margin are blanked.
    @Test func rightMarginBoundsTheBlank() {
        let t = makeTerminal()
        t.feed(text: "ABCDEFGHIJ\r\n")
        t.feed(text: "\u{1b}[?69h\u{1b}[1;5s\u{1b}[1;1H1234中")
        #expect(isBlank(t, 4, 0), "\(dump(t))")
        #expect(row(t, 0) == "1234 FGHIJ", "\(row(t, 0).debugDescription)")
        #expect(cell(t, 0, 1).getCharacter() == "中")
    }

    /// Without autowrap (DECAWM off) nothing changes: the glyph is dropped, the edge is kept.
    @Test func noAutowrapLeavesTheEdgeAlone() {
        let t = makeTerminal()
        t.feed(text: "ABCDEFGHIJ\r\u{1b}[?7l123456789中")
        #expect(row(t, 0) == "123456789J", "\(row(t, 0).debugDescription)")
        #expect(row(t, 1) == "", "\(row(t, 1).debugDescription)")
    }
}
