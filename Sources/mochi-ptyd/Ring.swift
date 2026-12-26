import Compression
import Darwin
import Dispatch

/// Terminal state that output sets once and that a replay must restore even when the bytes that set it
/// were trimmed from the ring (docs/M6-design.md "Ring buffer"). Kept by `ModeTracker`.
struct TermModes: Equatable {
    /// DEC private modes that differ from their defaults (mode → set). Only `tracked` ones.
    var dec: [Int: Bool] = [:]
    var altScreen = false
    var keypadApp = false
    /// Kitty keyboard flag stacks (main screen, alternate screen); Claude Code pushes one at start.
    var kittyMain: [Int] = []
    var kittyAlt: [Int] = []
    var title: [UInt8]?
    var cwd: [UInt8]?
    var status: [UInt8]?

    static let tracked: Set<Int> = [1, 7, 25, 1000, 1002, 1003, 1004, 1005, 1006, 1015, 1016, 2004, 2031]
    static let defaults: [Int: Bool] = [7: true, 25: true]

    /// Escape sequences that put a fresh terminal into this state.
    var prefix: [UInt8] {
        var out: [UInt8] = []
        func csi(_ s: String) { out += [0x1B, 0x5B] + Array(s.utf8) }
        func osc(_ code: String, _ body: [UInt8]) { out += [0x1B, 0x5D] + Array(code.utf8) + [0x3B] + body + [0x07] }
        if let t = title { osc("2", t) }
        if let c = cwd { osc("7", c) }
        if !kittyMain.isEmpty { for f in kittyMain { csi(">\(f)u") } }
        if altScreen {
            csi("?1049h")
            for f in kittyAlt { csi(">\(f)u") }
        }
        for (mode, on) in dec.sorted(by: { $0.key < $1.key }) { csi("?\(mode)\(on ? "h" : "l")") }
        if keypadApp { out += [0x1B, 0x3D] }
        if let s = status { osc("7501", s) }
        return out
    }
}

/// A small escape-sequence state machine over a session's output. It only looks for what `TermModes`
/// keeps; everything else is skipped. Ground-state runs are skipped with memchr, so streaming costs
/// little. `atGround` (plus a non-continuation next byte) is where a ring chunk may start.
struct ModeTracker {
    private enum State { case ground, esc, csi, osc, oscEsc, str, strEsc }
    private var state = State.ground
    private var marker: UInt8 = 0
    private var inter: UInt8 = 0
    private var params: [Int] = []
    private var param = -1
    private var oscBuf: [UInt8] = []
    private var oscOverflow = false
    private(set) var modes = TermModes()
    private(set) var lastByte: UInt8 = 0
    /// Lines the main screen has moved down by since the start: line feeds minus cursor-ups. A program that redraws
    /// itself in place (Claude's input box and status line) goes up and down again, so this follows what ends up in
    /// the scrollback rather than how much was printed. An estimate: good enough to say how far back is far enough.
    private(set) var lines = 0
    /// Colours or attributes are on (SGR): text after this point would look different without what came before.
    private var style: UInt32 = 0
    var styled: Bool { style != 0 }
    /// Counts "clear screen, clear scrollback" (Claude redrawing the whole conversation, `clear`): nothing printed
    /// before it can be seen any more.
    private(set) var wipes = 0
    private var sinceClear = Int.max
    private var colons = false

    static let oscCap = 4096

    var atGround: Bool { state == .ground }

    mutating func feed(_ p: UnsafeBufferPointer<UInt8>) {
        guard let base = p.baseAddress else { return }
        var i = 0
        let n = p.count
        while i < n {
            if state == .ground {
                // Fast path: jump to the next ESC.
                let hit = memchr(base + i, 0x1B, n - i)
                let end = hit.map { base.distance(to: UnsafePointer($0.assumingMemoryBound(to: UInt8.self))) } ?? n
                if !modes.altScreen {
                    var feeds = 0
                    for j in i..<end { feeds &+= base[j] == 0x0A ? 1 : 0 }
                    lines += feeds
                }
                if hit == nil {
                    lastByte = base[n - 1]
                    return
                }
                i = end
            }
            step(base[i])
            lastByte = base[i]
            i += 1
        }
    }

