import AppKit
import UniformTypeIdentifiers
import WebKit

// R1b: rendered Markdown in the Preview page (spec 9a).
//
// One WKWebView for the whole app, created when the first Markdown file is shown and released by
// `releaseShared()` (PreviewPage calls it a short grace period after the page is hidden, and when the
// page goes away). The page is Resources/Markdown/index.html: markdown-it + task lists + highlight.js,
// bundled and offline, plus KaTeX (Resources/Markdown/katex) loaded by the page only when a document has math
// (I1; the same view shows rendered Claude answers, see RenderedAnswers.swift). It is loaded once; each document (and each live reload) is handed to it with
// callAsyncJavaScript and rendered in place, so a reload keeps the scroll position.
//
// Relative images and links resolve against a <base> of `mochi-doc://<the file's folder>/`, which a
// WKURLSchemeHandler serves straight from disk. That keeps the page's own read access to the bundle's
// Resources folder (renderer and CSS) and still lets a document in any folder show its images.
// Links never navigate the web view: web links go to the external browser, file links to the panel.
//
// Web images (badges, mostly) stay unloaded: the page shows a placeholder with the alt text and the site, and
// "Load images" in Preview's header (`loadWebImages`) loads them for the document on screen, until another one is
// shown. The page's own policy still has no network: allowed images come through `mochi-img:`, which WebImages
// (below) fetches, https only, without cookies, referrer or a disk cache.

@MainActor
final class MarkdownView: NSView {
    // MARK: Shared web view

    private static var web: WKWebView?
    private static var coordinator: MarkdownCoordinator?
    private static var pageLoaded = false
    /// The latest render asked for before the page finished loading; replayed once it has.
    private static var pending: Render?
    /// What's on the page now, to replay it if the web content process dies.
    private static var shown: Render?
    /// Where the reader was when a page was hidden, by document, so that it opens at the same place when the web view was
    /// made again or has shown another document meanwhile (Files beside its tree and Preview share the one there is).
    private static var savedScroll: [(file: URL, y: Double)] = []
    /// Renders and theme changes still on their way to the page. The web view is clear (not hidden: a
    /// hidden one doesn't paint) until the last one lands, so an unpainted or old-theme frame never shows.
    private static var inflight = 0
    /// The page as it was when the web view was released, shown until the re-created one has rendered.
    private var poster: NSImageView?

    struct Render {
        var markdown: String
        var file: URL
        var keepScroll: Bool
        /// Opened again: where the reader was when it was left.
        var restores = false
        /// Text Claude wrote (a rendered answer), not a file.
        var fromClaude = false
        var hasNotes: Bool { Look.akari && markdown.contains("[!") }
    }

    /// The reader's "Load images" for one document. A file's covers whatever https images it has, live reloads
    /// included. An answer's covers only the images that were listed when the reader clicked: text Claude adds to
    /// it later can't load anything without another click.
    private struct ImageGrant {
        var file: URL
        var only: Set<String>?
    }
    private static var grant: ImageGrant?
    /// The https images of the document on screen that aren't loaded.
    private static var blockedImages: [String] = []

    /// The document on screen has web images that "Load images" would load.
    static var canLoadWebImages: Bool { shown != nil && !blockedImages.isEmpty }

    /// "Load images": for the document on screen only. Loads them in place, keeping the scroll position.
    static func loadWebImages() {
        guard var r = shown, !blockedImages.isEmpty else { return }
        let before = grant?.file == r.file ? grant?.only ?? [] : []
        grant = ImageGrant(file: r.file, only: r.fromClaude ? before.union(blockedImages) : nil)
        r.keepScroll = true
        if pageLoaded { render(r) } else { pending = r }
    }

    /// Preview moved to another document: opening this one again asks again.
    static func forgetWebImages() {
        grant = nil
        blockedImages = []
    }

    /// What mochi-img: may fetch right now.
    static func mayLoadWebImage(_ url: String) -> Bool {
        guard let grant, let shown, grant.file == shown.file else { return false }
        return grant.only?.contains(url) ?? true
    }

    /// True while the shared web view exists (for tests and the memory readout).
    static var isAlive: Bool { web != nil }

