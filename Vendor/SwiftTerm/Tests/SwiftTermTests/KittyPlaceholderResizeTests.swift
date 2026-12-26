//
//  KittyPlaceholderResizeTests.swift
//
//  Mochi patch (kitty-placeholder-resize): reflow never re-wraps or joins rows
//  of Kitty placeholder cells (a split row restarts its columns and draws
//  duplicate slices); they are cut at the right edge instead. Direct
//  placements follow their line through a resize. A full-screen erase (ED 2)
//  keeps virtual placements, as Ghostty and kitty do.
//
#if os(macOS)
import Foundation
import Testing

@testable import SwiftTerm

final class KittyPlaceholderResizeTests {
    func placeholderRow(_ row: Int, cols: Int) -> String {
        let base = "\u{10EEEE}"
        let mark = String(UnicodeScalar(KittyPlaceholder.diacritics[row])!)
        let first = base + mark + String(UnicodeScalar(KittyPlaceholder.diacritics[0])!)
        return "\u{1b}[38;2;0;0;7m" + first + String(repeating: base + mark, count: cols - 1) + "\u{1b}[39m"
    }

    func lineIndex(_ t: Terminal, containing text: String) -> Int? {
        (0..<t.buffer.lines.count).first { index in
            let line = t.buffer.lines[index]
            let chars = (0..<line.count).map { t.getCharacter(for: line[$0]) }
            return String(chars).contains(text)
        }
    }

    @Test func narrowingCutsPlaceholderRowsInsteadOfWrapping() {
        let (t, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10, scrollback: 100)
        t.feed(text: "top\r\n")
        for row in 0..<3 { t.feed(text: placeholderRow(row, cols: 16) + "\r\n") }
        t.feed(text: "below\r\n")
        let before = lineIndex(t, containing: "below")
        t.resize(cols: 10, rows: 10)
        #expect(lineIndex(t, containing: "below") == before)
        for line in 1...3 {
            #expect(!t.buffer.lines[line].isWrapped)
            #expect(t.buffer.lines[line].packedView(at: 0).code == 0x10EEEE)
            #expect(t.buffer.lines[line].packedView(at: 9).code == 0x10EEEE)
        }
        // Text still reflows as before.
        t.feed(text: String(repeating: "x", count: 15) + "\r\n")
        #expect(lineIndex(t, containing: "below") == before)
    }

    @Test func wideningNeverJoinsPlaceholderRows() {
        let (t, _) = TerminalTestHarness.makeTerminal(cols: 10, rows: 10, scrollback: 100)
        // Ten cells with autowrap: the second row continues the first as a wrapped line.
        t.feed(text: placeholderRow(0, cols: 10) + placeholderRow(1, cols: 10) + "\r\nbelow\r\n")
        #expect(t.buffer.lines[1].isWrapped)
        let before = lineIndex(t, containing: "below")
        t.resize(cols: 30, rows: 10)
        #expect(lineIndex(t, containing: "below") == before)
        #expect(t.buffer.lines[1].packedView(at: 0).code == 0x10EEEE)
    }

    @Test func eraseDisplayKeepsVirtualPlacements() {
        let (t, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10, scrollback: 100)
        let pixel = Data([255, 0, 0, 255]).base64EncodedString()
        t.feed(text: "\u{1b}_Ga=T,U=1,q=2,f=32,s=1,v=1,i=5,c=4,r=2;\(pixel)\u{1b}\\")   // virtual
        t.feed(text: "\u{1b}_Ga=T,q=2,f=32,s=1,v=1,i=6;\(pixel)\u{1b}\\")              // on screen
        t.feed(text: "\u{1b}[2J")
        #expect(t.kittyGraphicsState.imagesById[5] != nil)
        #expect(t.kittyGraphicsState.placementsByKey.values.contains { $0.imageId == 5 && $0.isVirtual })
        #expect(t.kittyGraphicsState.imagesById[6] == nil)
    }

    @Test func directPlacementFollowsItsLine() {
        let (t, _) = TerminalTestHarness.makeTerminal(cols: 20, rows: 10, scrollback: 100)
        t.feed(text: String(repeating: "w", count: 18) + "\r\nanchor\r\n")
        guard let anchor = lineIndex(t, containing: "anchor") else { Issue.record("no anchor"); return }
        t.registerKittyPlacement(imageId: 1, placementId: 1, parentImageId: nil, parentPlacementId: nil,
                                 parentOffsetH: 0, parentOffsetV: 0, pixelOffsetX: 0, pixelOffsetY: 0,
                                 col: 0, row: anchor, cols: 2, rows: 1, zIndex: 0, isVirtual: false)
        t.resize(cols: 6, rows: 10)   // the 18-column line becomes three lines
        let moved = lineIndex(t, containing: "anchor")
        #expect(moved == anchor + 2)
        #expect(t.kittyGraphicsState.placementsByKey[KittyPlacementKey(imageId: 1, placementId: 1)]?.row == moved)
    }
}
#endif
