#if !SWIFTTERM_EMBEDDED
#if os(macOS) || os(iOS) || os(visionOS)
import CoreGraphics
import Foundation
import Metal
import os

struct AtlasRegion {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

struct GlyphBitmap {
    let width: Int
    let height: Int
    let bearing: CGPoint
    let pixels: [UInt8]
    let isColor: Bool
}

enum GlyphAtlasFormat {
    case grayscale
    case bgra

    var label: String {
        switch self {
        case .grayscale:
            return "grayscale"
        case .bgra:
            return "bgra"
        }
    }

    var bytesPerPixel: Int {
        switch self {
        case .grayscale:
            return 1
        case .bgra:
            return 4
        }
    }

    var pixelFormat: MTLPixelFormat {
        switch self {
        case .grayscale:
            return .r8Unorm
        case .bgra:
            return .bgra8Unorm
        }
    }
}

final class GlyphAtlas {
    private static let glyphPadding = 1
    static let log = Logger(subsystem: "org.tirania.SwiftTerm", category: "MetalAtlas")

    private let device: MTLDevice
    private let format: GlyphAtlasFormat
    private let bytesPerPixel: Int
    private let maxSize: Int
    private(set) var size: Int
    private(set) var texture: MTLTexture
    private var nextX = 0
    private var nextY = 0
    private var rowHeight = 0
    private(set) var didReset = false
    /// While frozen, `ensureRegion` never grows or resets the atlas: a
    /// request that does not fit simply returns nil. The renderer freezes the
    /// atlases on its final rebuild pass so an overflowing working set
    /// degrades to skipped glyphs instead of invalidating regions that the
    /// frame being built already references.
    var frozen = false
    /// One-shot guards for the overflow diagnostics. They are armed on a
    /// genuine capacity gain (a successful `grow`) and disarmed once logged, so
    /// a sustained overflow logs once per episode rather than every frame.
    private var loggedFrozenMiss = false
    private var loggedResetOverflow = false

    /// The largest 2D texture dimension the device supports.
    static func maxTextureDimension(of device: MTLDevice) -> Int {
        // Apple3 (A9)+ and all modern Macs support 16384; older families 8192.
        if device.supportsFamily(.apple3) || device.supportsFamily(.mac2) {
            return 16384
        }
        return 8192
    }

    /// The maximum atlas size to use for a given device and format, balancing
    /// CJK-sized glyph working sets against memory (size^2 * bytesPerPixel).
    /// `SWIFTTERM_ATLAS_MAX` overrides the cap for testing.
    static func recommendedMaxSize(device: MTLDevice, format: GlyphAtlasFormat) -> Int {
        if let raw = ProcessInfo.processInfo.environment["SWIFTTERM_ATLAS_MAX"], let value = Int(raw) {
            return min(max(256, value), maxTextureDimension(of: device))
        }
        #if os(iOS)
        let cap = format == .grayscale ? 4096 : 2048
        #else
        let cap = format == .grayscale ? 8192 : 4096
        #endif
        return min(cap, maxTextureDimension(of: device))
    }

    init?(device: MTLDevice, size: Int = 1024, maxSize: Int = 2048, format: GlyphAtlasFormat = .bgra) {
        self.device = device
        self.format = format
        self.bytesPerPixel = format.bytesPerPixel
        // The starting size never exceeds maxSize (a small maxSize is used by
        // tests and the SWIFTTERM_ATLAS_MAX override), and never drops below
        // a useful minimum.
        let clampedMin = max(min(size, maxSize), 256)
        self.maxSize = max(maxSize, clampedMin)
        self.size = clampedMin
        guard let texture = GlyphAtlas.makeTexture(device: device, size: self.size, format: format) else {
            return nil
        }
        self.texture = texture
    }

    func ensureRegion(width: Int, height: Int) -> AtlasRegion? {
        didReset = false
        if width <= 0 || height <= 0 {
            return nil
        }
        let paddedWidth = width + (Self.glyphPadding * 2)
        let paddedHeight = height + (Self.glyphPadding * 2)
        if let region = reserve(width: paddedWidth, height: paddedHeight) {
            return contentRegion(in: region, width: width, height: height)
        }
        if frozen {
            if !loggedFrozenMiss {
                loggedFrozenMiss = true
                Self.log.fault("glyph atlas (\(self.format.label, privacy: .public)) frozen and full; glyphs will be skipped this frame")
            }
            return nil
        }
        if paddedWidth > maxSize || paddedHeight > maxSize {
            return nil
        }
        var newSize = size
        while newSize < maxSize && (newSize < max(paddedWidth, paddedHeight) || !canFit(width: paddedWidth, height: paddedHeight, size: newSize)) {
            newSize *= 2
        }
        if newSize > maxSize {
            newSize = maxSize
        }
        if newSize > size {
            grow(to: newSize)
            if let region = reserve(width: paddedWidth, height: paddedHeight) {
                return contentRegion(in: region, width: width, height: height)
            }
        }
        if !loggedResetOverflow {
            loggedResetOverflow = true
            Self.log.error("glyph atlas (\(self.format.label, privacy: .public)) reset at size \(self.size): glyph working set exceeds capacity")
        }
        reset()
        didReset = true
        return reserve(width: paddedWidth, height: paddedHeight).map {
            contentRegion(in: $0, width: width, height: height)
        }
    }

