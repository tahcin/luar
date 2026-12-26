import AppKit

/// Mochi-side account preferences (spec 9a R12): display name, colour, order and default account.
///
/// These never touch the account folders. Claude Code ties a login to
/// its folder's path, so renaming ~/.claude-accounts/<name> would sign the account out; the
/// `claude` picker in ~/.claude-switch.zsh keeps showing folder names. Everything here lives in
/// UserDefaults, keyed by `Account.id` (the config dir path), and posts `AccountPrefs.didChange` on the
/// main queue after every change so other views can redraw.
///
/// Hooks for other views:
///   name:    `AccountPrefs.displayName(for: account)`  instead of `account.name`
///   colour:  `AccountPrefs.color(for: account)`        instead of `DT.color(for: account)`
///            (`AccountPrefs.palette(for: account)`      instead of `account.palette` in SwiftUI)
///   order:   `AccountPrefs.ordered(accounts)`          wherever a list of accounts is shown
///   default: `AccountPrefs.defaultAccount(in: accounts)` (same key as MochiSettings.defaultAccountId)
///   redraw:  observe `AccountPrefs.didChange`
enum AccountPrefs {
    static let didChange = Notification.Name("MochiAccountPrefsChanged")

    enum Key {
        /// [accountId: String], display names that differ from the folder name.
        static let displayNames = "accounts.displayNames"
        /// [accountId: Int], index into `Palette.all`.
        static let colors = "accounts.colors"
        /// [accountId: String], the account's crest, by name (ProjectFaces.swift, `Faces.crests`).
        static let crests = "accounts.crests"
        /// [accountId], the order accounts are listed in. Unlisted accounts follow, in discovery order.
        static let order = "accounts.order"
    }

    private static var d: UserDefaults { .standard }

