import Foundation

// A test copy (Luar Preview, `--debug-control`, a dev binary) works on the person's real Claude accounts: there is
// only one set of them. So whatever would change or remove an account's own files is the installed app's alone, and is
// refused here, where the deed is done, whatever button, shortcut, menu or debug command asked for it.
//
// Who asks:
//   AccountRemoval.check        the account folder that would go to the Trash
//   AccountFolder               the new account's folder, and the `claude-add` command that makes one
//   NewProject.make             a project made inside an account folder (one in ~/.claude-accounts would be an account)
//   GitWorktree.create, remove  a worktree there; `git worktree remove`, `prune` and deleting its branch elsewhere
//   Git.run, ShipGit.run        every git command that writes, in a repository in there
//   Git.discard, Git.apply      a change thrown away in a file an account links to
//   ChangesWork, ChangesMerge   discarding, settling, finishing and stopping a merge that would touch such a file
//   DiffPage, TurnChanges       a file moved to the Trash or written back (Undo turn, Put back)
//
// Not stopped, because it is not this app that does it: Claude itself, running in a session, writes its transcripts,
// settings and logins as it does in any terminal.
enum RealData {
    enum Act: CaseIterable {
        case removeAccount, addAccount, removeWorktree, changeFile, changeRepository

        /// Why it doesn't happen here, in one sentence.
        var why: String {
            let copy = "this is a test copy working on your real accounts."
            switch self {
            case .removeAccount: return "Only the installed app can remove an account: " + copy
            case .addAccount: return "Only the installed app can add an account: " + copy
            case .removeWorktree: return "This is a test copy, so it only removes worktrees it made itself."
            case .changeFile: return "Only the installed app changes files in your Claude account folders: " + copy
            case .changeRepository: return "Only the installed app runs git changes in your Claude account folders: " + copy
            }
        }
    }

    /// The checks put a made-up home here, and do the deeds for real in it.
    nonisolated(unsafe) static var home = Paths.home.path

    /// nil: go ahead. Otherwise the sentence to show, and nothing may be done.
    static func refusal(_ act: Act, at path: String, installed: Bool = AppCopy.isInstalled, home: String = RealData.home) -> String? {
        installed || !holds(path, home: home) ? nil : act.why
    }

    /// Whether `path` is, or would be, in an account's folder or beside it: anything in the home folder whose name
    /// starts with `.claude` (`.claude`, `.claude.json`, `.claude-accounts`, `.claude-switch.zsh`…), by the name given
    /// or by where its links lead, and whatever a link inside an account folder leads to (a settings.json kept with
    /// the dotfiles).
    static func holds(_ path: String, home: String = RealData.home) -> Bool {
        let given = URL(fileURLWithPath: path).standardized.path
        let names = Set([given, real(given)].map(key))
        let homes = Set([home, real(home)].map { key($0) + "/.claude" })
        if names.contains(where: { n in homes.contains { n.hasPrefix($0) } }) { return true }
        return linked(home).contains { t in names.contains { $0 == t || $0.hasPrefix(t + "/") } }
    }

