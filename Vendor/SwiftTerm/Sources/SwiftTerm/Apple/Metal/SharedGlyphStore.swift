//
//  SharedGlyphStore.swift
//  SwiftTerm
//
//  Mochi patch (metal-shared-renderer): what every terminal's Metal renderer can
//  share instead of holding its own.
//

#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import CoreGraphics
import CoreText
import Foundation
import Metal

/// Command queue, pipelines and sampler: the same for every renderer of a device
/// and pixel format. Held weakly, so they go with the last renderer.
final class SharedMetalPipelines: @unchecked Sendable {
    let commandQueue: MTLCommandQueue
    let text: MTLRenderPipelineState
    let textGray: MTLRenderPipelineState
    let color: MTLRenderPipelineState
    let cellText: MTLRenderPipelineState
    let cellTextGray: MTLRenderPipelineState
    let cellColor: MTLRenderPipelineState
    let sampler: MTLSamplerState

    init(commandQueue: MTLCommandQueue, text: MTLRenderPipelineState, textGray: MTLRenderPipelineState,
         color: MTLRenderPipelineState, cellText: MTLRenderPipelineState, cellTextGray: MTLRenderPipelineState,
         cellColor: MTLRenderPipelineState, sampler: MTLSamplerState) {
        self.commandQueue = commandQueue
        self.text = text
        self.textGray = textGray
        self.color = color
        self.cellText = cellText
        self.cellTextGray = cellTextGray
        self.cellColor = cellColor
        self.sampler = sampler
    }

    private struct Key: Hashable { let device: UInt64; let format: UInt }
    private struct Entry { weak var value: SharedMetalPipelines? }
    private static let live = Locked<[Key: Entry]>([:])

    static func shared(device: MTLDevice, pixelFormat: MTLPixelFormat,
                       make: () throws -> SharedMetalPipelines) throws -> SharedMetalPipelines {
        try live.withLock { live in
            let key = Key(device: device.registryID, format: pixelFormat.rawValue)
            if let found = live[key]?.value { return found }
            let made = try make()
            live[key] = Entry(value: made)
            return made
        }
    }
}

/// The glyph atlases and everything that names a place in them, plus shaped
/// text: one per device, font smoothing and host fallback font, whatever the
/// number of terminals. Held weakly, so it goes with the last renderer.
///
/// `lock` guards all of it. A renderer holds it while it builds a frame's draw
/// data, and takes the atlas textures it will draw from before letting go:
/// regions in use are never written again and a full or outgrown atlas moves to
/// a new texture, so a frame on its way to the GPU keeps what it refers to.
final class SharedGlyphStore: @unchecked Sendable {
    struct Key: Hashable {
        let device: UInt64
        let fontSmoothing: Bool
        let fallbackIdentity: UInt64
    }

    let key: Key
    let lock = NSLock()
    let grayscaleAtlas: GlyphAtlas
    let colorAtlas: GlyphAtlas
    let bitmaps = GlyphBitmapResultCache()
    let fonts = RasterFontRegistry()
    var customGlyphs: [CustomGlyphKey: CustomGlyphEntry] = [:]
    let shaper = ShaperCache()
    /// Moves on when an atlas grew or started over: texture coordinates worked
    /// out before that are wrong now, in every renderer.
    var generation: UInt64 = 1

    private struct Entry { weak var value: SharedGlyphStore? }
    private static let live = Locked<[Key: Entry]>([:])

    private init?(key: Key, device: MTLDevice) {
        // Colour glyphs are mostly emoji: a quarter of the grey atlas's cells to start with.
        guard let gray = GlyphAtlas(device: device,
                                    maxSize: GlyphAtlas.recommendedMaxSize(device: device, format: .grayscale),
                                    format: .grayscale),
              let color = GlyphAtlas(device: device, size: 512,
                                     maxSize: GlyphAtlas.recommendedMaxSize(device: device, format: .bgra),
                                     format: .bgra) else { return nil }
        self.key = key
        grayscaleAtlas = gray
        colorAtlas = color
    }

