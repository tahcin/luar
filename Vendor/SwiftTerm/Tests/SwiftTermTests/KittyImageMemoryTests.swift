//
//  KittyImageMemoryTests.swift
//
//  Mochi patch (kitty-image-memory): with
//  `KittyGraphicsConfiguration.imageMemory` set, images are decoded no larger
//  than their placement, off-screen pixels are released (before any image is
//  deleted) and decoded again from an unchanged source, and a changed source
//  draws a placeholder instead of the wrong picture.
//
#if os(macOS)
import Foundation
import CoreGraphics
import ImageIO
import Testing

@testable import SwiftTerm

final class KittyImageMemoryTests {
    /// The terminal holds its delegate weakly; keep it for the cell size.
    private var delegates: [TerminalTestDelegate] = []

    private func makeTerminal(limit: UInt32 = 10_000_000) -> (Terminal, TerminalTestDelegate) {
        let graphics = KittyGraphicsConfiguration(
            storageLimitBytesPerScreen: limit,
            localMediaPolicy: .regularFiles,
            regularFileImageLimitBytes: 20 * 1024 * 1024,
            imageMemory: KittyImageMemoryPolicy(offscreenGraceSeconds: 0, encodedSourceLimitBytes: 1_000_000))
        let harness = TerminalTestHarness.makeTerminal(cols: 40, rows: 10, scrollback: 200, kittyGraphics: graphics)
        harness.delegate.cellSizeInPixelsValue = (10, 20)
        delegates.append(harness.delegate)
        return (harness.terminal, harness.delegate)
    }

