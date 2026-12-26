import Foundation

/// A compiled, read-only view of Claude Code's configuration across every account (spec 9a R11):
/// ~/.claude and ~/.claude-accounts/*, their .claude.json files, the plugins folders, and the
/// project folders listed in each .claude.json. Nothing here ever writes to a Claude file.
///
/// Parsed in the background when the Settings section is shown, cached until a stat of the files it
/// read (and the folders that hold them) says something changed.
struct ClaudeConfigItem {
    var title: String
    var detail = ""
    /// Show `detail` in SF Mono (paths, commands, rule lists).
    var monoDetail = false
    var tags: [String] = []
    /// The file Open in editor and Reveal in Finder act on. nil: nothing on disk (a built-in skill).
    var path: String?
    /// Usage count, when Claude Code tracks one.
    var count: Int?
}

struct ClaudeConfigGroup {
    var id: String
    var title: String
    var note = ""
    var items: [ClaudeConfigItem] = []
    var empty = "Nothing configured."
}

struct ClaudeConfigReport {
    var groups: [ClaudeConfigGroup] = []
    /// Short facts for the header ("2 accounts", "settings.json shared by symlink", …).
    var summary: [String] = []
    var readAt = Date()
    /// Every path whose mtime the cache compares (files read plus folders listed).
    var watched: [String] = []
    /// Project folders found in the accounts' .claude.json files that still exist.
    var projectCount = 0
}

enum ClaudeConfig {
    // MARK: Cache (main thread only)

    @MainActor private static var cached: (fingerprint: [String: Double], report: ClaudeConfigReport)?
    @MainActor private static var loading = false
    @MainActor private static var waiters: [@MainActor (ClaudeConfigReport) -> Void] = []

    /// The last report, whether or not it is still current: the Settings section paints with it on the first
    /// frame, then `load` confirms it (usually unchanged) or replaces it.
    @MainActor static var lastReport: ClaudeConfigReport? { cached?.report }