    private mutating func step(_ b: UInt8) {
        switch state {
        case .ground:
            if b == 0x1B { state = .esc }
        case .esc:
            switch b {
            case 0x5B: state = .csi; marker = 0; inter = 0; params = []; param = -1; colons = false   // [
            case 0x5D: state = .osc; oscBuf = []; oscOverflow = false         // ]
            case 0x50, 0x58, 0x5E, 0x5F: state = .str                         // P X ^ _ (DCS, SOS, PM, APC)
            case 0x3D: modes.keypadApp = true; state = .ground                // =
            case 0x3E: modes.keypadApp = false; state = .ground               // >
            case 0x63: modes = TermModes(); state = .ground                   // c (RIS)
            case 0x1B: state = .esc
            case 0x20...0x2F: state = .esc                                    // intermediates (charset etc.): wait for final
            default: state = .ground
            }
        case .csi:
            switch b {
            case 0x30...0x39:
                param = (param < 0 ? 0 : param) &* 10 &+ Int(b - 0x30)
                if param > 1_000_000 { param = 1_000_000 }
            case 0x3B, 0x3A:
                if b == 0x3A { colons = true }
                params.append(max(param, 0)); param = -1
            case 0x3C...0x3F:
                if params.isEmpty && param < 0 { marker = b }
            case 0x20...0x2F:
                inter = b
            case 0x40...0x7E:
                if param >= 0 || !params.isEmpty { params.append(max(param, 0)) }
                csiFinal(b)
                state = .ground
            case 0x1B:
                state = .esc
            case 0x18, 0x1A:
                state = .ground
            default:
                break   // C0 controls inside CSI execute without ending it
            }
        case .osc:
            if b == 0x07 { oscEnd(); state = .ground }
            else if b == 0x1B { state = .oscEsc }
            else if b == 0x18 || b == 0x1A { state = .ground }
            else if oscBuf.count < Self.oscCap { oscBuf.append(b) } else { oscOverflow = true }
        case .oscEsc:
            if b == 0x5C { oscEnd(); state = .ground }
            else if b == 0x5B { state = .csi; marker = 0; inter = 0; params = []; param = -1 }
            else { state = .esc; step(b) }
        case .str:
            if b == 0x1B { state = .strEsc } else if b == 0x18 || b == 0x1A { state = .ground }
        case .strEsc:
            state = b == 0x5C ? .ground : (b == 0x1B ? .strEsc : .str)
        }
    }

    private mutating func csiFinal(_ f: UInt8) {
        if inter != 0 && inter != 0x21 { return }
        if sinceClear < Int.max { sinceClear += 1 }
        switch (marker, f) {
        case (0, 0x6D) where inter == 0: sgr()           // m
        case (0, 0x41) where inter == 0, (0, 0x46) where inter == 0:   // A, F: up
            if !modes.altScreen { lines -= min(200, max(1, params.first ?? 1)) }   // "up 999" only means: to the top
        case (0, 0x4A) where inter == 0:                 // J
            if params.first == 2 { sinceClear = 0 }
            else if params.first == 3, sinceClear <= 3, !modes.altScreen { wipes += 1; sinceClear = Int.max }
        case (0x3F, 0x68), (0x3F, 0x6C):                 // ? h / ? l
            let on = f == 0x68
            for p in params {
                if p == 47 || p == 1047 || p == 1049 {
                    modes.altScreen = on
                } else if TermModes.tracked.contains(p) {
                    if (TermModes.defaults[p] ?? false) == on { modes.dec[p] = nil } else { modes.dec[p] = on }
                }
            }
        case (0x3E, 0x75):                               // > flags u: push
            let flags = params.first ?? 0
            withKitty { $0.append(flags); if $0.count > 16 { $0.removeFirst() } }
        case (0x3C, 0x75):                               // < n u: pop
            let n = max(1, params.first ?? 1)
            withKitty { $0.removeLast(min(n, $0.count)) }
        case (0x3D, 0x75):                               // = flags ; mode u: set top
            let flags = params.first ?? 0, mode = params.count > 1 ? params[1] : 1
            withKitty { s in
                let top = s.last ?? 0
                let next = mode == 2 ? top | flags : mode == 3 ? top & ~flags : flags
                if s.isEmpty { s.append(next) } else { s[s.count - 1] = next }
            }
        default:
            if inter == 0x21 && f == 0x70 {                // ! p (DECSTR soft reset)
                modes.dec = [:]
                modes.keypadApp = false
            }
        }
    }

