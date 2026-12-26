//
//  MetalSurfaceDiagnostics.swift
//  SwiftTerm
//
//  Compares the two Metal surfaces by rendering the same content through both.
//
//  This exists because the equivalent unit test cannot run: the renderer loads
//  its shaders from the SwiftTerm resource bundle, which is not present next to
//  the SwiftPM test binary. Inside a host app the bundle is there, so the check
//  runs for real.
//
//  It is the regression net for WO-F3 (replacing MTKView with a CAMetalLayer we
//  drive ourselves). Same renderer, same shaders, same snapshot — only the
//  surface differs, so the pixels must match exactly.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) && canImport(MetalKit)
import Foundation
import AppKit
import Metal
import MetalKit
import QuartzCore

extension TerminalView {
    /// Result of comparing the `MTKView` and `CAMetalLayer` render surfaces.
    public struct MetalSurfaceComparison {
        /// Pixels whose RGB differs between the two surfaces. Zero is the
        /// expected result.
        public let differingPixels: Int
        public let totalPixels: Int
        /// Pixels that differ from the top-left pixel. A comparison of two
        /// blank surfaces would report a perfect match, so this guards against
        /// the check silently passing on nothing.
        public let nonUniformPixels: Int
        /// Set when the comparison could not run; both counts are zero then.
        public let unavailableReason: String?
        /// Mochi patch (metal-shared-renderer): rows built from their text for each frame of the kept renderer.
        public var rowsBuilt: [Int] = []

        /// True only when the surfaces agree *and* they actually drew
        /// something.
        public var matches: Bool {
            unavailableReason == nil && differingPixels == 0 && nonUniformPixels > 0
        }
    }

    /// Renders deterministic content through both Metal surfaces and compares
    /// the results.
    ///
    /// Uses a terminal view it creates and sizes to match the surfaces, rather
    /// than a live one: the renderer positions rows from
    /// `SnapshotRenderContext.viewBounds`, so a view whose bounds differ from
    /// the drawable puts every row outside it and both surfaces come back
    /// blank — which compares equal and proves nothing.
    ///
    /// Diagnostic only — it builds throwaway renderers and blocks on the GPU,
    /// so it must not be called on a frame path.
    public static func compareMetalSurfaces(width: Int = 320, height: Int = 120) -> MetalSurfaceComparison {
        func unavailable(_ reason: String) -> MetalSurfaceComparison {
            MetalSurfaceComparison(differingPixels: 0, totalPixels: 0,
                                   nonUniformPixels: 0, unavailableReason: reason)
        }

        guard let device = MTLCreateSystemDefaultDevice() else {
            return unavailable("no Metal device")
        }
        let size = CGSize(width: CGFloat(width), height: CGFloat(height))
        let frame = CGRect(origin: .zero, size: size)

        let mtkView = MTKView(frame: frame, device: device)
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.framebufferOnly = false        // needed to read the texture back
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true

        let layerView = TerminalMetalLayerView(frame: frame)
        layerView.renderDevice = device
        layerView.metalLayer.framebufferOnly = false

        // Sized to the surfaces so rows land inside the drawable, and fed
        // content with several colors so a blank render cannot pass.
        let source = TerminalView(frame: frame)
        source.feed(text: "SwiftTerm surface parity check\r\n"
                    + "\u{1b}[31mred\u{1b}[32m green\u{1b}[34m blue\u{1b}[0m plain\r\n"
                    + "\u{1b}[1mbold\u{1b}[0m \u{1b}[4munderline\u{1b}[0m 0123456789\r\n")

        guard let fromMTK = renderPixels(source: source, target: mtkView, size: size),
              let fromLayer = renderPixels(source: source, target: layerView, size: size) else {
            return unavailable("no drawable or renderer available")
        }
        guard fromMTK.count == fromLayer.count else {
            return unavailable("surfaces produced different buffer sizes")
        }

        var differing = 0
        var nonUniform = 0
        let firstR = fromMTK[0], firstG = fromMTK[1], firstB = fromMTK[2]
        for index in stride(from: 0, to: fromMTK.count, by: 4) where
            fromMTK[index] != firstR || fromMTK[index + 1] != firstG ||
            fromMTK[index + 2] != firstB {
            nonUniform += 1
        }
        for index in stride(from: 0, to: fromMTK.count, by: 4) where
            fromMTK[index] != fromLayer[index] ||
            fromMTK[index + 1] != fromLayer[index + 1] ||
            fromMTK[index + 2] != fromLayer[index + 2] {
            differing += 1
        }
        return MetalSurfaceComparison(differingPixels: differing,
                                      totalPixels: fromMTK.count / 4,
                                      nonUniformPixels: nonUniform,
                                      unavailableReason: nil)
    }