    private func png(width: Int, height: Int, red: UInt8 = 200) -> Data {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) { pixels[i] = red; pixels[i + 1] = 10; pixels[i + 2] = 10 }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private func tempFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kitty-memory-\(UUID().uuidString).png")
        try data.write(to: url)
        return url
    }

    /// What a host does when the view is hidden: off-screen pixels go now.
    @discardableResult
    private func releaseOffscreen(_ t: Terminal) -> Int {
        t.terminalLock.withLock { t.kittyGraphicsReleaseImageMemory(keepVisible: true) }
    }

    private func waitFor(_ t: Terminal, _ condition: (KittyGraphicsMemoryStats) -> Bool) async -> Bool {
        for _ in 0..<200 {
            if t.terminalLock.withLock({ condition(t.kittyGraphicsMemoryStats()) }) { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    @Test func decodesNoLargerThanThePlacement() throws {
        let (t, _) = makeTerminal()
        let file = try tempFile(png(width: 400, height: 200))
        defer { try? FileManager.default.removeItem(at: file) }
        // 10 x 5 cells of 10 x 20 px: a 100 x 100 box, so 100 x 50 pixels.
        t.feed(text: "\u{1b}_Ga=T,U=1,q=2,f=100,t=f,i=1,c=10,r=5;\(Data(file.path.utf8).base64EncodedString())\u{1b}\\")
        let image = try #require(t.kittyGraphicsState.imagesById[1])
        guard case .rgba(_, let width, let height) = image.payload else { return }
        #expect(width == 100 && height == 50)
        #expect(image.logicalWidth == 400 && image.logicalHeight == 200)
        // On screen through one placeholder cell (image 1 in the foreground colour): drawn from
        // the downscaled pixels.
        t.feed(text: "\u{1b}[38;2;0;0;1m\u{10EEEE}\u{0305}\u{0305}\u{1b}[39m")
        let snapshot = t.kittyGraphicsRenderSnapshot()
        #expect(snapshot.imagesById[1]?.width == 100)
    }

    @Test func releasesOffscreenPixelsAndDecodesThemAgain() async throws {
        let (t, _) = makeTerminal()
        let file = try tempFile(png(width: 40, height: 40))
        defer { try? FileManager.default.removeItem(at: file) }
        t.feed(text: "\u{1b}_Ga=t,q=2,f=100,t=f,i=7;\(Data(file.path.utf8).base64EncodedString())\u{1b}\\")
        // Never shown: released, but the image is kept.
        releaseOffscreen(t)
        var stats = t.terminalLock.withLock { t.kittyGraphicsMemoryStats() }
        #expect(stats.images == 1 && stats.releasedImages == 1 && stats.residentBytes == 0)
        // A placement on screen brings it back, decoded in the background.
        t.feed(text: "\u{1b}_Ga=p,q=2,i=7,c=4,r=2\u{1b}\\")
        _ = t.terminalLock.withLock { t.kittyGraphicsRenderSnapshot() }
        let decoded = await waitFor(t) { $0.residentImages == 1 }
        #expect(decoded)
        stats = t.terminalLock.withLock { t.kittyGraphicsMemoryStats() }
        #expect(stats.residentBytes == 40 * 40 * 4)
    }

    @Test func releasesAfterTheGracePeriodWithoutAFrame() async throws {
        let (t, _) = makeTerminal()   // grace 0: the release timer fires about 1.5 s later
        let file = try tempFile(png(width: 40, height: 40))
        defer { try? FileManager.default.removeItem(at: file) }
        t.feed(text: "\u{1b}_Ga=t,q=2,f=100,t=f,i=12;\(Data(file.path.utf8).base64EncodedString())\u{1b}\\")
        var released = false
        for _ in 0..<40 where !released {
            try? await Task.sleep(nanoseconds: 100_000_000)
            released = t.terminalLock.withLock { t.kittyGraphicsMemoryStats().releasedImages == 1 }
        }
        #expect(released)
    }

    @Test func changedFileDrawsPlaceholder() async throws {
        let (t, _) = makeTerminal()
        let file = try tempFile(png(width: 40, height: 40))
        defer { try? FileManager.default.removeItem(at: file) }
        t.feed(text: "\u{1b}_Ga=t,q=2,f=100,t=f,i=8;\(Data(file.path.utf8).base64EncodedString())\u{1b}\\")
        releaseOffscreen(t)
        try png(width: 40, height: 40, red: 20).write(to: file)
        t.feed(text: "\u{1b}_Ga=p,q=2,i=8,c=4,r=2\u{1b}\\")
        _ = t.terminalLock.withLock { t.kittyGraphicsRenderSnapshot() }
        let failed = await waitFor(t) { $0.unavailableImages == 1 }
        #expect(failed)
        let snapshot = t.terminalLock.withLock { t.kittyGraphicsRenderSnapshot() }
        let placeholder = try #require(snapshot.imagesById[8])
        #expect(placeholder.width <= 64 && placeholder.rgba[0] == 128)
    }

    @Test func directPNGKeepsItsBytesWithinTheBudget() throws {
        let (t, _) = makeTerminal()
        let data = png(width: 20, height: 20)
        t.feed(text: "\u{1b}_Ga=t,q=2,f=100,i=9;\(data.base64EncodedString())\u{1b}\\")
        let stats = t.terminalLock.withLock { t.kittyGraphicsMemoryStats() }
        #expect(stats.encodedSourceBytes == data.count)
        let raw = Data(repeating: 9, count: 4 * 4 * 4)
        t.feed(text: "\u{1b}_Ga=t,q=2,f=32,s=4,v=4,i=10;\(raw.base64EncodedString())\u{1b}\\")
        releaseOffscreen(t)
        // Raw pixels have no source: kept, never released.
        #expect(t.kittyGraphicsState.imagesById[10]?.resident == true)
        #expect(t.kittyGraphicsState.imagesById[9]?.resident == false)
    }

    @Test func overTheCapReleasesBeforeDeleting() throws {
        let (t, _) = makeTerminal(limit: 40 * 40 * 4 * 2)
        var files: [URL] = []
        defer { for f in files { try? FileManager.default.removeItem(at: f) } }
        for id in 1...4 {
            let file = try tempFile(png(width: 40, height: 40))
            files.append(file)
            t.feed(text: "\u{1b}_Ga=t,q=2,f=100,t=f,i=\(id);\(Data(file.path.utf8).base64EncodedString())\u{1b}\\")
        }
        let stats = t.terminalLock.withLock { t.kittyGraphicsMemoryStats() }
        #expect(stats.images == 4)
        #expect(stats.residentBytes <= 40 * 40 * 4 * 2)
    }

    @Test func editingAReleasedImageRestoresFullPixels() throws {
        let (t, _) = makeTerminal()
        let file = try tempFile(png(width: 40, height: 40))
        defer { try? FileManager.default.removeItem(at: file) }
        t.feed(text: "\u{1b}_Ga=t,q=2,f=100,t=f,i=11;\(Data(file.path.utf8).base64EncodedString())\u{1b}\\")
        releaseOffscreen(t)
        #expect(t.kittyGraphicsState.imagesById[11]?.resident == false)
        // An animation frame edit needs the pixels: decoded again at once, then kept.
        let frame = Data(repeating: 255, count: 2 * 2 * 4)
        t.feed(text: "\u{1b}_Ga=f,q=2,i=11,f=32,s=2,v=2;\(frame.base64EncodedString())\u{1b}\\")
        let image = try #require(t.kittyGraphicsState.imagesById[11])
        #expect(image.resident && !image.source.isReloadable)
        #expect(image.animation?.frames.count == 2)
    }
}
#endif
