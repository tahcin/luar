#if DEBUG
import AppKit

/// `--component-png news <folder> --check`: which versions are newer, when it asks and looks, and what leaves this Mac.
/// `--component-png news <file.png> --show ask|new|updated|report|settings|advanced [--light]`: how it looks. Nothing here goes online.
@MainActor enum NewsPreview {
    private static var failed = 0
    private static func check(_ name: String, _ ok: Bool, _ more: @autoclosure () -> String = "") {
        print("\(ok ? "PASS" : "FAIL")  \(name)\(ok ? "" : "  " + more())")
        if !ok { failed += 1 }
    }

    static func run(to path: String, _ args: [String]) {
        NSApplication.shared.setActivationPolicy(.accessory)
        DT.registerFonts()
        if args.contains("--check") { checks(); print(failed == 0 ? "all fine" : "\(failed) failed"); exit(failed == 0 ? 0 : 1) }
        let dark = !args.contains("--light"), what = args.firstIndex(of: "--show").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "ask"
        PublicHome.staged = "example/luar"
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let stage = OverlaySheet.Stage(size: NSSize(width: 1000, height: 700), dark: dark)
        switch what {
        case "updated": Toasts.show(AfterUpdate.notice(Story.versions.first?.number ?? "") {}, in: stage.window)
        case "new": Toasts.show(UpdateNotice.line(Release("v0.0.2-beta.1")!) {}, in: stage.window)
        case "report": Ask.show(ReportProblem.question, from: nil, in: stage.window) { _ in }
        case "settings", "advanced":
            let sheet = SettingsPreview.open(on: stage, what == "settings" ? .general : .advanced)
            stage.wait(0.6)
            sheet.scroll(to: 4000)
            stage.wait(0.4)
            withExtendedLifetime(sheet) { stage.capture(path) }
            exit(0)
        default: Toasts.show(UpdateNotice.question {}, in: stage.window)
        }
        stage.wait(0.9)
        stage.capture(path)
        exit(0)
    }

    private static func checks() {
        let order = ["v0.0.1-alpha", "v0.0.1-beta", "v0.0.1-beta.1", "v0.0.1-beta.2", "v0.0.1-beta.11", "v0.0.1-rc.1", "v0.0.1", "v0.0.2-beta.1", "v0.0.2", "v0.0.10", "v0.1.0", "v1.0.0"].compactMap(Release.init)
        check("versions in their order", order.count == 12 && zip(order, order.dropFirst()).allSatisfy { $0 < $1 && !($1 < $0) })
        check("nothing else is a version", ["", "1.0", "v1", "latest", "v1.2.3/../x", "v1.2.3-", "v1.2.3 ", "v1.2.3-a..b", "v1.2.3\n", "v" + String(repeating: "1", count: 9) + ".0.0"].allSatisfy { Release($0) == nil })
        check("read by a person", Release("v0.0.1-beta.1")?.words == "0.0.1 beta 1" && Release("1.2.0")?.words == "1.2.0")

        let mine = Release("v0.0.1-beta.1")!
        func found(_ s: String) -> String? { UpdateNotice.newest(in: Data(s.utf8), than: mine) }
        check("the newest one, whatever the order", found(#"[{"tag_name":"v0.0.1-beta.2"},{"tag_name":"v0.0.3"},{"tag_name":"v0.0.2"}]"#) == "v0.0.3")
        check("drafts and strange tags are left out", found(#"[{"tag_name":"v9.0.0","draft":true},{"tag_name":"nightly"},{"tag_name":"v8.0.0/../../evil"},{"name":"v7.0.0"},{"tag_name":5}]"#) == nil)
        check("this one and older ones are no news", found(#"[{"tag_name":"v0.0.1-beta.1"},{"tag_name":"v0.0.1-alpha"}]"#) == nil)
        check("an answer that isn't a list", [#"{"message":"Not Found"}"#, "", "<html>", "[]"].allSatisfy { found($0) == nil })

        let now = Date()
        check("once a day", UpdateNotice.isDue(last: nil, now: now) && !UpdateNotice.isDue(last: now.addingTimeInterval(-23 * 3600), now: now) && UpdateNotice.isDue(last: now.addingTimeInterval(-25 * 3600), now: now))
        check("a clock set back doesn't silence it", UpdateNotice.isDue(last: now.addingTimeInterval(40 * 86400), now: now))
        check("asked once, on the third day", !UpdateNotice.mayAsk(days: 1, asked: false, on: false) && UpdateNotice.mayAsk(days: 3, asked: false, on: false) && !UpdateNotice.mayAsk(days: 3, asked: true, on: false) && !UpdateNotice.mayAsk(days: 3, asked: false, on: true))
        check("off until somebody says yes", UserDefaults.standard.object(forKey: MochiSettings.Key.tellNewVersions.rawValue) != nil || !MochiSettings.tellNewVersions)

        PublicHome.staged = ""
        check("no address: nothing is there", !PublicHome.isKnown && PublicHome.releases == nil && ReportProblem.form(app: "a", system: "b") == nil && !ReportProblem.isPossible && UpdateNotice.found == nil)
        check("not in the menu or ⌘K either", Commands[.reportProblem].exists?(Commands.facts()) == false)
        PublicHome.staged = "evil.example/../x"
        check("a strange address is none", !PublicHome.isKnown)
        PublicHome.staged = "example/luar"
        let r = UpdateNotice.request(PublicHome.releases!)
        check("the request, whole", r.url?.absoluteString == "https://api.github.com/repos/example/luar/releases?per_page=10" && r.httpMethod == "GET" && r.httpBody == nil && !r.httpShouldHandleCookies
              && r.allHTTPHeaderFields == ["User-Agent": "Luar", "Accept": "application/vnd.github+json", "Accept-Language": "en"], "\(r.allHTTPHeaderFields ?? [:])")
        check("the page is made here, not taken from the answer", PublicHome.page(of: "v0.0.2")?.absoluteString == "https://github.com/example/luar/releases/tag/v0.0.2" && PublicHome.page(of: "../../x") == nil)
        let f = ReportProblem.facts, u = ReportProblem.form(app: "Luar 0.0.1 & +more", system: "macOS 14.5, Apple silicon")
        let q = u.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        check("the form, with two lines and the template", u?.host == "github.com" && u?.path == "/example/luar/issues/new" && q?.queryItems?.map(\.name) == ["template", "app", "system"]
              && q?.queryItems?.map(\.value) == ["problem.yml", "Luar 0.0.1 & +more", "macOS 14.5, Apple silicon"], u?.absoluteString ?? "nil")
        check("the question shows both lines as they are", ReportProblem.question.message.hasSuffix("\n\n\(f.app)\n\(f.system)"))
        let home = NSHomeDirectory(), user = NSUserName()
        check("no name or folder in them", ![f.app, f.system].contains { $0.contains(home) || $0.lowercased().contains(user.lowercased()) }, "\(f)")
        PublicHome.staged = nil
    }
}
#endif
