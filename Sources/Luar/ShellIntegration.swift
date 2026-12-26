import Foundation
import Darwin

/// zsh shell integration for the shells Mochi starts (spec 4: Warp-style command blocks).
///
/// PtyHost points `ZDOTDIR` at a Mochi-owned folder holding a single `.zshenv`. That file puts the
/// user's setup straight back (unsets ZDOTDIR, sources `~/.zshenv`), so zsh then reads the user's own
/// `.zprofile`, `.zshrc` and `.zlogin` exactly as in any other terminal, with the real ZDOTDIR (or
/// $HOME) in force throughout. Interactive shells also source `mochi-integration.zsh`, which only
/// defines functions and a one-shot precmd; the real hooks are installed at the first prompt, after
/// every startup file (oh-my-zsh, p10k, starship) has run.
///
/// Why one bootstrap file instead of four wrappers: macOS's /etc/zshrc sets
/// `HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history`, so with ZDOTDIR still pointing at Mochi's folder during
/// /etc/zshrc the history would silently move into Mochi's folder. Restoring ZDOTDIR in `.zshenv`
/// avoids that and any other `${ZDOTDIR:-$HOME}` lookups in system files and frameworks. This is the
/// scheme Ghostty and Kitty use.
///
/// The hooks are invisible: nothing is printed except zero-width escapes, PROMPT/RPROMPT are never
/// touched, and they append to precmd_functions / preexec_functions / zle-line-init through the
/// standard composable mechanisms. Per command they emit:
///
///   precmd  (first):  OSC 133;D;<status>  + OSC 6973;D;<key>;<status>   (only after a command ran)
///   precmd  (last):   OSC 7 file://host/cwd, OSC 133;A + OSC 6973;A;<key>
///   zle-line-init:    OSC 133;B                                     (input starts)
///   preexec (last):   OSC 133;C + OSC 6973;C;<key>;<command, percent-encoded>
///
/// OSC 133 is the standard FinalTerm protocol (SwiftTerm uses it for its own prompt marks and clears
/// stale OSC 7501 program status on A). OSC 6973 is Mochi's private twin: SwiftTermCore handles it
/// synchronously in the parser, where the exact buffer row of the cursor is known (spec: blocks). Each mark carries
/// `key`, which only the hooks know: anything printed can hold an escape sequence, and "Run again" types what a mark says.
enum ShellIntegration {
    /// Bump when the scripts change in a way that needs a new file name (content changes alone are
    /// picked up by the rewrite-on-change below).
    static let oscCode = 6973

    /// Turned off with `defaults write <bundle id> shellIntegration -bool NO` or
    /// MOCHI_NO_SHELL_INTEGRATION=1 in Mochi's environment.
    static var enabled: Bool {
        if ProcessInfo.processInfo.environment["MOCHI_NO_SHELL_INTEGRATION"] != nil { return false }
        if let v = UserDefaults.standard.object(forKey: "shellIntegration") as? Bool, !v { return false }
        return userShellIsZsh
    }

    /// The user's login shell from the directory service. Mochi always starts /bin/zsh, but if the
    /// user chose another shell they get it without Mochi's hooks.
    static var userShellIsZsh: Bool {
        guard let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell else { return true }
        return String(cString: sh).hasSuffix("/zsh")
    }

    static var zshDirectory: URL {
        Paths.support.appendingPathComponent("shell/zsh", isDirectory: true)
    }