    /// Mochi patch (metal-shared-renderer): draws a terminal that scrolls, rewrites its screen and shares its
    /// glyph atlas with another one with a renderer kept throughout, and with a new one each time. The pixels must
    /// be the same. Counts add up over all steps; `saveLast` gets the last frame of the kept one as a PNG.
    public static func compareReusedMetalRows(width: Int = 640, height: Int = 320, saveLast path: String? = nil) -> MetalSurfaceComparison {
        guard let device = MTLCreateSystemDefaultDevice() else {
            return MetalSurfaceComparison(differingPixels: 0, totalPixels: 0, nonUniformPixels: 0, unavailableReason: "no Metal device")
        }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        func surface() -> TerminalMetalLayerView {
            let v = TerminalMetalLayerView(frame: frame)
            v.renderDevice = device
            v.metalLayer.framebufferOnly = false
            return v
        }
        let source = TerminalView(frame: frame), other = TerminalView(frame: frame)
        for i in 0..<40 {
            source.feed(text: "\u{1b}[3\(i % 8)mline \(i)\u{1b}[0m \u{1b}[4munder\u{1b}[0m \u{1b}[7minverse\u{1b}[0m ─│┌ █▀ é 中文 🙂 gjpqy\r\n")
        }
        // The whole screen, at the scale the view draws in.
        let scale = Int(source.metalRenderingScaleFactor().rounded()), size = CGSize(width: width * scale, height: height * scale)
        let kept = surface(), theirs = surface()
        guard let renderer = try? MetalTerminalRenderer(target: kept), let second = try? MetalTerminalRenderer(target: theirs) else {
            return MetalSurfaceComparison(differingPixels: 0, totalPixels: 0, nonUniformPixels: 0, unavailableReason: "no renderer")
        }
        let steps = ["", "one more\r\n", "and another gjpqy\r\n", "\r\n\r\n\r\n", "\u{1b}[5;1H\u{1b}[31mchanged\u{1b}[0m",
                     "\u{1b}[H\u{1b}[2JA gjpqy ─── 中文\r\nB\r\n", "\u{1b}[H\u{1b}[2JB\r\nA gjpqy ─── 中文\r\n", "C\r\n"]
        var differing = 0, total = 0, nonUniform = 0, built: [Int] = []
        for (n, step) in steps.enumerated() {
            let before = renderer.rowsBuilt
            source.feed(text: step)
            // Someone else's glyphs, enough to make the shared atlas grow on the way.
            let glyphs = (0..<600).compactMap { UnicodeScalar(0x4E00 + n * 600 + $0) }.map(String.init).joined()
            other.feed(text: "\u{1b}[H\u{1b}[2J" + glyphs)
            _ = renderPixels(source: other, target: theirs, size: size, renderer: second)
            guard let a = renderPixels(source: source, target: kept, size: size, renderer: renderer),
                  let b = renderPixels(source: source, target: surface(), size: size), a.count == b.count else {
                return MetalSurfaceComparison(differingPixels: 0, totalPixels: 0, nonUniformPixels: 0, unavailableReason: "no drawable")
            }
            built.append(renderer.rowsBuilt - before)
            total += a.count / 4
            for i in stride(from: 0, to: a.count, by: 4) {
                if a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] { differing += 1 }
                if a[i] != a[0] || a[i + 1] != a[1] || a[i + 2] != a[2] { nonUniform += 1 }
            }
            if n == 4, let path { savePNG(a, width: width * scale, height: height * scale, to: path) }
        }
        return MetalSurfaceComparison(differingPixels: differing, totalPixels: total, nonUniformPixels: nonUniform, unavailableReason: nil, rowsBuilt: built)
    }

    /// Mochi patch (metal-shared-renderer): two terminals take turns in a window that is off every screen, handing
    /// one surface back and forth. What went wrong, or nothing.
    public static func checkMetalSurfaceHandover() -> [String] {
        var wrong: [String] = []
        func expect(_ ok: Bool, _ what: String) { if !ok { wrong.append(what) } }
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 640, height: 320), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        guard let root = window.contentView else { return ["no content view"] }
        let views = (0..<3).map { i -> TerminalView in
            let v = TerminalView(frame: root.bounds)
            v.feed(text: "terminal \(i)\r\n")
            return v
        }
        var surface: ObjectIdentifier?
        for (turn, i) in [0, 1, 2, 0, 1, 0].enumerated() {
            let v = views[i]
            root.addSubview(v)
            do { try v.setUseMetal(true) } catch { return ["Metal unavailable: \(error)"] }
            expect(v.metalView != nil && !v.isMetalSurfaceParked, "turn \(turn): no surface")
            expect(v.metalView?.frame == v.bounds, "turn \(turn): the surface has another size")
            let before = v.diagnostics.renders
            v.drawMetalFrameNow()
            expect(v.diagnostics.renders > before, "turn \(turn): nothing drawn")
            let now = v.metalView.map { ObjectIdentifier($0) }
            if turn > 0 { expect(now == surface, "turn \(turn): a new surface, not the one handed over") }
            surface = now
            v.removeFromSuperview()
            v.parkMetalSurface()
            expect(v.isMetalSurfaceParked && v.isUsingMetalRenderer, "turn \(turn): not parked")
            v.feed(text: "more\r\n")
            v.prepareMetalRowsWhileHidden()
        }
        // Freed in between: the next one makes its own.
        releaseParkedMetalSurface()
        root.addSubview(views[2])
        expect(views[2].metalView != nil, "no surface after the parked one was freed")
        // Two at once, as in a split.
        root.addSubview(views[1])
        expect(views[1].metalView != nil && views[1].metalView !== views[2].metalView, "two shown terminals share a surface")
        for v in views { v.removeFromSuperview(); try? v.setUseMetal(false); expect(!v.isUsingMetalRenderer, "Metal stayed on") }
        releaseParkedMetalSurface()
        window.close()
        return wrong
    }

    private static func savePNG(_ bgra: [UInt8], width: Int, height: Int, to path: String) {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
              let out = rep.bitmapData else { return }
        for i in stride(from: 0, to: min(bgra.count, width * height * 4), by: 4) {
            out[i] = bgra[i + 2]; out[i + 1] = bgra[i + 1]; out[i + 2] = bgra[i]; out[i + 3] = 255
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func renderPixels(source: TerminalView,
                                     target: any MetalRenderTarget,
                                     size: CGSize,
                                     renderer kept: MetalTerminalRenderer? = nil) -> [UInt8]? {
        target.renderContentsScale = 1
        target.renderDrawableSize = size
        guard let renderer = kept ?? (try? MetalTerminalRenderer(target: target)) else {
            return nil
        }
        renderer.waitForCompletionAfterCommit = true
        renderer.capturesRenderedTexture = true
        guard source.renderSnapshotForMetal(renderer: renderer,
                                            target: target) else { return nil }

        // The texture the renderer actually drew into. Asking the surface for
        // another drawable would return a different, unrendered one.
        guard let texture = renderer.lastRenderedTexture else { return nil }
        guard texture.width > 0, texture.height > 0 else { return nil }
        let bytesPerRow = texture.width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(base,
                             bytesPerRow: bytesPerRow,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height),
                             mipmapLevel: 0)
        }
        return bytes
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