    private mutating func sgr() {
        if params.isEmpty { style = 0; return }
        var i = 0
        while i < params.count {
            let p = params[i]
            switch p {
            case 0: style = 0
            case 1...9: style |= 1 << UInt32(p)
            case 22: style &= ~(1 << 1 | 1 << 2)
            case 23...29: style &= ~(1 << UInt32(p - 20))
            case 30...37, 90...97: style |= 1 << 10
            case 39: style &= ~(1 << 10)
            case 40...47, 100...107: style |= 1 << 11
            case 49: style &= ~(1 << 11)
            case 59: style &= ~(1 << 12)
            case 38, 48, 58:
                style |= 1 << UInt32(p == 38 ? 10 : p == 48 ? 11 : 12)
                if colons { return }                     // 38:2::r:g:b: the rest belongs to it
                i += i + 1 < params.count && params[i + 1] == 5 ? 2 : 4
            default: break
            }
            i += 1
        }
    }

    private mutating func withKitty(_ body: (inout [Int]) -> Void) {
        if modes.altScreen { body(&modes.kittyAlt) } else { body(&modes.kittyMain) }
    }

    private mutating func oscEnd() {
        guard !oscOverflow, let semi = oscBuf.firstIndex(of: 0x3B) else { return }
        let code = String(decoding: oscBuf[..<semi], as: UTF8.self)
        let body = Array(oscBuf[(semi + 1)...])
        switch code {
        case "0", "2": modes.title = body
        case "7": modes.cwd = body
        case "7501": modes.status = body
        default: break
        }
    }
}

/// A session's scrollback ring: chunks of about 64 KiB, each starting at a clean boundary with the modes in force
/// there, trimmed from the front. A finished chunk is compressed in the background (LZFSE; what terminal programs
/// print, redraws above all, shrinks to a fraction), so a session keeps far more than it takes in memory. Helper
/// queue only, but for the compressing itself.
final class Ring {
    final class Chunk {
        let modes: TermModes
        /// `ModeTracker.lines` at its first byte.
        let line: Int
        /// The output, until it is packed.
        fileprivate(set) var raw: [UInt8]?
        fileprivate var packed: [UInt8] = []
        fileprivate(set) var count = 0
        /// Still to be packed, or being packed.
        fileprivate var waiting = true
        fileprivate init(modes: TermModes, line: Int, capacity: Int) {
            self.modes = modes
            self.line = line
            var b = [UInt8]()
            b.reserveCapacity(capacity)
            raw = b
        }
        /// Bytes it takes in memory.
        var stored: Int { raw?.count ?? packed.count }

        var bytes: [UInt8] {
            if let raw { return raw }
            return [UInt8](unsafeUninitializedCapacity: count) { to, n in
                n = packed.withUnsafeBufferPointer {
                    compression_decode_buffer(to.baseAddress!, count, $0.baseAddress!, $0.count, nil, COMPRESSION_LZFSE)
                }
            }
        }
    }

    static let chunkSize = 64 * 1024
    /// How far past `chunkSize` a chunk runs to end on a line's end with no colour on; then on any line's end; then
    /// between escape sequences; then (a long OSC, image data) wherever it is.
    static let chunkSlack = 16 * 1024

    private(set) var chunks: [Chunk] = []
    /// Bytes of output kept, and what they take in memory.
    private(set) var count = 0
    private(set) var stored = 0
    /// The part of `stored` that is about to shrink (chunks the packer hasn't got to).
    private var waiting = 0
    /// Bytes trimmed from the front since the session started.
    private(set) var dropped = 0
    private(set) var tracker = ModeTracker()

    private let outputCap: Int
    private let storedCap: Int
    private let queue: DispatchQueue
    /// `stored` moved by this much.
    private var onChange: ((Int) -> Void)?
    private static let packer = DispatchQueue(label: "mochi.ptyd.pack", qos: .utility)
    private var packing = false

    /// `outputCap`: most output kept (it is what a replay costs in time); `storedCap`: most memory (what doesn't
    /// compress, such as images, reaches this one first). A burst that is still being packed doesn't count against
    /// the second, or it would push out history that takes next to nothing a second later.
    init(outputCap: Int, storedCap: Int, queue: DispatchQueue, onChange: @escaping (Int) -> Void) {
        self.outputCap = outputCap
        self.storedCap = storedCap
        self.queue = queue
        self.onChange = onChange
    }

