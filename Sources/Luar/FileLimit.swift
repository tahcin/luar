import Darwin
import SwiftTerm

enum FileMask {
    /// The file mask the app was started with, usually 022: files made in a session are as open as in any terminal.
    nonisolated(unsafe) private(set) static var own: mode_t = 0o022
    /// It can only be read by setting it: in main, before any thread exists.
    static func read() { own = umask(0o022); umask(own) }

    /// A helper before build 3 keeps its files to itself and handed that mask (077) on to every session. It may run for days,
    /// because it is never restarted while it holds sessions: what is started in one sets the mask itself, then becomes the
    /// program, in the same process and under the same name.
    static func put(_ s: PtyHost.Spawn) -> PtyHost.Spawn {
        var out = s
        out.executable = "/bin/sh"
        out.execName = "sh"
        out.args = ["-c", "umask \(String(own, radix: 8)); unset SHLVL OLDPWD; exec -a \"$0\" \"$@\"", s.execName, s.executable] + s.args
        return out
    }
}

/// The open-file limit. macOS gives an app 256, and this one sat at about 200 with eight tabs: every session is a
/// socket and a pty, and FSEvents streams, Metal caches and databases come on top (the many FSEvents streams
/// are by design). Past the limit, new tabs fail to open.
///
/// Only Luar's own limit (and the helper's, which inherits it) goes up. Shells, and so Claude and its tools,
/// keep the limit they always started with: programs size tables or loop over descriptors by it, and some
/// (anything on select()) break above 1,024. The user's dotfiles can raise it, as in any terminal.
enum FileLimit {
    /// The soft limit Luar was started with, when `raise` changed it: what every session gets.
    nonisolated(unsafe) private(set) static var inherited: UInt64?

    /// First thing in main, before any thread or child exists.
    static func raise() {
        var l = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &l) == 0 else { return }
        let was = l.rlim_cur, want = min(10_240, l.rlim_max)
        guard was < want else { return }
        l.rlim_cur = want
        guard setrlimit(RLIMIT_NOFILE, &l) == 0 else { return }
        inherited = was
        PseudoTerminalHelpers.childFileLimit = was   // in-process sessions; the helper gets --nofile
    }
}