    private static func changed() {
        let post = { NotificationCenter.default.post(name: didChange, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    // MARK: Display name

    /// The name Mochi shows: the person's display name, or the folder name (`.primary-name` for ~/.claude).
    static func displayName(for account: Account) -> String {
        let custom = (d.dictionary(forKey: Key.displayNames) as? [String: String])?[account.id]
        return custom?.isEmpty == false ? custom! : account.name
    }

    /// The custom name, if any.
    static func customName(for account: Account) -> String? {
        (d.dictionary(forKey: Key.displayNames) as? [String: String])?[account.id]
    }

    /// nil, empty or the folder name itself clears the custom name.
    static func setDisplayName(_ name: String?, for account: Account) {
        var all = d.dictionary(forKey: Key.displayNames) as? [String: String] ?? [:]
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        all[account.id] = trimmed.isEmpty || trimmed == account.name ? nil : String(trimmed.prefix(40))
        d.set(all, forKey: Key.displayNames)
        changed()
    }

    // MARK: Colour

    /// Index into `Palette.all`. Default: the account's position, as the menu bar always did.
    static func paletteIndex(for account: Account) -> Int {
        let n = Palette.all.count
        if let i = (d.dictionary(forKey: Key.colors) as? [String: Int])?[account.id], (0..<n).contains(i) { return i }
        // The account's position, unchanged: the menu bar popover's colours must stay as the person knows
        // them (DESIGN.md popover exception), so review r2 P3-15 (sky vs the waiting blue) is not done here.
        return ((account.index - 1) % n + n) % n
    }

    static func palette(for account: Account) -> Palette { Palette.all[paletteIndex(for: account)] }

    static func color(for account: Account) -> NSColor { NSColor(palette(for: account).accent) }

    static func setPaletteIndex(_ index: Int?, for account: Account) {
        var all = d.dictionary(forKey: Key.colors) as? [String: Int] ?? [:]
        all[account.id] = index.map { min(Palette.all.count - 1, max(0, $0)) }
        d.set(all, forKey: Key.colors)
        changed()
    }

    /// Names for `Palette.all`, in order (Theme.swift).
    static let paletteNames = ["Clay", "Sky", "Olive", "Fig", "Heather", "Kraft"]

    // MARK: Crest

    /// The account's crest. Accounts without one get theirs now, each a different one while there are enough, and
    /// keep it. `accounts`: all of them, so that they differ.
    static func crest(for account: Account, in accounts: [Account]) -> String {
        let all = d.dictionary(forKey: Key.crests) as? [String: String] ?? [:]
        if let c = all[account.id], Faces.crests.contains(c) { return c }
        var keys = accounts.map(\.id)
        if !keys.contains(account.id) { keys.append(account.id) }
        // From the first crest on: a first run gives them out in order.
        let next = Faces.fill(all, keys: keys, names: Faces.crests, seat: { _ in 0 })
        d.set(next, forKey: Key.crests)
        return next[account.id] ?? Faces.crests[0]
    }

    /// The crest the next account will get: one nobody has, while there is one. Writes nothing.
    static func nextCrest(in accounts: [Account]) -> String {
        let all = d.dictionary(forKey: Key.crests) as? [String: String] ?? [:]
        return Faces.fill(all, keys: accounts.map(\.id) + ["next"], names: Faces.crests, seat: { _ in 0 })["next"] ?? Faces.crests[0]
    }

    static func setCrest(_ crest: String, for account: Account) {
        guard Faces.crests.contains(crest) else { return }
        var all = d.dictionary(forKey: Key.crests) as? [String: String] ?? [:]
        all[account.id] = crest
        d.set(all, forKey: Key.crests)
        changed()
    }

    // MARK: Order

    /// `accounts` in the person's order; accounts not yet ordered keep their relative discovery order
    /// after the ordered ones.
    static func ordered(_ accounts: [Account]) -> [Account] {
        let order = d.stringArray(forKey: Key.order) ?? []
        guard !order.isEmpty else { return accounts }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return accounts.enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? (order.count + a.offset), rb = rank[b.element.id] ?? (order.count + b.offset)
            return ra < rb
        }.map(\.element)
    }

    /// Saves this exact order (ids).
    static func setOrder(_ ids: [String]) {
        d.set(ids, forKey: Key.order)
        changed()
    }

    /// Moves `account` to position `to` (0-based) within `accounts` (as currently ordered) and saves.
    static func move(_ account: Account, to: Int, in accounts: [Account]) {
        var ids = ordered(accounts).map(\.id)
        guard let from = ids.firstIndex(of: account.id) else { return }
        ids.remove(at: from)
        ids.insert(account.id, at: min(max(0, to), ids.count))
        setOrder(ids)
    }

    // MARK: Default

    /// The default somebody chose; nil: new sessions go by `StartAccount.Rule`. Shared with the Settings
    /// page (MochiSettings).
    static var defaultAccountId: String? {
        get { MochiSettings.defaultAccountId }
        set { MochiSettings.defaultAccountId = newValue; changed() }
    }

    /// The old look's default among `accounts`: the chosen one, else the first in the person's order.
    static func defaultAccount(in accounts: [Account]) -> Account? {
        accounts.first { $0.id == defaultAccountId } ?? ordered(accounts).first
    }

    static func isDefault(_ account: Account, in accounts: [Account]) -> Bool {
        defaultAccount(in: accounts)?.id == account.id
    }

    // MARK: Forget

    /// Drops every preference for an account that was removed.
    static func forget(_ accountId: String) {
        var names = d.dictionary(forKey: Key.displayNames) as? [String: String] ?? [:]
        names[accountId] = nil
        d.set(names, forKey: Key.displayNames)
        var colors = d.dictionary(forKey: Key.colors) as? [String: Int] ?? [:]
        colors[accountId] = nil
        d.set(colors, forKey: Key.colors)
        var crests = d.dictionary(forKey: Key.crests) as? [String: String] ?? [:]
        crests[accountId] = nil
        d.set(crests, forKey: Key.crests)
        d.set((d.stringArray(forKey: Key.order) ?? []).filter { $0 != accountId }, forKey: Key.order)
        if MochiSettings.defaultAccountId == accountId { MochiSettings.defaultAccountId = nil }
        changed()
    }
}

// MARK: - Removing an account

/// Moves an account folder to the Trash. Never deletes, never touches ~/.claude, and only acts on a
/// real folder directly inside ~/.claude-accounts. The trash function and the roots are injectable for
/// the self-test.
enum AccountRemoval {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case primary
        case outsideAccountsFolder
        case notAFolder
        case trashFailed(String)
        /// A test copy never touches the real accounts (AccountGuard.swift).
        case testCopy

        var description: String {
            switch self {
            case .primary: return "The primary account (~/.claude) can’t be removed from \(AppName.shown)."
            case .outsideAccountsFolder: return "\(AppName.shown) only removes folders directly inside ~/.claude-accounts."
            case .notAFolder: return "The account folder is missing or isn’t a folder."
            case .testCopy: return RealData.Act.removeAccount.why
            case .trashFailed(let why): return "macOS couldn’t move the folder to the Trash: \(why)"
            }
        }
    }

    /// Checks without acting.
    static func check(_ dir: URL, isPrimary: Bool, accountsRoot: URL = Paths.accountsDir,
                      primaryDir: URL = Paths.home.appendingPathComponent(".claude")) -> Failure? {
        let path = dir.standardizedFileURL.path
        if RealData.refusal(.removeAccount, at: path) != nil { return .testCopy }
        if isPrimary || path == primaryDir.standardizedFileURL.path { return .primary }
        let root = accountsRoot.standardizedFileURL.path
        let parent = dir.standardizedFileURL.deletingLastPathComponent().path
        let name = dir.lastPathComponent
        guard parent == root, !name.isEmpty, !name.hasPrefix("."), name != ".." else { return .outsideAccountsFolder }
        // lstat: a symlink named like an account is not an account folder.
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return .notAFolder }
        return nil
    }