    func append(_ p: UnsafeBufferPointer<UInt8>) {
        guard let base = p.baseAddress, p.count > 0 else { return }
        let before = stored
        if chunks.isEmpty { chunks.append(Chunk(modes: tracker.modes, line: tracker.lines, capacity: 4096)) }
        var i = 0
        while i < p.count {
            let over = chunks[chunks.count - 1].count - Self.chunkSize
            if over < 0 {
                let take = min(-over, p.count - i)
                put(UnsafeBufferPointer(start: base + i, count: take))
                i += take
                continue
            }
            let clean = tracker.atGround && (base[i] & 0xC0) != 0x80
            let lineEnd = clean && tracker.lastByte == 0x0A
            if (lineEnd && !tracker.styled) || (over >= Self.chunkSlack && lineEnd) || (over >= 2 * Self.chunkSlack && clean) || over >= 3 * Self.chunkSlack {
                chunks.append(Chunk(modes: tracker.modes, line: tracker.lines, capacity: Self.chunkSize + Self.chunkSlack))
                continue
            }
            // On to the end of the line (a byte at a time once a line's end is no longer asked for).
            var take = 1
            if over < 2 * Self.chunkSlack {
                let room = min(p.count - i, 2 * Self.chunkSlack - over)
                take = memchr(base + i, 0x0A, room).map { (base + i).distance(to: UnsafePointer($0.assumingMemoryBound(to: UInt8.self))) + 1 } ?? room
            }
            put(UnsafeBufferPointer(start: base + i, count: take))
            i += take
        }
        while count > outputCap || stored - waiting > storedCap, chunks.count > 1 { removeFirst() }
        if stored != before { onChange?(stored - before) }
        packNext()
    }

    private func put(_ p: UnsafeBufferPointer<UInt8>) {
        let last = chunks[chunks.count - 1]
        let wipes = tracker.wipes
        last.raw!.append(contentsOf: p)
        last.count += p.count
        tracker.feed(p)
        count += p.count
        stored += p.count
        waiting += p.count
        // Everything was cleared: the chunks before this one hold nothing anyone can scroll back to.
        if tracker.wipes != wipes { while chunks.count > 1 { removeFirst() } }
    }

    private func removeFirst() {
        let c = chunks.removeFirst()
        count -= c.count
        stored -= c.stored
        if c.waiting { waiting -= c.count }
        dropped += c.count
    }

    /// Drops whole chunks from the front until at most `cap` bytes of memory remain (the newest chunk always stays).
    func trim(toStored cap: Int) {
        let before = stored
        while stored > cap, chunks.count > 1 { removeFirst() }
        if stored != before { onChange?(stored - before) }
    }

    /// The session is gone: nothing still on its way counts any more.
    func close() { onChange = nil }

    /// One finished chunk at a time, the oldest first; the next when that is done. Output that comes faster than
    /// this works is kept as it is until the caps push it out.
    private func packNext() {
        guard !packing, chunks.count > 1, let c = chunks.dropLast().first(where: { $0.waiting }), let raw = c.raw else { return }
        packing = true
        Self.packer.async { [weak self, weak c, queue] in
            // Not worth it (already compressed data): stays as it is.
            let room = raw.count * 7 / 8
            let work = UnsafeMutablePointer<UInt8>.allocate(capacity: room)
            defer { work.deallocate() }
            let size = compression_encode_buffer(work, room, raw, raw.count, nil, COMPRESSION_LZFSE)
            // A copy of just that size: an array made in place (or from a slice of one) keeps all of `room`.
            let exact = [UInt8](UnsafeBufferPointer(start: work, count: size))
            queue.async {
                guard let self else { return }
                self.packing = false
                if let c, self.chunks.contains(where: { $0 === c }) {
                    c.waiting = false
                    self.waiting -= raw.count
                    if !exact.isEmpty {
                        let saved = raw.count - exact.count
                        c.packed = exact
                        c.raw = nil
                        self.stored -= saved
                        self.onChange?(-saved)
                    }
                }
                self.packNext()
            }
        }
    }

    /// What to send a terminal that shows `lines` lines of scrollback: the modes at the first byte, then the chunks.
    /// Twice as many lines as asked for (the count is an estimate, and a narrower window wraps), and never less than
    /// `atLeast` bytes, but no more than that: what it would scroll away at once only costs time.
    func replay(lines: Int, atLeast: Int = 1 << 20) -> (prefix: [UInt8], chunks: [Chunk]) {
        guard !chunks.isEmpty else { return (tracker.modes.prefix, []) }
        var from = chunks.count - 1, bytes = chunks[from].count
        while from > 0, bytes < atLeast || tracker.lines - chunks[from].line < 2 * lines {
            from -= 1
            bytes += chunks[from].count
        }
        return (chunks[from].modes.prefix, Array(chunks[from...]))
    }
}
