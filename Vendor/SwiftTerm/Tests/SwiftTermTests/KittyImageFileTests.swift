//
//  KittyImageFileTests.swift
//
//  Mochi patch (kitty-file-transfer): `t=f` with
//  `KittyGraphicsConfiguration.regularFileImageLimitBytes` set accepts only a
//  regular PNG or JPEG file within the limit, and refuses everything else with
//  one reply.
//
#if !os(Windows) && !os(WASI)
import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@testable import SwiftTerm

final class KittyImageFileTests {
    private static let png1x1 = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQMAAAAl21bKAAAAA1BMVEX/AAAZ4gk3AAAACklEQVQI12NgAAAAAgAB4iG8MwAAAABJRU5ErkJggg==")!

    private func makeTerminal(limit: Int = 1024) -> (Terminal, TerminalTestDelegate) {
        let graphics = KittyGraphicsConfiguration(
            localMediaPolicy: .regularFiles,
            regularFileImageLimitBytes: limit)
        let harness = TerminalTestHarness.makeTerminal(cols: 10, rows: 5, kittyGraphics: graphics)
        return (harness.terminal, harness.delegate)
    }

    private func send(_ terminal: Terminal, _ control: String, path: String) {
        terminal.feed(text: "\u{1b}_G\(control);\(Data(path.utf8).base64EncodedString())\u{1b}\\")
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftterm-kitty-file-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func acceptsRegularPNGFile() throws {
        let (t, _) = makeTerminal()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("picture.png")
        try Self.png1x1.write(to: file)
        send(t, "a=t,f=100,t=f,i=1", path: file.path)
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
        // Regular files are never deleted.
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func refusesRawPixelFiles() throws {
        let (t, _) = makeTerminal()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("pixels.rgb")
        try Data([1, 2, 3]).write(to: file)
        send(t, "a=t,f=24,s=1,v=1,t=f,i=1", path: file.path)
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test func refusesNonImageBytesWithPNGName() throws {
        let (t, _) = makeTerminal()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("not-really.png")
        try Data("hello".utf8).write(to: file)
        send(t, "a=t,f=100,t=f,i=1", path: file.path)
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test func refusesFilesOverTheLimit() throws {
        let (t, _) = makeTerminal(limit: Self.png1x1.count - 1)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("big.png")
        try Self.png1x1.write(to: file)
        send(t, "a=t,f=100,t=f,i=1", path: file.path)
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }

    @Test func refusesDirectoriesFifosAndDevices() throws {
        let (t, _) = makeTerminal()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("pipe.png")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        // A FIFO must be refused without blocking on open.
        send(t, "a=t,f=100,t=f,i=1", path: fifo.path)
        send(t, "a=t,f=100,t=f,i=2", path: dir.path)
        send(t, "a=t,f=100,t=f,i=3", path: "/dev/zero")
        let link = dir.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))
        send(t, "a=t,f=100,t=f,i=4", path: link.path)
        for id: UInt32 in 1...4 {
            #expect(t.kittyGraphicsState.imagesById[id] == nil)
        }
    }

    @Test func followsSymlinkToRegularImage() throws {
        let (t, _) = makeTerminal()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("picture.png")
        try Self.png1x1.write(to: file)
        let link = dir.appendingPathComponent("alias.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        send(t, "a=t,f=100,t=f,i=1", path: link.path)
        #expect(t.kittyGraphicsState.imagesById[1] != nil)
    }

    @Test func refusalsShareOneReply() throws {
        let (t, delegate) = makeTerminal()
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        send(t, "a=t,f=100,t=f,i=1", path: dir.appendingPathComponent("missing.png").path)
        send(t, "a=t,f=100,t=f,i=2", path: dir.path)
        let replies = delegate.sentData.map { String(decoding: $0, as: UTF8.self) }
        #expect(replies.contains("\u{1b}_Gi=1;EBADF: file not accepted\u{1b}\\"))
        #expect(replies.contains("\u{1b}_Gi=2;EBADF: file not accepted\u{1b}\\"))
    }

    @Test func relativePathsAreRefused() {
        let (t, _) = makeTerminal()
        send(t, "a=t,f=100,t=f,i=1", path: "picture.png")
        #expect(t.kittyGraphicsState.imagesById[1] == nil)
    }
}
#endif