    /// Moves `dir` to the Trash and returns where it went.
    @discardableResult
    static func moveToTrash(_ dir: URL, isPrimary: Bool, accountsRoot: URL = Paths.accountsDir,
                            primaryDir: URL = Paths.home.appendingPathComponent(".claude"),
                            trash: (URL) throws -> URL? = { url in
                                var out: NSURL?
                                try FileManager.default.trashItem(at: url, resultingItemURL: &out)
                                return out as URL?
                            }) -> Result<URL?, Failure> {
        if let failure = check(dir, isPrimary: isPrimary, accountsRoot: accountsRoot, primaryDir: primaryDir) {
            return .failure(failure)
        }
        do { return .success(try trash(dir.standardizedFileURL)) } catch {
            return .failure(.trashFailed(error.localizedDescription))
        }
    }

    /// The same two for an account as the app knows it. `madeUp`: the home folder of a check, with a Trash of its own.
    static func check(_ a: Account, madeUp: URL? = nil) -> Failure? {
        guard let madeUp else { return check(a.dir, isPrimary: a.isPrimary) }
        return check(a.dir, isPrimary: a.isPrimary, accountsRoot: madeUp.appendingPathComponent(".claude-accounts"), primaryDir: madeUp.appendingPathComponent(".claude"))
    }
    static func moveToTrash(_ a: Account, madeUp: (home: URL, trash: (URL) throws -> URL?)? = nil) -> Result<URL?, Failure> {
        guard let madeUp else { return moveToTrash(a.dir, isPrimary: a.isPrimary) }
        return moveToTrash(a.dir, isPrimary: a.isPrimary, accountsRoot: madeUp.home.appendingPathComponent(".claude-accounts"), primaryDir: madeUp.home.appendingPathComponent(".claude"), trash: madeUp.trash)
    }

    /// `--accounts-selftest`: exercises the guards against folders in a temp directory (nothing under
    /// ~/.claude or ~/.claude-accounts is touched; the trash step is injected, then one real trash of a
    /// temp folder checks FileManager's path). Prints PASS/FAIL lines; returns whether all passed.
    static func selfTest() -> Bool {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("mochi-accounts-selftest-\(UUID().uuidString.prefix(8))")
        let root = base.appendingPathComponent("accounts")
        let primary = base.appendingPathComponent("primary")
        let work = root.appendingPathComponent("work")
        let dotted = root.appendingPathComponent(".hidden")
        let link = root.appendingPathComponent("linked")
        let outside = base.appendingPathComponent("elsewhere")
        for u in [primary, work, dotted, outside] { try? fm.createDirectory(at: u, withIntermediateDirectories: true) }
        try? fm.createSymbolicLink(at: link, withDestinationURL: outside)
        defer { try? fm.removeItem(at: base) }

        var trashed: [URL] = []
        let fake: (URL) throws -> URL? = { trashed.append($0); return $0 }
        var ok = true
        func expect(_ name: String, _ cond: Bool) {
            print("\(cond ? "PASS" : "FAIL")  \(name)")
            ok = ok && cond
        }
        func run(_ u: URL, primary isPrimary: Bool = false) -> Result<URL?, Failure> {
            moveToTrash(u, isPrimary: isPrimary, accountsRoot: root, primaryDir: primary, trash: fake)
        }
        expect("refuses the primary flag", run(work, primary: true) == .failure(.primary))
        expect("refuses the primary folder", run(primary) == .failure(.primary))
        expect("refuses a folder outside the accounts root", run(outside) == .failure(.outsideAccountsFolder))
        expect("refuses the accounts root itself", run(root) == .failure(.outsideAccountsFolder))
        expect("refuses a hidden entry", run(dotted) == .failure(.outsideAccountsFolder))
        expect("refuses ../ escapes", run(root.appendingPathComponent("../elsewhere")) == .failure(.outsideAccountsFolder))
        expect("refuses a symlink", run(link) == .failure(.notAFolder))
        expect("refuses a missing folder", run(root.appendingPathComponent("gone")) == .failure(.notAFolder))
        expect("nothing trashed so far", trashed.isEmpty)
        expect("trashes a real account folder", (try? run(work).get()) != nil && trashed == [work.standardizedFileURL])
        // One real FileManager.trashItem, on a throwaway folder in the temp directory.
        let real = root.appendingPathComponent("selftest-trash-me")
        try? fm.createDirectory(at: real, withIntermediateDirectories: true)
        let r = moveToTrash(real, isPrimary: false, accountsRoot: root, primaryDir: primary)
        let landed = (try? r.get()) ?? nil
        expect("real trashItem moved the temp folder", !fm.fileExists(atPath: real.path) && landed != nil)
        if let landed { try? fm.removeItem(at: landed) }   // our own temp folder; don't leave it in the Trash
        return ok
    }
}