    static func shared(device: MTLDevice, fontSmoothing: Bool, fallbackIdentity: UInt64) -> SharedGlyphStore? {
        let key = Key(device: device.registryID, fontSmoothing: fontSmoothing, fallbackIdentity: fallbackIdentity)
        return live.withLock { live in
            if let found = live[key]?.value { return found }
            guard let made = SharedGlyphStore(key: key, device: device) else { return nil }
            live = live.filter { $0.value.value != nil }
            live[key] = Entry(value: made)
            return made
        }
    }

    /// Stores alive now, for tests.
    static var count: Int { live.withLock { $0.values.filter { $0.value != nil }.count } }
}

struct ShaperGlyphRun {
    let font: CTFont
    let glyphs: [CGGlyph]
    let positions: [CGPoint]
    let stringIndices: [CFIndex]
}

struct ShaperRun {
    let glyphRuns: [ShaperGlyphRun]
    let glyphCount: Int
}

/// CoreText's glyphs for a run of text. Two halves: when the young one is full it
/// becomes the old one and the previous old one goes, so what is still in use
/// stays and nothing is ever shifted or searched to make room.
final class ShaperCache {
    private struct Key: Hashable {
        let fontName: String
        let fontSize: CGFloat
        let text: String
        /// Distinguishes host fallback fonts that share a PostScript name and
        /// size but are different fonts (for example after the host reloads
        /// its font and bumps the provider generation). 0 for ordinary runs.
        let fallbackTag: UInt64
    }

    private let half: Int
    private var young: [Key: ShaperRun] = [:]
    private var old: [Key: ShaperRun] = [:]

    init(maxEntries: Int = 2048) { half = max(1, maxEntries / 2) }

    var count: Int { young.count + old.count }

    func shape(text: String, font: CTFont, fallbackTag: UInt64 = 0) -> ShaperRun? {
        guard !text.isEmpty else {
            return nil
        }
        let key = Key(fontName: CTFontCopyPostScriptName(font) as String,
                      fontSize: CTFontGetSize(font),
                      text: text,
                      fallbackTag: fallbackTag)
        if let cached = young[key] {
            return cached
        }
        if let cached = old.removeValue(forKey: key) {
            insert(cached, for: key)
            return cached
        }

        // buildAttributedString supplies terminal cells in their final
        // screen order. Keep that order when CoreText shapes glyphs for
        // the Metal atlas; otherwise CoreText applies BiDi a second time.
        let writingDirectionKey = NSAttributedString.Key(kCTWritingDirectionAttributeName as String)
        let attributedString = NSAttributedString(string: text, attributes: [
            .font: font,
            writingDirectionKey: [NSNumber(value: 2)],
        ])
        let line = CTLineCreateWithAttributedString(attributedString)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else {
            return nil
        }

        var glyphRuns: [ShaperGlyphRun] = []
        var glyphCount = 0
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            if count == 0 {
                continue
            }
            let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
            let runFont: CTFont = {
                if let runFont = attributes[.font] as? TTFont {
                    return runFont as CTFont
                }
                return font
            }()
            let glyphs = [CGGlyph](unsafeUninitializedCapacity: count) { bufferPointer, countOut in
                CTRunGetGlyphs(run, CFRange(), bufferPointer.baseAddress!)
                countOut = count
            }
            var runPositions = [CGPoint](repeating: .zero, count: count)
            CTRunGetPositions(run, CFRange(), &runPositions)
            var runStringIndices = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRange(), &runStringIndices)
            glyphRuns.append(ShaperGlyphRun(font: runFont,
                                            glyphs: glyphs,
                                            positions: runPositions,
                                            stringIndices: runStringIndices))
            glyphCount += count
        }

        let result = ShaperRun(glyphRuns: glyphRuns, glyphCount: glyphCount)
        insert(result, for: key)
        return result
    }

    private func insert(_ run: ShaperRun, for key: Key) {
        if young.count >= half {
            old = young
            young = [:]
            young.reserveCapacity(half)
        }
        young[key] = run
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
