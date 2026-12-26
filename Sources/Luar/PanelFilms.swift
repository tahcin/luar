#if DEBUG
import AppKit

/// Films of the side panel's own moments (Film.swift): `--film panel-files`.
@MainActor enum PanelFilms {
    static let all: [Film.Scene] = [files]

    /// Preview on a small made-up project: the list under the file's name, another file, closed, and opened again.
    private static let files = Film.Scene("panel-files", "Preview: the list of files, another file, closed and back", stage: .empty(NSSize(width: 518, height: 620))) { f in
        let root = NSTemporaryDirectory() + "akari-panel-film-\(getpid())", fm = FileManager.default
        try? fm.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: root) }
        for (n, k) in [("queue", 60), ("send", 30), ("backoff", 12)] {
            try? (1...k).map { "export const \(n)\($0) = \($0)   // line \($0) of \(n)" }.joined(separator: "\n").write(toFile: root + "/src/\(n).ts", atomically: true, encoding: .utf8)
        }
        func all<V: NSView>(_ v: NSView, _ t: V.Type) -> [V] { v.subviews.flatMap { all($0, t) + (($0 as? V).map { [$0] } ?? []) } }
        let paper = BoxView(fill: DT.sheet), page = PreviewPage()
        paper.frame = f.root.bounds
        f.root.addSubview(paper)
        page.view.frame = paper.bounds
        paper.addSubview(page.view)
        page.setContext(SidePanelContext(cwd: root, isClaude: false))
        page.setVisible(true)
        for n in ["backoff", "send", "queue"] { page.open(URL(fileURLWithPath: root + "/src/\(n).ts"), line: nil); f.wait(0.5) }
        guard let bar = all(page.view, PreviewBar.self).first else { return f.expect("the bar", false) }
        var list: PreviewChooser? { MPopover.current?.content as? PreviewChooser }
        f.wait(1)   // as in the app: the page has been there for a moment
        f.take("opens", for: 0.4) { f.click(bar.choice) }
        f.expect("the list is there, its control pressed", list != nil && bar.choice.menuIsOpen)
        f.take("the control again: closes", for: 0.4) { f.click(bar.choice) }
        f.expect("closed", list == nil && !bar.choice.menuIsOpen)
        f.click(bar.choice); f.wait(0.4)
        f.take("another file", for: 1.2) { list?.rowsForChecks.first { $0.title == "send.ts" }?.perform() }
        f.expect("it shows", page.file?.lastPathComponent == "send.ts")
        f.take("closed", for: 0.5) { f.click(bar.close) }
        f.expect("nothing open", page.file == nil)
        f.take("opened again", for: 0.5) { all(page.view, PreviewClosed.self).first.flatMap { all($0, MRow.self).first { $0.title == "send.ts" } }.map { f.click($0) } }
        f.expect("it is back", page.file?.lastPathComponent == "send.ts")
        page.setVisible(false)
    }
}
#endif