    /// Where the links right inside the account folders lead.
    private static func linked(_ home: String) -> Set<String> {
        let fm = FileManager.default, accounts = home + "/.claude-accounts"
        let folders = [home + "/.claude", accounts] + ((try? fm.contentsOfDirectory(atPath: accounts)) ?? []).map { accounts + "/" + $0 }
        var out = Set<String>()
        for dir in folders {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                let at = dir + "/" + name
                if (try? fm.destinationOfSymbolicLink(atPath: at)) != nil { out.insert(key(real(at))) }
            }
        }
        return out
    }

    /// Macs' disks don't tell upper from lower case.
    private static func key(_ path: String) -> String { path.lowercased() }

    /// The path with every link on the way followed. What doesn't exist yet keeps its name under the folder that does.
    private static func real(_ path: String) -> String {
        var rest: [String] = [], at = path
        while at.count > 1 {
            if let r = realpath(at, nil) {
                defer { free(r) }
                return ([String(cString: r)] + rest.reversed()).joined(separator: "/")
            }
            rest.append((at as NSString).lastPathComponent)
            at = (at as NSString).deletingLastPathComponent
        }
        return path
    }

    // MARK: Git

    /// What git may be asked to do in a repository inside an account folder: these only read.
    private static let reads: Set<String> = [
        "blame", "cat-file", "check-attr", "check-ignore", "check-ref-format", "describe", "diff", "diff-files", "diff-index", "diff-tree",
        "for-each-ref", "grep", "log", "ls-files", "ls-remote", "ls-tree", "merge-base", "name-rev", "rev-list", "rev-parse", "shortlog",
        "show", "show-ref", "status", "var", "version",
    ]

    /// For Git.run and ShipGit.run. (A command with a git folder of its own, TurnSnapshots', writes nowhere else.)
    static func refusal(git args: [String], in root: String, installed: Bool = AppCopy.isInstalled, home: String = RealData.home) -> String? {
        if installed || onlyReads(args) || args.contains(where: { $0.hasPrefix("--git-dir=") }) { return nil }
        return refusal(.changeRepository, at: root, installed: false, home: home)
    }

    static func onlyReads(_ args: [String]) -> Bool {
        var a = args[...]
        while let f = a.first, f.hasPrefix("-") { a = a.dropFirst(f == "-c" || f == "-C" ? 2 : 1) }
        guard let verb = a.first else { return true }
        let rest = a.dropFirst(), words = rest.filter { !$0.hasPrefix("-") }
        switch verb {
        case "branch", "worktree": return rest.first == "--list" || rest.first == "list"
        case "remote": return words.isEmpty || words.first == "get-url"
        case "config": return rest.contains("--get") || rest.contains("--list") || (words.count == 1 && rest.count == 1)
        case "symbolic-ref": return words.count == 1 && !rest.contains("-d") && !rest.contains("--delete")
        case "hash-object": return !rest.contains("-w")
        default: return reads.contains(verb)
        }
    }

    // MARK: Worktrees

    /// A test copy removes a worktree only when it is in the copy's own list (its support folder's worktrees.json) as
    /// one it made, and never one in an account folder.
    static func refusal(removing i: WorktreeInfo, listed: WorktreeInfo?, installed: Bool = AppCopy.isInstalled, home: String = RealData.home) -> String? {
        if installed { return nil }
        guard let listed, listed.mochi, listed.path == i.path, listed.repo == i.repo, listed.branch == i.branch else { return Act.removeWorktree.why }
        return holds(i.path, home: home) || holds(i.repo, home: home) ? Act.changeRepository.why : nil
    }
}

/// Making a new account's folder: `~/.claude-accounts/<name>`, by itself or through the person's `claude-add`.
enum AccountFolder {
    struct Refused: LocalizedError { let why: String; var errorDescription: String? { why } }

    // Where that is stays in here: a screen asks, or hands over a name, and never gets a path to work with. `madeUp`: the
    // home folder of a check.
    private static func root(_ madeUp: URL?) -> URL { madeUp?.appendingPathComponent(".claude-accounts") ?? Paths.accountsDir }

    /// Why accounts can't be added in this copy of the app; nil when they can.
    static func whyNot(installed: Bool = AppCopy.isInstalled, madeUp: URL? = nil) -> String? { RealData.refusal(.addAccount, at: root(madeUp).path, installed: installed) }
    static func exists(_ name: String, madeUp: URL? = nil) -> Bool { FileManager.default.fileExists(atPath: root(madeUp).appendingPathComponent(name).path) }
    /// The account a folder of that name is, or will be: a value, to keep its preferences under. Touches nothing.
    static func account(_ name: String, madeUp: URL? = nil) -> Account { Account(index: 0, name: name, dir: root(madeUp).appendingPathComponent(name), isPrimary: false) }
    /// `make`, in the home of a check when there is one.
    static func make(_ name: String, madeUp: URL?) throws -> URL {
        guard let madeUp else { return try make(name) }
        return try make(name, in: root(madeUp), sharing: madeUp.appendingPathComponent(".claude"))
    }

    /// The command to type into a shell. There is none to type where accounts can't be added.
    static func addCommand(_ name: String, installed: Bool = AppCopy.isInstalled) throws -> String {
        if let why = RealData.refusal(.addAccount, at: Paths.accountsDir.appendingPathComponent(name).path, installed: installed) { throw Refused(why: why) }
        return "claude-add " + name
    }

    /// What `claude-add` does, for whoever doesn't have it: the folder, with the settings all accounts share linked in.
    static func make(_ name: String, in root: URL = Paths.accountsDir, sharing primary: URL = Paths.home.appendingPathComponent(".claude"),
                     installed: Bool = AppCopy.isInstalled, home: String = RealData.home) throws -> URL {
        let fm = FileManager.default, dir = root.appendingPathComponent(name)
        if let why = RealData.refusal(.addAccount, at: dir.path, installed: installed, home: home) { throw Refused(why: why) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for item in ["CLAUDE.md", "settings.json", "skills", "agents", "commands"] {
            let src = primary.appendingPathComponent(item)
            if fm.fileExists(atPath: src.path) { try? fm.createSymbolicLink(at: dir.appendingPathComponent(item), withDestinationURL: src) }
        }
        return dir
    }
}