    /// The cached report if nothing changed since, else a fresh scan. Stat and scan both run off the
    /// main thread; `done` is called on the main thread.
    @MainActor static func load(accounts: [Account], done: @escaping @MainActor (ClaudeConfigReport) -> Void) {
        waiters.append(done)
        guard !loading else { return }
        loading = true
        let previous = cached
        let names = Dictionary(accounts.map { ($0.dir.path, AccountPrefs.displayName(for: $0)) }, uniquingKeysWith: { a, _ in a })
        DispatchQueue.global(qos: .utility).async {
            let report: ClaudeConfigReport
            let fp: [String: Double]
            if let previous, fingerprint(previous.report.watched) == previous.fingerprint {
                report = previous.report
                fp = previous.fingerprint
            } else {
                report = scan(accounts: accounts, names: names)
                fp = fingerprint(report.watched)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    cached = (fp, report)
                    loading = false
                    let w = waiters
                    waiters = []
                    for f in w { f(report) }
                }
            }
        }
    }

    /// mtime (or -1 when missing) of each path. stat follows symlinks, so a shared file's edits count.
    static func fingerprint(_ paths: [String]) -> [String: Double] {
        var out: [String: Double] = [:]
        for p in paths {
            var st = stat()
            out[p] = stat(p, &st) == 0 ? Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 : -1
        }
        return out
    }

    /// A settings file's contents. A project can put anything under that name: a device, a pipe, something endless.
    fileprivate static func small(_ path: String) -> Data? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 8 << 20 else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    // MARK: Scan

    private final class Scan {
        let fm = FileManager.default
        var watched = Set<String>()
        func watch(_ p: String) { watched.insert(p) }

        func exists(_ p: String) -> Bool { watch(p); return fm.fileExists(atPath: p) }

        func json(_ p: String) -> [String: Any]? {
            watch(p)
            guard let data = ClaudeConfig.small(p) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        func text(_ p: String) -> String? {
            watch(p)
            guard let data = ClaudeConfig.small(p) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }

        /// Sub-entries of a folder (not hidden), sorted. The folder is watched for adds/removes.
        func list(_ dir: String) -> [String] {
            watch(dir)
            return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }

        func isDir(_ p: String) -> Bool {
            var d: ObjCBool = false
            return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue
        }
    }

    /// `names`: account dir path → the name Mochi shows (AccountPrefs, read on the main thread).
    static func scan(accounts: [Account], names: [String: String]) -> ClaudeConfigReport {
        let s = Scan()
        let home = Paths.home.path
        var report = ClaudeConfigReport()
                func who(_ dirs: [String]) -> String { dirs.compactMap { names[$0] }.joined(separator: ", ") }

        // Per account: the .claude.json, symlinks, and the real files behind the shared paths.
        struct AccountData {
            var account: Account
            var config: [String: Any]
            var links: [(name: String, target: String)]
        }
        var data: [AccountData] = []
        for a in accounts {
            let cfg = s.json(a.configFile.path) ?? [:]
            var links: [(String, String)] = []
            for name in ["settings.json", "CLAUDE.md", "skills", "agents", "commands", "keybindings.json", "plugins"] {
                let p = a.dir.appendingPathComponent(name).path
                if let dest = try? s.fm.destinationOfSymbolicLink(atPath: p) {
                    let abs = dest.hasPrefix("/") ? dest : (a.dir.path as NSString).appendingPathComponent(dest)
                    links.append((name, (abs as NSString).standardizingPath))
                }
            }
            s.watch(a.dir.path)
            data.append(AccountData(account: a, config: cfg, links: links))
        }

        /// Groups the accounts' copies of one relative path by the real file behind it.
        func unique(_ rel: String) -> [(real: String, dirs: [String], linked: [String])] {
            var order: [String] = []
            var map: [String: (dirs: [String], linked: [String])] = [:]
            for d in data {
                let p = d.account.dir.appendingPathComponent(rel).path
                guard s.exists(p) else { continue }
                let real = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
                if map[real] == nil { order.append(real); map[real] = ([], []) }
                map[real]!.dirs.append(d.account.dir.path)
                if d.links.contains(where: { $0.name == rel.split(separator: "/").first.map(String.init) }) {
                    map[real]!.linked.append(d.account.dir.path)
                }
            }
            return order.map { ($0, map[$0]!.dirs, map[$0]!.linked) }
        }

        // Projects across accounts, from each .claude.json, that still exist on disk.
        var projectOrder: [String] = []
        var projectAccounts: [String: [String]] = [:]
        for d in data {
            for (p, _) in d.config["projects"] as? [String: Any] ?? [:] {
                if projectAccounts[p] == nil { projectOrder.append(p) }
                projectAccounts[p, default: []].append(d.account.dir.path)
            }
        }
        let projects = projectOrder.filter { $0 != home && s.isDir($0) }.sorted { tilde($0) < tilde($1) }

        // Effective user settings per account (one dictionary per real settings.json).
        let settingsFiles = unique("settings.json")
        var settingsByReal: [String: [String: Any]] = [:]
        for f in settingsFiles { settingsByReal[f.real] = s.json(f.real) ?? [:] }
        // Project settings files.
        var projectSettings: [(project: String, path: String, json: [String: Any])] = []
        for p in projects {
            for name in [".claude/settings.json", ".claude/settings.local.json"] {
                let path = (p as NSString).appendingPathComponent(name)
                if s.exists(path), let j = s.json(path) { projectSettings.append((p, path, j)) }
            }
        }
        func settingsLabel(_ f: (real: String, dirs: [String], linked: [String])) -> String {
            settingsFiles.count > 1 ? " (\(who(f.dirs)))" : ""
        }

        // ---- Accounts and sharing
        var accountsGroup = ClaudeConfigGroup(id: "accounts", title: "Accounts",
                                              note: "Each account is a Claude Code config folder. Files shared by symlink are one file used by several accounts.")
        for d in data {
            var lines = [tilde(d.account.dir.path) + (d.account.email.isEmpty ? "" : "  ·  " + d.account.email)]
            for l in d.links { lines.append("\(l.name) → \(tilde(l.target))") }
            var tags = [d.account.isPrimary ? "primary" : "account \(d.account.index)"]
            if !d.account.tier.isEmpty { tags.append(d.account.tier) }
            if !d.links.isEmpty { tags.append("\(d.links.count) shared by symlink") }
            accountsGroup.items.append(ClaudeConfigItem(title: names[d.account.dir.path] ?? d.account.name, detail: lines.joined(separator: "\n"),
                                                        monoDetail: false, tags: tags, path: d.account.configFile.path))
        }
        report.groups.append(accountsGroup)

        // ---- settings.json
        var settingsGroup = ClaudeConfigGroup(id: "settings", title: "settings.json",
                                              empty: "No settings.json in any account.")
        for f in settingsFiles {
            let users = who(f.dirs)
            var detail = "Used by \(users)"
            if !f.linked.isEmpty { detail += " (\(who(f.linked)) through a symlink)" }
            settingsGroup.items.append(ClaudeConfigItem(title: tilde(f.real), detail: detail, monoDetail: false,
                                                        tags: [fileFacts(f.real)], path: f.real))
        }
        for ps in projectSettings {
            settingsGroup.items.append(ClaudeConfigItem(title: tilde(ps.path), detail: "Project settings for \(tilde(ps.project))",
                                                        tags: [fileFacts(ps.path)], path: ps.path))
        }
        report.groups.append(settingsGroup)

        // ---- Model, status line and other defaults
        var defaults = ClaudeConfigGroup(id: "defaults", title: "Model, status line and defaults",
                                         empty: "Nothing set; Claude Code uses its defaults.")
        for f in settingsFiles {
            let j = settingsByReal[f.real] ?? [:]
            let suffix = settingsLabel(f)
            let model = (j["model"] as? String) ?? ((j["env"] as? [String: Any])?["ANTHROPIC_MODEL"] as? String)
            var modelDetail = model ?? "Not set (Claude Code's default for the plan)"
            if let ms = j["modelSettings"] as? [String: Any] {
                let efforts = ms.compactMap { k, v -> String? in
                    (v as? [String: Any])?["effortLevel"].map { "\(k): effort \($0)" }
                }.sorted()
                if !efforts.isEmpty { modelDetail += "\n" + efforts.joined(separator: "\n") }
            }
            defaults.items.append(ClaudeConfigItem(title: "Default model" + suffix, detail: modelDetail, monoDetail: model != nil,
                                                   path: f.real))
            if let sl = j["statusLine"] as? [String: Any] {
                let cmd = sl["command"] as? String ?? (sl["type"] as? String ?? "")
                defaults.items.append(ClaudeConfigItem(title: "Status line" + suffix, detail: cmd, monoDetail: true,
                                                       path: scriptPath(in: cmd) ?? f.real))
            } else {
                defaults.items.append(ClaudeConfigItem(title: "Status line" + suffix, detail: "Not set", path: f.real))
            }
            var other: [String] = []
            for key in ["theme", "editorMode", "outputStyle", "verbose", "includeCoAuthoredBy", "cleanupPeriodDays",
                        "skipDangerousModePermissionPrompt", "autoUpdates"] {
                if let v = j[key] { other.append("\(key): \(show(v))") }
            }
            if let voice = j["voice"] as? [String: Any], let on = voice["enabled"] { other.append("voice: \(show(on))") }
            if let env = j["env"] as? [String: Any], !env.isEmpty { other.append("env: " + env.keys.sorted().joined(separator: ", ")) }
            if !other.isEmpty {
                defaults.items.append(ClaudeConfigItem(title: "Other settings" + suffix, detail: other.joined(separator: "\n"),
                                                       monoDetail: true, path: f.real))
            }
        }
        report.groups.append(defaults)

        // ---- Permissions
        var perms = ClaudeConfigGroup(id: "permissions", title: "Permissions",
                                      empty: "No allow, ask or deny rules anywhere.")
        func addPermissions(_ j: [String: Any], label: String, path: String) {
            guard let p = j["permissions"] as? [String: Any] else { return }
            if let mode = p["defaultMode"] as? String {
                perms.items.append(ClaudeConfigItem(title: "Default mode · \(label)", detail: mode, monoDetail: true, path: path))
            }
            for kind in ["allow", "ask", "deny", "additionalDirectories"] {
                guard let rules = p[kind] as? [String], !rules.isEmpty else { continue }
                perms.items.append(ClaudeConfigItem(title: "\(kind) (\(rules.count)) · \(label)",
                                                    detail: clip(rules, 14), monoDetail: true,
                                                    tags: kind == "deny" ? ["deny"] : [], path: path))
            }
        }
        for f in settingsFiles { addPermissions(settingsByReal[f.real] ?? [:], label: "user" + settingsLabel(f), path: f.real) }
        for ps in projectSettings { addPermissions(ps.json, label: projectName(ps.project) + (ps.path.hasSuffix("local.json") ? " (local)" : ""), path: ps.path) }
        for d in data {
            for p in projects {
                guard let proj = (d.config["projects"] as? [String: Any])?[p] as? [String: Any],
                      let tools = proj["allowedTools"] as? [String], !tools.isEmpty else { continue }
                perms.items.append(ClaudeConfigItem(title: "allowedTools (\(tools.count)) · \(projectName(p))",
                                                    detail: clip(tools, 10), monoDetail: true,
                                                    tags: [names[d.account.dir.path] ?? d.account.name, ".claude.json"], path: d.account.configFile.path))
            }
        }
        report.groups.append(perms)

        // ---- Plugins (needed by hooks, MCP, skills, agents, commands)
        struct Plugin { var key: String; var installPath: String; var version: String; var scope: String; var installed: String; var dirs: [String] }
        var plugins: [Plugin] = []
        var pluginUsage: [String: Int] = [:]
        for d in data {
            for (k, v) in d.config["pluginUsage"] as? [String: Any] ?? [:] {
                pluginUsage[k, default: 0] += (v as? [String: Any])?["usageCount"] as? Int ?? 0
            }
        }
        for f in unique("plugins/installed_plugins.json") {
            for (key, v) in (s.json(f.real)?["plugins"] as? [String: Any]) ?? [:] {
                for e in v as? [[String: Any]] ?? [] {
                    let ip = e["installPath"] as? String ?? ""
                    // One row per plugin and version, even when each account has its own copy.
                    if let i = plugins.firstIndex(where: { $0.key == key && ($0.installPath == ip || $0.version == (e["version"] as? String ?? "")) }) {
                        plugins[i].dirs += f.dirs
                        continue
                    }
                    plugins.append(Plugin(key: key, installPath: ip, version: e["version"] as? String ?? "",
                                          scope: e["scope"] as? String ?? "", installed: String((e["installedAt"] as? String ?? "").prefix(10)),
                                          dirs: f.dirs))
                }
            }
        }
        plugins.sort { $0.key < $1.key }
        var enabled: [String: Bool] = [:]
        for f in settingsFiles {
            for (k, v) in settingsByReal[f.real]?["enabledPlugins"] as? [String: Any] ?? [:] { enabled[k] = (v as? Bool) ?? enabled[k] }
        }
        var pluginGroup = ClaudeConfigGroup(id: "plugins", title: "Plugins", empty: "No plugins installed.")
        for p in plugins {
            let manifest = (p.installPath as NSString).appendingPathComponent(".claude-plugin/plugin.json")
            let desc = (s.json(manifest)?["description"] as? String).map { short($0, 160) } ?? ""
            var tags = [enabled[p.key] == false ? "disabled" : (enabled[p.key] == true ? "enabled" : "installed")]
            if !p.version.isEmpty { tags.append("v" + p.version) }
            if !p.scope.isEmpty { tags.append(p.scope) }
            if accounts.count > 1 { tags.append(who(p.dirs)) }
            pluginGroup.items.append(ClaudeConfigItem(title: p.key, detail: desc.isEmpty ? tilde(p.installPath) : desc,
                                                      tags: tags, path: s.fm.fileExists(atPath: manifest) ? manifest : p.installPath,
                                                      count: pluginUsage[p.key]))
        }
        report.groups.append(pluginGroup)

        var markets = ClaudeConfigGroup(id: "marketplaces", title: "Marketplaces", empty: "No plugin marketplaces.")
        var seenMarkets = Set<String>()
        for f in unique("plugins/known_marketplaces.json") {
            for (name, v) in (s.json(f.real) ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard let m = v as? [String: Any], seenMarkets.insert(name).inserted else { continue }
                let src = m["source"] as? [String: Any] ?? [:]
                let origin = (src["url"] as? String) ?? (src["repo"] as? String).map { "github.com/" + $0 } ?? (src["source"] as? String ?? "")
                var tags: [String] = []
                if let u = m["lastUpdated"] as? String { tags.append("updated " + String(u.prefix(10))) }
                markets.items.append(ClaudeConfigItem(title: name, detail: origin, monoDetail: true, tags: tags,
                                                      path: m["installLocation"] as? String ?? f.real))
            }
        }
        report.groups.append(markets)

        // ---- Hooks
        var hooks = ClaudeConfigGroup(id: "hooks", title: "Hooks", empty: "No hooks.")
        func addHooks(_ j: [String: Any]?, source: String, path: String) {
            for (event, v) in (j?["hooks"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                for entry in v as? [[String: Any]] ?? [] {
                    let matcher = entry["matcher"] as? String
                    for h in entry["hooks"] as? [[String: Any]] ?? [] {
                        let cmd = h["command"] as? String ?? h["prompt"] as? String ?? (h["type"] as? String ?? "")
                        var tags = [source]
                        if let t = h["timeout"] { tags.append("timeout \(t)s") }
                        hooks.items.append(ClaudeConfigItem(title: event + (matcher.map { " · \($0)" } ?? ""), detail: cmd,
                                                            monoDetail: true, tags: tags, path: path))
                    }
                }
            }
        }
        for f in settingsFiles { addHooks(settingsByReal[f.real], source: "user" + settingsLabel(f), path: f.real) }
        for ps in projectSettings { addHooks(ps.json, source: projectName(ps.project), path: ps.path) }
        for p in plugins {
            let path = (p.installPath as NSString).appendingPathComponent("hooks/hooks.json")
            if s.exists(path) { addHooks(s.json(path), source: "plugin " + p.key, path: path) }
        }
        report.groups.append(hooks)

        // ---- CLAUDE.md
        var memory = ClaudeConfigGroup(id: "claudemd", title: "CLAUDE.md files",
                                       note: "Global instructions per account, then each project's.", empty: "No CLAUDE.md files.")
        for f in unique("CLAUDE.md") {
            var detail = "Global for \(who(f.dirs))"
            if !f.linked.isEmpty { detail += " (\(who(f.linked)) through a symlink)" }
            memory.items.append(ClaudeConfigItem(title: tilde(f.real), detail: detail + firstLine(s.text(f.real)),
                                                 tags: [fileFacts(f.real)], path: f.real))
        }
        for p in projects {
            for name in ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md"] {
                let path = (p as NSString).appendingPathComponent(name)
                guard s.exists(path) else { continue }
                memory.items.append(ClaudeConfigItem(title: tilde(path), detail: projectName(p) + firstLine(s.text(path)),
                                                     tags: [fileFacts(path)], path: path))
            }
        }
        report.groups.append(memory)

        // ---- MCP servers
        var mcp = ClaudeConfigGroup(id: "mcp", title: "MCP servers", empty: "No MCP servers configured.")
        func addServers(_ servers: [String: Any]?, scope: String, path: String) {
            for (name, v) in (servers ?? [:]).sorted(by: { $0.key < $1.key }) {
                let c = v as? [String: Any] ?? [:]
                let type = c["type"] as? String ?? (c["url"] != nil ? "http" : "stdio")
                let what: String
                if let url = c["url"] as? String { what = url }
                else { what = ([c["command"] as? String ?? ""] + (c["args"] as? [String] ?? [])).joined(separator: " ") }
                mcp.items.append(ClaudeConfigItem(title: name, detail: what, monoDetail: true, tags: [scope, type], path: path))
            }
        }
        for d in data {
            let cfg = d.account.configFile.path
            addServers(d.config["mcpServers"] as? [String: Any], scope: "global · \(names[d.account.dir.path] ?? d.account.name)", path: cfg)
            for (p, v) in (d.config["projects"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                addServers((v as? [String: Any])?["mcpServers"] as? [String: Any],
                           scope: "\(p == home ? "~" : projectName(p)) · \(names[d.account.dir.path] ?? d.account.name)", path: cfg)
            }
        }
        for p in projects {
            let path = (p as NSString).appendingPathComponent(".mcp.json")
            if s.exists(path) { addServers(s.json(path)?["mcpServers"] as? [String: Any], scope: projectName(p) + " · .mcp.json", path: path) }
        }
        for pl in plugins {
            let path = (pl.installPath as NSString).appendingPathComponent(".mcp.json")
            if s.exists(path) {
                let j = s.json(path)
                addServers((j?["mcpServers"] as? [String: Any]) ?? j, scope: "plugin " + pl.key, path: path)
            }
        }
        var connectors = Set<String>()
        for d in data { for c in d.config["claudeAiMcpEverConnected"] as? [String] ?? [] { connectors.insert(c) } }
        if !connectors.isEmpty {
            mcp.items.append(ClaudeConfigItem(title: "claude.ai connectors", detail: connectors.sorted().joined(separator: ", "),
                                              tags: ["from claude.ai"], path: nil))
        }
        report.groups.append(mcp)

        // ---- Skills
        var usage: [String: Int] = [:]
        for d in data {
            for (k, v) in d.config["skillUsage"] as? [String: Any] ?? [:] {
                usage[k, default: 0] += (v as? [String: Any])?["usageCount"] as? Int ?? 0
            }
        }
        var usedKeys = Set<String>()
        func count(_ candidates: [String]) -> Int? {
            // A usage key counts for one skill only (a user skill and a synced one can share a name).
            let hits = candidates.filter { usage[$0] != nil && !usedKeys.contains($0) }
            usedKeys.formUnion(hits)
            return hits.isEmpty ? nil : hits.reduce(0) { $0 + usage[$1]! }
        }
        var skills = ClaudeConfigGroup(id: "skills", title: "Skills",
                                       note: "Usage counts are Claude Code's own (skillUsage in each .claude.json), summed across accounts.",
                                       empty: "No skills.")
        var skillItems: [ClaudeConfigItem] = []
        var seenSkill = Set<String>()
        func addSkill(_ dir: String, source: String, keys: (String) -> [String]) {
            let file = (dir as NSString).appendingPathComponent("SKILL.md")
            guard s.exists(file) else { return }
            let fm = frontMatter(s.text(file))
            let name = fm["name"] ?? (dir as NSString).lastPathComponent
            guard seenSkill.insert(source + "|" + name).inserted else { return }
            skillItems.append(ClaudeConfigItem(title: name, detail: short(fm["description"] ?? ""),
                                               tags: [source], path: file, count: count(keys(name))))
        }
        for f in unique("skills") {
            for e in s.list(f.real) where e != "synced" {
                addSkill((f.real as NSString).appendingPathComponent(e), source: "user") { [$0] }
            }
            let synced = (f.real as NSString).appendingPathComponent("synced")
            for bucket in s.list(synced) {
                for e in s.list((synced as NSString).appendingPathComponent(bucket)) {
                    addSkill(((synced as NSString).appendingPathComponent(bucket) as NSString).appendingPathComponent(e),
                             source: "synced from claude.ai") { ["anthropic-skills:" + $0, $0] }
                }
            }
        }
        for p in plugins {
            let short = String(p.key.split(separator: "@").first ?? Substring(p.key))
            let dir = (p.installPath as NSString).appendingPathComponent("skills")
            for e in s.list(dir) { addSkill((dir as NSString).appendingPathComponent(e), source: "plugin " + short) { ["\(short):\($0)", $0] } }
        }
        for p in projects {
            let dir = (p as NSString).appendingPathComponent(".claude/skills")
            for e in s.list(dir) { addSkill((dir as NSString).appendingPathComponent(e), source: projectName(p)) { [$0] } }
        }
        skillItems.sort { ($0.count ?? -1, $1.title) > ($1.count ?? -1, $0.title) }
        skills.items = skillItems
        report.groups.append(skills)

        let unmatched = usage.keys.filter { !usedKeys.contains($0) }.sorted { (usage[$0]!, $1) > (usage[$1]!, $0) }
        if !unmatched.isEmpty {
            var other = ClaudeConfigGroup(id: "skills-other", title: "Other skills used",
                                          note: "Skills Claude Code counted that aren't in a skills folder: built in, from a plugin or connector, or since removed.")
            other.items = unmatched.map { ClaudeConfigItem(title: $0, tags: ["not on disk"], path: nil, count: usage[$0]) }
            report.groups.append(other)
        }

        // ---- Agents and commands
        func markdownFiles(_ dir: String, recursive: Bool) -> [String] {
            var out: [String] = []
            for e in s.list(dir) {
                let p = (dir as NSString).appendingPathComponent(e)
                if e.hasSuffix(".md") { out.append(p) } else if recursive, s.isDir(p) { out += markdownFiles(p, recursive: true) }
            }
            return out
        }
        var agents = ClaudeConfigGroup(id: "agents", title: "Agents", empty: "No custom agents.")
        var commands = ClaudeConfigGroup(id: "commands", title: "Commands", empty: "No custom slash commands.")
        func addAgents(_ dir: String, source: String) {
            for f in markdownFiles(dir, recursive: false) {
                let fm = frontMatter(s.text(f))
                var tags = [source]
                if let m = fm["model"] { tags.append(m) }
                agents.items.append(ClaudeConfigItem(title: fm["name"] ?? ((f as NSString).lastPathComponent as NSString).deletingPathExtension,
                                                     detail: short(fm["description"] ?? ""), tags: tags, path: f))
            }
        }
        func addCommands(_ dir: String, source: String, prefix: String = "") {
            for f in markdownFiles(dir, recursive: true) {
                let rel = String(f.dropFirst(dir.count + 1).dropLast(3)).replacingOccurrences(of: "/", with: ":")
                let fm = frontMatter(s.text(f))
                commands.items.append(ClaudeConfigItem(title: "/" + prefix + rel, detail: short(fm["description"] ?? ""),
                                                       tags: [source], path: f))
            }
        }
        for f in unique("agents") { addAgents(f.real, source: "user") }
        for f in unique("commands") { addCommands(f.real, source: "user") }
        for p in plugins {
            let short = String(p.key.split(separator: "@").first ?? Substring(p.key))
            addAgents((p.installPath as NSString).appendingPathComponent("agents"), source: "plugin " + short)
            addCommands((p.installPath as NSString).appendingPathComponent("commands"), source: "plugin " + short, prefix: short + ":")
        }
        for p in projects {
            addAgents((p as NSString).appendingPathComponent(".claude/agents"), source: projectName(p))
            addCommands((p as NSString).appendingPathComponent(".claude/commands"), source: projectName(p))
        }
        report.groups.append(agents)
        report.groups.append(commands)

        // ---- Keybindings
        var keys = ClaudeConfigGroup(id: "keybindings", title: "Keybindings", empty: "No keybindings.json; Claude Code's defaults apply.")
        for f in unique("keybindings.json") {
            var n = 0
            if let data = ClaudeConfig.small(f.real), let j = try? JSONSerialization.jsonObject(with: data) {
                if let a = j as? [Any] { n = a.count } else if let d = j as? [String: Any] { n = (d["bindings"] as? [Any])?.count ?? d.count }
            }
            keys.items.append(ClaudeConfigItem(title: tilde(f.real), detail: "\(n) binding\(n == 1 ? "" : "s") · \(who(f.dirs))",
                                               tags: [fileFacts(f.real)], path: f.real))
        }
        report.groups.append(keys)

        // ---- Summary
        report.summary.append("\(accounts.count) account\(accounts.count == 1 ? "" : "s")")
        if let shared = settingsFiles.first(where: { $0.dirs.count > 1 }) {
            report.summary.append("settings.json shared by \(shared.dirs.count) accounts")
        }
        report.summary.append("\(skillItems.count) skills")
        report.summary.append("\(plugins.count) plugin\(plugins.count == 1 ? "" : "s")")
        let servers = mcp.items.filter { $0.path != nil }.count
        report.summary.append("\(servers) MCP server\(servers == 1 ? "" : "s")")
        report.summary.append("\(hooks.items.count) hook\(hooks.items.count == 1 ? "" : "s")")

        // Watch every file an item points at too, so edits to a SKILL.md or hook script refresh.
        for g in report.groups { for i in g.items { if let p = i.path { s.watch(p) } } }
        report.watched = s.watched.sorted()
        report.projectCount = projects.count
        report.readAt = Date()
        return report
    }

    // MARK: Helpers

    static func tilde(_ p: String) -> String {
        let home = Paths.home.path
        return p == home ? "~" : (p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p)
    }

    private static func projectName(_ p: String) -> String { (p as NSString).lastPathComponent }

    /// At most `max` characters, cut at a word boundary with an ellipsis.
    static func short(_ text: String, _ max: Int = 180) -> String {
        guard text.count > max else { return text }
        let cut = text.prefix(max)
        let end = cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<end]).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:")) + "…"
    }

    /// A JSON value for display: booleans as true/false rather than NSNumber's 1/0.
    private static func show(_ v: Any) -> String {
        if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        return "\(v)"
    }

    private static func clip(_ lines: [String], _ max: Int) -> String {
        lines.count <= max ? lines.joined(separator: "\n") : (lines.prefix(max) + ["… \(lines.count - max) more"]).joined(separator: "\n")
    }

    /// "2.1 KB · 14 Oct".
    private static func fileFacts(_ p: String) -> String {
        guard let a = try? FileManager.default.attributesOfItem(atPath: p) else { return "" }
        let size = (a[.size] as? NSNumber)?.int64Value ?? 0
        let s = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        guard let m = a[.modificationDate] as? Date else { return s }
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return "\(s) · \(f.string(from: m))"
    }

    /// "\n" + the first line of prose (skipping front matter and headings), or "".
    private static func firstLine(_ text: String?) -> String {
        guard let text else { return "" }
        var inFront = false
        for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if i == 0 && l == "---" { inFront = true; continue }
            if inFront { if l == "---" { inFront = false }; continue }
            if l.isEmpty || l.hasPrefix("#") { continue }
            let clean = l.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "-* "))
            return "\n" + short(clean, 160)
        }
        return ""
    }

    /// Simple `key: value` pairs from a leading `---` block (single-line values only).
    private static func frontMatter(_ text: String?) -> [String: String] {
        guard let text, text.hasPrefix("---") else { return [:] }
        var out: [String: String] = [:]
        for raw in text.split(separator: "\n").dropFirst() {
            let l = String(raw)
            if l.trimmingCharacters(in: .whitespaces) == "---" { break }
            guard !l.hasPrefix(" "), let colon = l.firstIndex(of: ":") else { continue }
            let k = String(l[..<colon]).trimmingCharacters(in: .whitespaces)
            var v = String(l[l.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) { v = String(v.dropFirst().dropLast()) }
            if !v.isEmpty, v != "|", v != ">" { out[k] = v }
        }
        return out
    }

    /// The script a status line command runs ("bash ~/.claude/statusline-command.sh" → its path).
    private static func scriptPath(in command: String) -> String? {
        for token in command.split(separator: " ").reversed() {
            var t = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if t.hasPrefix("~/") { t = Paths.home.path + t.dropFirst(1) }
            t = t.replacingOccurrences(of: "$HOME", with: Paths.home.path)
            if t.hasPrefix("/"), FileManager.default.fileExists(atPath: t) { return t }
        }
        return nil
    }
}
