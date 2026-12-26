//
//  KittyRenderSpeedTests.swift
//
//  Mochi patch (kitty-render-speed): the faster texture upload gives the same
//  bytes as the straightforward per-pixel version, and one quad for a run of
//  placeholder cells covers exactly what the per-cell quads covered, with the
//  same texture coordinates.
//
#if os(macOS)
import Foundation
import CoreGraphics
import Testing

@testable import SwiftTerm

final class KittyRenderSpeedTests {
    /// The upstream per-pixel premultiply and flip, kept as the reference.
    private func reference(_ bytes: [UInt8], width: Int, height: Int, flip: Bool) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: bytes.count)
        let rowBytes = width * 4
        var index = 0
        while index + 3 < bytes.count {
            let row = index / rowBytes, column = index % rowBytes
            let destination = flip ? (height - 1 - row) * rowBytes + column : index
            let alpha = Int(bytes[index + 3])
            result[destination] = UInt8((Int(bytes[index]) * alpha + 127) / 255)
            result[destination + 1] = UInt8((Int(bytes[index + 1]) * alpha + 127) / 255)
            result[destination + 2] = UInt8((Int(bytes[index + 2]) * alpha + 127) / 255)
            result[destination + 3] = bytes[index + 3]
            index += 4
        }
        return result
    }

    @Test func premultiplyMatchesReference() {
        var generator = SystemRandomNumberGenerator()
        for (width, height) in [(1, 1), (3, 2), (17, 9), (64, 33)] {
            let bytes = (0..<(width * height * 4)).map { i -> UInt8 in
                i % 4 == 3 ? [0, 1, 128, 254, 255, 255][Int.random(in: 0..<6, using: &generator)] : UInt8.random(in: 0...255, using: &generator)
            }
            for flip in [false, true] {
                let fast = MetalTerminalRenderer.kittyPremultipliedRGBA(bytes, width: width, height: height, flipVertically: flip)
                // Upstream flips only images taller than one row.
                let expected = reference(bytes, width: width, height: height, flip: flip && height > 1)
                #expect(fast == expected)
            }
        }
    }

    @Test func runQuadEqualsCellQuads() throws {
        // A 10 x 4 cell placement of a 100 x 37 source in a 300 x 150 texture,
        // 8 x 16 point cells at 2x; a run of cells 3...8 of one picture row.
        let source = KittyGraphicsPixelRect(x: 20, y: 5, width: 100, height: 37)
        let placement = CGRect(x: 0, y: 0, width: 80, height: 64)
        let row = CGRect(x: 0, y: 16, width: 8, height: 16)
        func geometry(_ firstCol: Int, _ count: Int) -> (visibleRect: CGRect, uvRect: CGRect)? {
            let cells = CGRect(x: CGFloat(firstCol) * 8, y: row.minY, width: CGFloat(count) * 8, height: row.height)
            return MetalTerminalRenderer.kittyVirtualImageGeometry(
                source: source, textureWidth: 300, textureHeight: 150,
                placementRect: placement, cellRect: cells, scale: 2).map { ($0.visibleRect, $0.uvRect) }
        }
        let run = try #require(geometry(3, 6))
        let first = try #require(geometry(3, 1)), last = try #require(geometry(8, 1))
        #expect(abs(run.visibleRect.minX - first.visibleRect.minX) < 1e-9)
        #expect(abs(run.visibleRect.maxX - last.visibleRect.maxX) < 1e-9)
        #expect(abs(run.uvRect.minX - first.uvRect.minX) < 1e-9)
        #expect(abs(run.uvRect.maxX - last.uvRect.maxX) < 1e-9)
        #expect(abs(run.uvRect.minY - first.uvRect.minY) < 1e-9 && abs(run.uvRect.height - first.uvRect.height) < 1e-9)
    }
}
#endif