    /// This view has the web view, with its own document on it.
    var hasPage: Bool { Self.web != nil && Self.web?.superview === self }
    /// Another view has it, on screen: it isn't `mine` to let go.
    static func isShown(elsewhereThan mine: MarkdownView?) -> Bool {
        guard let host, host !== mine, host.hasPage else { return false }
        return host.window != nil && !host.isHiddenOrHasHiddenAncestor
    }

    /// The bundled renderer was found (else Preview shows Markdown as source).
    static var isAvailable: Bool { resourcesFolder != nil }

    /// One entry of the document outline (h1–h4), `id` being the heading's anchor.
    struct Heading: Equatable {
        var level: Int
        var text: String
        var id: String
    }

    /// Called after each render lands (PreviewPage uses it for the debug snapshot hook).
    var onRendered: (() -> Void)?

    override var isFlipped: Bool { true }

    /// Shows a document. `keepScroll` for a live reload of the file already shown.
    func show(markdown: String, file: URL, keepScroll: Bool, restores: Bool = false, fromClaude: Bool = false) {
        guard let web = Self.ensureWebView(appearance: effectiveAppearance) else { return }
        var moved = false
        if web.superview !== self {
            web.removeFromSuperview()
            pin(web, in: self)
            moved = true
        }
        Self.host = self
        // A web view that was just (re)attached stays clear until it has rendered: it may still hold
        // another document's page. One already showing a document keeps it up until the new one replaces
        // it in place (the old content stays until the new is ready), a live reload morphing it.
        if moved || Self.shown == nil { web.alphaValue = 0 }
        let r = Render(markdown: markdown, file: file, keepScroll: keepScroll, restores: restores, fromClaude: fromClaude)
        if Self.pageLoaded { Self.render(r) } else { Self.pending = r }
    }

    /// Notes the scroll position of the document on screen (PreviewPage calls it when hidden).
    static func rememberScroll() {
        guard let web, let file = shown?.file else { return }
        web.evaluateJavaScript("window.scrollY") { v, _ in
            MainActor.assumeIsolated {
                if let y = (v as? NSNumber)?.doubleValue { savedScroll = Array((savedScroll.filter { $0.file != file } + [(file, y)]).suffix(8)) }
            }
        }
    }

    /// Drops the shared web view and its web content process. Safe to call any time; the next
    /// `show` creates a fresh one.
    static func releaseShared() {
        inflight = 0
        themeHold = false   // the next web view's first render fades in (review v11 #17)
        guard let w = web else { return }
        w.stopLoading()
        w.navigationDelegate = nil
        coordinator?.webImages.stop()
        blockedImages = []
        w.removeFromSuperview()
        web = nil
        coordinator = nil
        pageLoaded = false
        pending = nil
        shown = nil
        host = nil
    }