    /// Writes the zsh files if they're missing or different, and returns the folder to use as
    /// ZDOTDIR, or nil when integration is off or the folder can't be written. Cheap when nothing
    /// changed (two small reads), so it is called on every spawn.
    static func prepareZsh() -> String? {
        guard enabled else { return nil }
        let dir = zshDirectory
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try writeIfChanged(dir.appendingPathComponent(".zshenv"), zshenv(dir: dir.path))
            let script = dir.appendingPathComponent("mochi-integration.zsh")
            try writeIfChanged(script, integrationScript(key))
            chmod(script.path, 0o600)
        } catch {
            NSLog("Mochi: shell integration unavailable (\(error))")
            return nil
        }
        return dir.path
    }

    /// Made once for this Mac's copy of the app, not for each shell: a shell can outlive the app. It stands in the script
    /// and never in the environment, where every program the shell starts would find it.
    static let key: String = {
        let url = Paths.support.appendingPathComponent("shell/key")
        if let k = try? String(contentsOf: url, encoding: .utf8), k.count == 32, k.allSatisfy(\.isHexDigit) { return k }
        let k = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(k.utf8), attributes: [.posixPermissions: 0o600])
        return k
    }()

    private static func writeIfChanged(_ url: URL, _ content: String) throws {
        let data = Data(content.utf8)
        if let old = FileManager.default.contents(atPath: url.path), old == data { return }
        // Atomic: a shell starting in another tab never reads a half-written file.
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Scripts

    static func zshenv(dir: String) -> String {
        """
        # Written by Mochi (rewritten when Mochi updates it; edits are lost).
        # Mochi starts its shells with ZDOTDIR pointing here. Put the user's own setup straight back:
        # ZDOTDIR is unset, ~/.zshenv runs, and zsh goes on to read the user's .zprofile, .zshrc and
        # .zlogin from their real ZDOTDIR (or $HOME), exactly as in any other terminal.
        'builtin' 'unset' 'ZDOTDIR'
        if [[ -f "$HOME/.zshenv" ]]; then
          'builtin' 'source' "$HOME/.zshenv"
        fi
        if [[ -o interactive && -r \(PtyHost.shellQuote(dir + "/mochi-integration.zsh")) ]]; then
          'builtin' 'source' \(PtyHost.shellQuote(dir + "/mochi-integration.zsh"))
        fi

        """
    }

    /// Defines the hooks and installs them at the first prompt. Prints nothing visible.
    static func integrationScript(_ key: String) -> String { #"""
    # Written by Mochi (rewritten when Mochi updates it; edits are lost).
    # Mochi shell integration for zsh: zero-width OSC 133 / OSC 7 / OSC 6973 marks around each command
    # so Mochi can draw command blocks. Never prints text, never changes PROMPT.
    [[ -o interactive ]] || return 0
    (( ${+_mochi_si_loaded} )) && return 0
    typeset -g _mochi_si_loaded=1
    typeset -gi _mochi_si_running=0
    typeset -g _mochi_si_key=\#(key)

    # Percent-encode bytes outside printable ASCII, plus '%' (the command text in OSC 6973;C).
    _mochi_si_enc() {
      emulate -L zsh -o extendedglob -o nomultibyte
      REPLY=${1//(#m)([^ -\$\&-~])/%${(l:2::0:)$(( [##16] #MATCH ))}}
    }

    _mochi_si_precmd_first() {
      local ret=$?
      if (( _mochi_si_running )); then
        _mochi_si_running=0
        builtin print -rn -- $'\e]133;D;'$ret$'\a\e]6973;D;'$_mochi_si_key';'$ret$'\a'
      fi
      return $ret
    }

    _mochi_si_precmd_last() {
      local ret=$?
      emulate -L zsh -o extendedglob -o nomultibyte
      local p=${PWD//(#m)[^A-Za-z0-9\/._~-]/%${(l:2::0:)$(( [##16] #MATCH ))}}
      builtin print -rn -- $'\e]7;file://'${HOST}${p}$'\a\e]133;A\a\e]6973;A;'$_mochi_si_key$'\a'
      return $ret
    }

    _mochi_si_preexec() {
      _mochi_si_running=1
      local REPLY
      _mochi_si_enc "$1"
      builtin print -rn -- $'\e]133;C\a\e]6973;C;'$_mochi_si_key';'$REPLY$'\a'
    }

    _mochi_si_line_init() {
      builtin print -rn -- $'\e]133;B\a'
    }

    # Runs once, at the first prompt, after every startup file: D first (nothing printed after the
    # command's output yet), A last (right before the prompt), C after other preexec hooks.
    _mochi_si_install() {
      local ret=$?
      precmd_functions=(_mochi_si_precmd_first ${precmd_functions:#_mochi_si_*} _mochi_si_precmd_last)
      preexec_functions=(${preexec_functions:#_mochi_si_preexec} _mochi_si_preexec)
      if (( $+functions[add-zle-hook-widget] )) || autoload -Uz +X add-zle-hook-widget 2>/dev/null; then
        add-zle-hook-widget zle-line-init _mochi_si_line_init 2>/dev/null
      fi
      _mochi_si_precmd_last
      return $ret
    }
    precmd_functions+=(_mochi_si_install)

    """# }
}
