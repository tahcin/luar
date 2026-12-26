import AppKit

// "Report a problem": GitHub's own form, in the browser, with two lines filled in. The question before it shows exactly
// those two lines, because that is everything the app gives away. Nothing is sent until the person sends the form.
@MainActor enum ReportProblem {
    static var isPossible: Bool { PublicHome.isKnown }

    /// The version, and the Mac it runs on.
    static var facts: (app: String, system: String) {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let chip = "Apple silicon"
        #else
        let chip = "Intel"
        #endif
        return ("\(AppName.shown) \(Release.name)", "macOS \(v.majorVersion).\(v.minorVersion)\(v.patchVersion > 0 ? ".\(v.patchVersion)" : ""), \(chip)")
    }

    /// `app` and `system` are the names of the two fields in .github/ISSUE_TEMPLATE/problem.yml.
    static func form(app: String, system: String) -> URL? {
        guard isPossible, var c = URLComponents(string: "https://github.com/\(PublicHome.address)/issues/new") else { return nil }
        c.queryItems = [.init(name: "template", value: "problem.yml"), .init(name: "app", value: app), .init(name: "system", value: system)]
        // "+" means a space in a query and URLComponents leaves it alone.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }

    static var question: Question {
        let f = facts
        return Question(title: "Report a problem", message: "This opens a form on GitHub, where everybody can read what you write. It already says this, and nothing else:\n\n\(f.app)\n\(f.system)",
                        yes: "Open the form", destroys: false)
    }

    static func ask(from view: NSView? = nil) {
        let f = facts
        guard let url = form(app: f.app, system: f.system) else { return }
        Ask.show(question, from: view) { _ in PublicHome.open(url) }
    }
}