    /// Snapshots the page and, when `stillWanted` says so after the snapshot, releases the shared web view
    /// leaving the snapshot on this view: the next show finds the last page there, not an empty card,
    /// while the re-created web view renders. Without a page to snapshot it just releases.
    func releaseLeavingPoster(stillWanted: @escaping () -> Bool) {
        guard let w = Self.web, w.superview === self, w.alphaValue > 0, bounds.width > 0, Self.pageLoaded else {
            if stillWanted() { Self.releaseShared() }
            return
        }
        w.takeSnapshot(with: nil) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard stillWanted() else { return }
                if let self, let image { self.setPoster(image) }
                Self.releaseShared()
            }
        }
    }

    private func setPoster(_ image: NSImage) {
        poster?.removeFromSuperview()
        let v = NSImageView(image: image)
        v.imageScaling = .scaleNone
        v.imageAlignment = .alignTopLeft
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultLow, for: .vertical)
        pin(v, in: self)
        poster = v
    }

    /// For a picture of the panel off screen (PanelPreview).
    func poseStill() { snapshot { [weak self] image in MainActor.assumeIsolated { if let image { self?.setPoster(image) } } } }

    private func removePoster(after delay: TimeInterval = 0) {
        guard let p = poster else { return }
        poster = nil
        if delay > 0, MMotion.canAnimate(self) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { p.removeFromSuperview() }
        } else {
            p.removeFromSuperview()
        }
    }

    /// The rendered page as an image (WKWebView content doesn't show up in cacheDisplay captures).
    func snapshot(_ done: @escaping (NSImage?) -> Void) {
        guard let web = Self.web, web.superview === self else { done(nil); return }
        web.takeSnapshot(with: nil) { image, _ in done(image) }
    }

    /// Current scroll offset of the page (for tests).
    func scrollY(_ done: @escaping (Double) -> Void) {
        guard let web = Self.web else { done(0); return }
        web.evaluateJavaScript("window.scrollY") { v, _ in done((v as? NSNumber)?.doubleValue ?? 0) }
    }

    /// Runs a script in the page and hands back its result as text (for tests).
    func evaluate(_ js: String, _ done: @escaping (String) -> Void) {
        guard let web = Self.web else { done("no web view"); return }
        web.evaluateJavaScript(js) { v, e in done(e.map { "error: \($0)" } ?? "\(v ?? "nil")") }
    }

    /// Scrolls the page (for tests of reload-keeps-position).
    func scroll(to y: Double) {
        Self.web?.evaluateJavaScript("window.scrollTo(0, \(y))", completionHandler: nil)
    }

    /// Gives the web view the keyboard (after the find bar closes).
    func focus() {
        if let web = Self.web, web.superview === self { window?.makeFirstResponder(web) }
    }

    /// Find in page: marks every match (up to PreviewFind.cap) and scrolls to the current one. direction
    /// 0 re-runs the search in place (typing, or after a live reload); ±1 moves. An empty query clears.
    func find(_ query: String, direction: Int, scrolls: Bool = true, _ done: @escaping (Int, Int) -> Void) {
        guard let web = Self.web, Self.pageLoaded else { done(0, -1); return }
        web.callAsyncJavaScript("return mochi.find(q, d, cap, stay);", arguments: ["q": query, "d": direction, "cap": PreviewFind.cap, "stay": !scrolls],
                                in: nil, in: .page) { result in
            MainActor.assumeIsolated {
                let a = (try? result.get()) as? [NSNumber]
                done(a?.first?.intValue ?? 0, a?.last?.intValue ?? -1)
            }
        }
    }

    /// The document's h1–h4 headings, in order.
    func outline(_ done: @escaping ([Heading]) -> Void) {
        guard let web = Self.web, Self.pageLoaded else { done([]); return }
        web.callAsyncJavaScript("return mochi.outline();", arguments: [:], in: nil, in: .page) { result in
            MainActor.assumeIsolated {
                let rows = (try? result.get()) as? [[Any]] ?? []
                done(rows.compactMap { r in
                    guard r.count == 3, let l = (r[0] as? NSNumber)?.intValue, let t = r[1] as? String, let id = r[2] as? String else { return nil }
                    return Heading(level: l, text: t, id: id)
                })
            }
        }
    }

    /// Scrolls a heading to the top.
    func jump(to id: String) {
        Self.web?.callAsyncJavaScript("mochi.jump(id);", arguments: ["id": id], in: nil, in: .page, completionHandler: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        removePoster()   // a snapshot in the old theme can't be shown in the new one
        guard Self.host === self, let web = Self.web else { return }
        web.underPageBackgroundColor = Self.underPageColor(effectiveAppearance)
        guard Self.pageLoaded else { return }
        // The card flips with this commit, the page a few frames later: keep the page clear (the card's
        // new colour shows) until it has the new theme, not an old-theme page in a new-theme card.
        Self.inflight += 1
        if web.alphaValue == 1 { Self.themeHold = true }
        web.alphaValue = 0
        web.callAsyncJavaScript("mochi.setTheme(theme, vars);", arguments: ["theme": Self.themeName(effectiveAppearance),
                                                                            "vars": Self.themeVars(effectiveAppearance, notes: Self.shown?.hasNotes == true)],
                                in: nil, in: .page) { _ in
            MainActor.assumeIsolated { Self.landed(web) }
        }
    }

    // MARK: Internals

    fileprivate static weak var host: MarkdownView?

    private static func themeName(_ a: NSAppearance) -> String { DT.isDark(a) ? "dark" : "light" }

    /// The card's colour for `a` (the new look: the sheet's own, which the panel stands on), resolved now (WKWebView keeps the colour it was given, so a dynamic one
    /// would stay in the theme it was created in).
    private static func underPageColor(_ a: NSAppearance) -> NSColor {
        let ground = DT.look(DT.panel, DT.sheet)
        var c = ground
        a.performAsCurrentDrawingAppearance { c = NSColor(cgColor: ground.cgColor) ?? ground }
        return c
    }

    /// One render or theme change reached the page; the last one shows it.
    private static func landed(_ web: WKWebView) {
        inflight = max(0, inflight - 1)
        guard inflight == 0, web.alphaValue < 1 else { return }
        web.alphaValue = 1
        // Fades in only from clear (first render, or after a re-attach); a theme change shows at once.
        if !themeHold { MMotion.appear(web) }
        themeHold = false
    }

    /// The web view went clear for a theme change (shown again at once, not faded).
    private static var themeHold = false

    /// The page's CSS variables, from DesignTokens (docs/DESIGN.md 6.9): colours resolved for `a`, the
    /// type scale at the current interface text size. markdown.css only keeps fallbacks.
    /// `notes`: the document has some, so the painted paper they stand on goes along.
    static func themeVars(_ a: NSAppearance, notes: Bool = false) -> [String: String] {
        var vars: [String: String] = [:]
        let ansi = DT.terminalTheme(for: a)
        a.performAsCurrentDrawingAppearance {
            func css(_ c: NSColor) -> String {
                guard let s = c.usingColorSpace(.sRGB) else { return "transparent" }
                return String(format: "rgba(%d, %d, %d, %.3f)", Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()),
                              Int((s.blueComponent * 255).rounded()), s.alphaComponent)
            }
            var colours: [String: NSColor] = [
                "bg": DT.bg, "panel": DT.panel, "raised": DT.raised, "deep": DT.deepest, "line": DT.line, "line2": DT.line2,
                "text": DT.text, "text2": DT.textSecondary, "muted": DT.muted, "link": DT.link, "accent": DT.accent,
                "accent-wash": DT.accentWash, "ink": DT.primaryBg, "paper": DT.primaryFg, "hover": DT.hover, "wash": DT.wash,
                "on-accent": DT.knob, "selection": ansi.selection,
                "k": ansi.ansi[5], "s": ansi.ansi[2], "n": ansi.ansi[3], "c": DT.muted, "f": ansi.ansi[4], "t": ansi.ansi[6], "a": ansi.ansi[1],
            ]
            if Look.akari { colours.merge(PreviewInk.colours(dark: DT.isDark(a))) { $1 } }
            for (k, c) in colours { vars["--" + k] = css(c) }
        }
        let sizes: [String: DT.TextStyle] = ["caption": .caption, "footnote": .footnote, "body": .body, "headline": .headline,
                                             "title": .title, "mono": .mono, "mono-caption": .monoCaption]
        for (k, style) in sizes { vars["--fs-" + k] = "\(Int(DT.font(style).pointSize.rounded()))px" }
        if Look.akari {
            vars.merge(PreviewInk.sizes) { $1 }
            if notes { vars["--paper-note"] = PreviewInk.notePaper(dark: DT.isDark(a)) }
        }
        return vars
    }

    /// Resources/ holding Markdown/index.html: the app bundle's, else the repo's above a `swift build`
    /// binary (like DT.registerFonts), else the repo this file was compiled from (a debug binary built
    /// with --scratch-path somewhere else).
    static let resourcesFolder: URL? = {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL { candidates.append(res) }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Resources"))
            dir.deleteLastPathComponent()
        }
        if Bundle.main.bundleIdentifier == nil {
            candidates.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources"))
        }
        guard let found = candidates.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("Markdown/index.html").path) })
        else { return nil }
        // The web content process's sandbox checks real paths: hand it no symlinks (/tmp, linked folders).
        guard let real = realpath(found.path, nil) else { return found }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true)
    }()

    private static func ensureWebView(appearance: NSAppearance) -> WKWebView? {
        if let web { return web }
        guard let res = resourcesFolder else { return nil }
        let co = MarkdownCoordinator()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()          // nothing written to disk
        config.setURLSchemeHandler(co, forURLScheme: MarkdownCoordinator.scheme)
        config.setURLSchemeHandler(co.webImages, forURLScheme: WebImages.scheme)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        config.suppressesIncrementalRendering = true
        if Look.akari {
            // Before the page reads its own files: akari.css and render.js go by it.
            config.userContentController.addUserScript(WKUserScript(source: "document.documentElement.setAttribute('data-look', 'akari')",
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let w = WKWebView(frame: .zero, configuration: config)
        w.navigationDelegate = co
        w.allowsBackForwardNavigationGestures = false
        w.allowsMagnification = false
        w.underPageBackgroundColor = underPageColor(appearance)
        // The new look: the paper shows through whatever the page hasn't painted yet, instead of WebKit's own white or grey.
        if Look.akari, w.responds(to: Selector(("_setDrawsBackground:"))) { w.setValue(false, forKey: "drawsBackground") }
        w.alphaValue = 0                                      // until the first render, no white flash
        let page = res.appendingPathComponent("Markdown/index.html")
        co.pageURL = page
        w.loadFileURL(page, allowingReadAccessTo: res)
        web = w
        coordinator = co
        pageLoaded = false
        return w
    }

    fileprivate static func pageDidLoad() {
        pageLoaded = true
        if let r = pending ?? shown {
            pending = nil
            render(r)
        }
    }

    fileprivate static func contentProcessDied() {
        guard let w = web, let page = coordinator?.pageURL, let res = resourcesFolder else { return }
        pageLoaded = false
        if var r = shown { r.keepScroll = false; pending = r }
        w.loadFileURL(page, allowingReadAccessTo: res)
    }

    private static func render(_ r: Render) {
        guard let web else { return }
        if shown?.file != r.file { blockedImages = [] }
        shown = r
        if grant?.file != r.file { grant = nil }
        var images: Any = NSNull()
        if let grant { if let only = grant.only { images = Array(only) } else { images = true } }
        coordinator?.currentFile = r.file.standardizedFileURL
        var restoreY = -1.0
        if let i = savedScroll.firstIndex(where: { $0.file == r.file }) {
            if r.keepScroll || r.restores { restoreY = savedScroll[i].y }
            savedScroll.remove(at: i)
        }
        let appearance = host?.effectiveAppearance ?? NSApp.effectiveAppearance
        inflight += 1
        web.callAsyncJavaScript("mochi.setTheme(theme, vars); return mochi.render(src, base, keep, y, images);",
                                arguments: ["theme": themeName(appearance), "vars": themeVars(appearance, notes: r.hasNotes), "src": r.markdown,
                                            "base": MarkdownCoordinator.docURL(forFolder: r.file.deletingLastPathComponent()),
                                            "keep": r.keepScroll, "y": restoreY, "images": images],
                                in: nil, in: .page) { result in
            MainActor.assumeIsolated {
                if shown?.file == r.file { blockedImages = (try? result.get()) as? [String] ?? [] }
                landed(web)
                host?.removePoster(after: DT.Motion.slide)   // the web view fades in over it
                host?.onRendered?()
            }
        }
    }
}

/// Navigation policy (no in-app navigation ever) and the `mochi-doc:` scheme for relative resources.
@MainActor
final class MarkdownCoordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    static let scheme = "mochi-doc"
    let webImages = WebImages()
    var pageURL: URL?
    var currentFile: URL?

    /// `mochi-doc:///abs/folder/` for a folder.
    static func docURL(forFolder folder: URL) -> String {
        let s = URL(fileURLWithPath: folder.path, isDirectory: true).absoluteString   // file:///abs/folder/
        return scheme + s.dropFirst("file".count)
    }

    /// The local file a `mochi-doc:` (or `file:`) URL points at.
    static func fileURL(for url: URL) -> URL? {
        guard url.scheme == scheme || url.isFileURL else { return nil }
        let path = url.path
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        // Only Mochi's own page ever loads in the web view.
        if let pageURL, url.isFileURL, url.standardizedFileURL.path == pageURL.standardizedFileURL.path {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        // A click opens things; anything the page does by itself (meta refresh, scripts) doesn't.
        guard action.navigationType == .linkActivated else { return }
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            OpenRouter.open(.web(url))
        case Self.scheme, "file":
            guard let file = Self.fileURL(for: url) else { return }
            // A link back into this same document (e.g. "README.md#usage"): the page handles "#x".
            if file.standardizedFileURL == currentFile, url.fragment != nil { return }
            OpenRouter.open(.file(file, line: nil))
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MarkdownView.pageDidLoad()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MarkdownView.contentProcessDied()
    }

    // MARK: WKURLSchemeHandler: relative images (and media) from the document's folder.

    private static let maxBytes = 64 << 20

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = Self.fileURL(for: url) else {
            task.didFailWithError(URLError(.badURL)); return
        }
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= Self.maxBytes,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": mime, "Content-Length": "\(data.count)",
                                                      "Cache-Control": "no-cache"])!
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// Serves `mochi-img://web/?u=<https URL>` to the Markdown page: the only way anything from the web reaches it, and
/// only for images the reader asked for (`MarkdownView.mayLoadWebImage`, asked again for every request). A plain GET:
/// https all the way through redirects, no cookies, credentials, referrer or disk cache, and only image data back.
@MainActor
final class WebImages: NSObject, WKURLSchemeHandler, URLSessionDataDelegate {
    nonisolated static let scheme = "mochi-img"
    private static let maxBytes = 32 << 20
    private static let timeout: TimeInterval = 20

    private struct Load { let page: WKURLSchemeTask; var bytes = 0 }
    private var loads: [Int: Load] = [:]
    private var session: URLSession?

    /// The https URL a page request stands for; nil for anything else.
    nonisolated static func target(of url: URL) -> (url: URL, text: String)? {
        guard url.scheme == scheme, let u = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "u" })?.value,
              let target = URL(string: u), isAllowed(target) else { return nil }
        return (target, u)
    }

    nonisolated static func isAllowed(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    nonisolated static func isImage(mime: String?) -> Bool {
        guard let m = mime?.lowercased() else { return false }
        return m.hasPrefix("image/") || m == "application/octet-stream" || m == "binary/octet-stream"   // some hosts don't say
    }

    private func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        // In memory, for as long as the page lives: a live reload of the document doesn't fetch its images again.
        c.urlCache = URLCache(memoryCapacity: Self.maxBytes, diskCapacity: 0)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = Self.timeout
        c.httpAdditionalHeaders = ["User-Agent": "Luar", "Accept": "image/*"]
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }

    /// The page is going away: nothing more is fetched or answered.
    func stop() {
        loads = [:]
        session?.invalidateAndCancel()
        session = nil
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let target = Self.target(of: url), MarkdownView.mayLoadWebImage(target.text) else {
            task.didFailWithError(URLError(.noPermissionsToReadFile)); return
        }
        let s = session ?? makeSession()
        session = s
        let t = s.dataTask(with: target.url)
        loads[t.taskIdentifier] = Load(page: task)
        t.resume()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        guard let id = loads.first(where: { $0.value.page === task })?.key else { return }
        loads[id] = nil   // the page must not be answered any more
        session?.getAllTasks { all in all.first { $0.taskIdentifier == id }?.cancel() }
    }

    private func fail(_ id: Int, _ error: Error) { loads.removeValue(forKey: id)?.page.didFailWithError(error) }

    // MARK: URLSession (its delegate queue is the main queue)

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Self.isAllowed(url) else { completionHandler(nil); return }
        completionHandler(URLRequest(url: url))   // a fresh request: no referrer
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                                completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // The site proves who it is; Mochi never signs in to it.
        let serverTrust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(serverTrust ? .performDefaultHandling : .rejectProtectionSpace, nil)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier, status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let mime = response.mimeType, length = response.expectedContentLength
        let ok = MainActor.assumeIsolated { () -> Bool in
            guard let page = loads[id]?.page, let url = page.request.url, (200..<300).contains(status), Self.isImage(mime: mime),
                  length <= Int64(Self.maxBytes),
                  let head = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": mime ?? "", "Cache-Control": "no-store"]) else {
                fail(id, URLError(.cannotDecodeContentData))
                return false
            }
            page.didReceive(head)
            return true
        }
        completionHandler(ok ? .allow : .cancel)
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        let tooBig = MainActor.assumeIsolated { () -> Bool in
            guard var load = loads[id] else { return false }
            load.bytes += data.count
            loads[id] = load
            if load.bytes > Self.maxBytes { fail(id, URLError(.dataLengthExceedsMaximum)); return true }
            load.page.didReceive(data)
            return false
        }
        if tooBig { dataTask.cancel() }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        MainActor.assumeIsolated {
            if let error { fail(id, error) } else { loads.removeValue(forKey: id)?.page.didFinish() }
        }
    }
}