    /// Mochi patch (metal-shared-renderer): the padded bitmap is put together in a
    /// buffer of its own size and copied into the texture, which is the only copy
    /// of the atlas. The region is unused until now, so a frame of another
    /// terminal still being drawn from this texture never reads it.
    func write(region: AtlasRegion, pixels: [UInt8], width: Int, height: Int) {
        guard width == region.width, height == region.height, width > 0, height > 0 else {
            return
        }
        // ensureRegion guarantees `padding` of slack on every side; the
        // clamps below are defensive against direct misuse.
        let padding = Self.glyphPadding
        let left = min(padding, region.x)
        let top = min(padding, region.y)
        let right = min(padding, size - region.x - width)
        let bottom = min(padding, size - region.y - height)
        guard right >= 0, bottom >= 0 else { return }
        let paddedWidth = left + width + right
        let paddedHeight = top + height + bottom
        let stride = paddedWidth * bytesPerPixel
        let format = format
        let bytesPerPixel = bytesPerPixel

        let padded = [UInt8](unsafeUninitializedCapacity: stride * paddedHeight) { out, count in
            pixels.withUnsafeBufferPointer { source in
                // Content rows (the source is bottom-up), each with its first and
                // last pixel repeated across the side padding.
                for row in 0..<height {
                    let src = (height - 1 - row) * width * 4
                    let dst = (top + row) * stride
                    let content = dst + left * bytesPerPixel
                    switch format {
                    case .bgra:
                        for i in 0..<(width * 4) { out[content + i] = source[src + i] }
                    case .grayscale:
                        for col in 0..<width { out[content + col] = source[src + col * 4 + 3] }
                    }
                    let last = content + (width - 1) * bytesPerPixel
                    for i in 0..<(left * bytesPerPixel) { out[dst + i] = out[content + i % bytesPerPixel] }
                    for i in 0..<(right * bytesPerPixel) { out[last + bytesPerPixel + i] = out[last + i % bytesPerPixel] }
                }
                // First and last rows repeated above and below, corners included.
                for row in 0..<top {
                    for i in 0..<stride { out[row * stride + i] = out[top * stride + i] }
                }
                let lastRow = (top + height - 1) * stride
                for row in 0..<bottom {
                    for i in 0..<stride { out[lastRow + (row + 1) * stride + i] = out[lastRow + i] }
                }
            }
            count = stride * paddedHeight
        }
        padded.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(region.x - left, region.y - top, paddedWidth, paddedHeight),
                            mipmapLevel: 0,
                            withBytes: raw.baseAddress!,
                            bytesPerRow: stride)
        }
    }

    private func contentRegion(in paddedRegion: AtlasRegion, width: Int, height: Int) -> AtlasRegion {
        AtlasRegion(
            x: paddedRegion.x + Self.glyphPadding,
            y: paddedRegion.y + Self.glyphPadding,
            width: width,
            height: height
        )
    }

    private func reserve(width: Int, height: Int) -> AtlasRegion? {
        guard width <= size, height <= size else {
            return nil
        }
        if nextX + width > size {
            nextX = 0
            nextY += rowHeight
            rowHeight = 0
        }
        guard nextY + height <= size else {
            return nil
        }
        let region = AtlasRegion(x: nextX, y: nextY, width: width, height: height)
        nextX += width
        rowHeight = max(rowHeight, height)
        return region
    }

    private func canFit(width: Int, height: Int, size: Int) -> Bool {
        if width > size || height > size {
            return false
        }
        if nextY + height <= size {
            return true
        }
        return false
    }

    private func grow(to newSize: Int) {
        guard newSize > size else {
            return
        }
        guard let newTexture = GlyphAtlas.makeTexture(device: device, size: newSize, format: format) else {
            Self.log.error("glyph atlas (\(self.format.label, privacy: .public)) grow to \(newSize) failed: texture allocation")
            return
        }
        Self.log.info("glyph atlas (\(self.format.label, privacy: .public)) grow: \(self.size) -> \(newSize)")
        // Only the shelves in use. The old texture stays as it is for the frames
        // still drawing from it.
        let usedHeight = min(size, nextY + rowHeight)
        if usedHeight > 0 {
            let stride = size * bytesPerPixel
            let used = MTLRegionMake2D(0, 0, size, usedHeight)
            withUnsafeTemporaryAllocation(byteCount: stride * usedHeight, alignment: 16) { raw in
                texture.getBytes(raw.baseAddress!, bytesPerRow: stride, from: used, mipmapLevel: 0)
                newTexture.replace(region: used, mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: stride)
            }
        }
        size = newSize
        texture = newTexture
        // Capacity actually increased: re-arm the overflow diagnostics so a
        // later, genuinely-new overflow episode is logged once more.
        loggedFrozenMiss = false
        loggedResetOverflow = false
    }

    /// Starts over in a new texture: frames of other terminals may still be
    /// drawing from the old one.
    private func reset() {
        nextX = 0
        nextY = 0
        rowHeight = 0
        if let fresh = GlyphAtlas.makeTexture(device: device, size: size, format: format) {
            texture = fresh
        }
    }

    private static func makeTexture(device: MTLDevice, size: Int, format: GlyphAtlasFormat) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format.pixelFormat,
                                                                   width: size,
                                                                   height: size,
                                                                   mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }
}
#endif

#endif // !SWIFTTERM_EMBEDDED
