//
//  MetalSharedRendererTests.swift
//  SwiftTermTests
//
//  Mochi patch (metal-shared-renderer): rows taken from the content cache and glyphs taken from the shared atlas
//  must give the pixels a renderer that builds everything itself gives.
//

import Foundation
import Testing
@testable import SwiftTerm

#if os(macOS) && canImport(MetalKit)
import AppKit
import Metal

@Suite("MetalSharedRenderer", .enabled(if: MTLCreateSystemDefaultDevice() != nil))
@MainActor
struct MetalSharedRendererTests {
    private static let size = CGSize(width: 480, height: 240)

    @MainActor
    private final class Pane {
        let target = TerminalMetalLayerView(frame: CGRect(origin: .zero, size: MetalSharedRendererTests.size))
        let renderer: MetalTerminalRenderer

        init?() {
            target.renderDevice = MTLCreateSystemDefaultDevice()
            target.metalLayer.framebufferOnly = false   // read back
            target.renderContentsScale = 1
            // The whole view, at the scale it draws in.
            let scale = NSScreen.main?.backingScaleFactor ?? 1, size = MetalSharedRendererTests.size
            target.renderDrawableSize = CGSize(width: size.width * scale, height: size.height * scale)
            guard let renderer = try? MetalTerminalRenderer(target: target) else { return nil }
            self.renderer = renderer
            renderer.waitForCompletionAfterCommit = true
            renderer.capturesRenderedTexture = true
        }

        func pixels(of view: TerminalView) -> [UInt8]? {
            guard view.renderSnapshotForMetal(renderer: renderer, target: target),
                  let texture = renderer.lastRenderedTexture else { return nil }
            let stride = texture.width * 4
            var bytes = [UInt8](repeating: 0, count: stride * texture.height)
            bytes.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: stride,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
            return bytes
        }
    }

    private func makeView() -> TerminalView {
        let view = TerminalView(frame: CGRect(origin: .zero, size: Self.size))
        for i in 0..<40 {
            view.feed(text: "\u{1b}[3\(i % 8)mline \(i)\u{1b}[0m \u{1b}[4munder\u{1b}[0m \u{1b}[7minverse\u{1b}[0m ─│┌ █▀ é 中文 gjpqy\r\n")
        }
        return view
    }

    /// Draws `view` after each step with one renderer, and compares with a new renderer every time.
    private func check(_ view: TerminalView, _ steps: [String]) throws {
        let kept = try #require(Pane())
        _ = kept.pixels(of: view)
        for step in steps {
            view.feed(text: step)
            let a = try #require(kept.pixels(of: view))
            let new = try #require(Pane())
            let b = try #require(new.pixels(of: view))
            #expect(a == b, "after \(step.debugDescription)")
        }
    }

    @Test func scrollingMovesRowsExactly() throws {
        try check(makeView(), ["one more\r\n", "and another gjpqy\r\n", "\r\n\r\n\r\n"])
    }

    @Test func rewritingTheScreenKeepsIt() throws {
        try check(makeView(), ["\u{1b}[H\u{1b}[2Jline A gjpqy\r\nline B\r\n", "\u{1b}[H\u{1b}[2Jline B\r\nline A gjpqy\r\n",
                               "\u{1b}[2;1H\u{1b}[31mline A\u{1b}[0m"])
    }

    /// Glyphs of a second terminal that make the shared atlas grow don't spoil the first one's rows.
    @Test func growingTheSharedAtlasKeepsOtherTerminals() throws {
        let first = makeView(), second = TerminalView(frame: CGRect(origin: .zero, size: Self.size))
        let a = try #require(Pane()), b = try #require(Pane())
        let before = try #require(a.pixels(of: first))
        for block in 0..<40 {
            let text = (0..<200).compactMap { UnicodeScalar(0x4E00 + block * 200 + $0) }.map(String.init).joined()
            second.feed(text: "\u{1b}[H\u{1b}[2J" + text)
            _ = b.pixels(of: second)
        }
        #expect(try #require(a.pixels(of: first)) == before)
    }

    @Test func renderersShareOneStore() throws {
        let view = makeView()
        let a = try #require(Pane()), b = try #require(Pane())
        _ = a.pixels(of: view)
        let count = SharedGlyphStore.count
        _ = b.pixels(of: view)
        #expect(SharedGlyphStore.count == count)
    }

    @Test func shaperCacheKeepsWhatIsUsed() {
        let cache = ShaperCache(maxEntries: 8)
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) as CTFont
        for i in 0..<50 {
            _ = cache.shape(text: "kept", font: font)
            _ = cache.shape(text: "text \(i)", font: font)
            #expect(cache.count <= 9)
        }
    }

    @Test func contentKeysDifferByCellAndOption() {
        let arena = CellArena()
        let a = PackedCell(rawValue: 1 << 2), b = PackedCell(rawValue: 2 << 2)
        let key = RowContentKey(arena: arena, cells: [a, b], options: 0)
        #expect(key == RowContentKey(arena: arena, cells: [a, b], options: 0))
        #expect(key != RowContentKey(arena: arena, cells: [b, a], options: 0))
        #expect(key != RowContentKey(arena: arena, cells: [a, b], options: 1))
        #expect(key != RowContentKey(arena: CellArena(), cells: [a, b], options: 0))
    }
}
#endif
