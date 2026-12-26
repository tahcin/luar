import AppKit
import Darwin

// What closing a tab would cut short (⌘W, the sidebar's ×): MainWindowController.requestClose asks before
// closing when this says something is going on, and names it. Read only at that moment; nothing is watched.

enum CloseCheck {
    enum Busy: Equatable {
        case claudeWorking
        /// Claude stopped mid-turn on a question. A session that finished its turn is not this.
        case claudeAsking
        /// A program in front of a shell: a dev server, ssh, a build, an editor.
        case command(String)
    }
    /// Something runs, and nothing says what.
    static let unnamed = "A command"

    /// nil when closing loses nothing: a shell at its prompt, a Claude session between turns, an ended tab.
    @MainActor
    static func busy(_ tab: TerminalTab) -> Busy? {
        if tab.isWorking { return .claudeWorking }
        if tab.live?.blockedMidTurn == true { return .claudeAsking }
        guard let core = tab.core as? SwiftTermCore, core.isRunning else { return nil }
        // Claude itself is the program in front: between turns it holds nothing up.
        if core.claudeInFront(known: tab.live?.claudePid) { return nil }
        return core.foregroundCommand.map { .command($0) }
    }

    static func message(_ b: Busy) -> String {
        switch b {
        case .claudeWorking: return "Claude is still working in this tab. Closing it ends the session."
        case .claudeAsking: return "Claude is in the middle of a turn, waiting for your answer. Closing this tab ends the session."
        case .command(unnamed): return "A command is still running in this tab. Closing it stops the command."
        case .command(let c): return "“\(c)” is still running in this tab. Closing it stops the command."
        }
    }

    /// The command as the dialog names it: its first line, clipped.
    static func label(_ command: String) -> String {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 60 ? String(line.prefix(59)) + "…" : line
    }

    static func isShell(_ command: String?) -> Bool {
        guard let word = command?.split(separator: " ").first else { return false }
        return ["sh", "bash", "zsh", "fish", "dash", "ksh", "tcsh", "csh", "nu"].contains((String(word) as NSString).lastPathComponent)
    }
}

extension SwiftTermCore {
    /// Who has the tab's terminal right now. Asked of macOS, never of what the shell's hooks or a program's marks said:
    /// those may be switched off, lost (`exec bash`), or old.
    enum Front: Equatable {
        /// There is no process to ask: none yet, or its helper hasn't answered.
        case unknown
        /// A shell at its prompt: the tab's own, or one started in it.
        case prompt
        /// The tab's own shell is busy itself: its start files, a builtin, a loop.
        case shell
        /// Another process group. `raw`: it reads single keys, as a session of Claude's does and `claude -p` doesn't.
        case program(pid_t, raw: Bool)
    }

    /// The pty's foreground process group is the shell's own at its prompt and for its builtins and loops. Shells edit a line
    /// with the keys raw and the echo off; a running command finds the terminal in line mode, `read -k` leaves the echo on.
    var front: Front {
        let fd = ptyMasterFd, shell = shellPid
        guard fd >= 0, shell > 0 else { return .unknown }
        for _ in 0..<3 {
            let group = tcgetpgrp(fd)
            guard group > 0 else { return .unknown }
            var t = termios()
            let known = tcgetattr(fd, &t) == 0
            let raw = known && t.c_lflag & tcflag_t(ICANON) == 0, edits = raw && t.c_lflag & tcflag_t(ECHO) == 0
            if group == shell { return edits ? .prompt : .shell }
            let all = PtyHost.members(ofGroup: group)
            if all.isEmpty { continue }   // it ended between the two questions
            // A script with a full-screen program in it leaves the terminal the same way, so the shell must be alone, and there for a person.
            return edits && all.allSatisfy({ CloseCheck.isShell($0.comm) && PtyHost.isForAPerson($0.pid) }) ? .prompt : .program(group, raw: raw)
        }
        return .shell   // one short command after the other: a loop
    }

    /// What runs in front of the tab's shell right now, by its command line (shell integration) or its process
    /// name; nil while a shell sits at its prompt. In doubt there is something.
    var foregroundCommand: String? {
        let typed = commandBlocks.last.flatMap { $0.isRunning ? CloseCheck.label($0.command) : nil }.flatMap { $0.isEmpty ? nil : $0 }
        switch front {
        case .prompt: return nil
        // Being started, nothing has run in it yet. Being attached to, nobody knows.
        case .unknown: return spawning && !replaying ? nil : typed ?? CloseCheck.unnamed
        case .shell:
            if let typed { return typed }
            // Nobody has asked this shell for anything: it reads its start files. And one whose command has just ended is about to
            // show its prompt.
            if !entered || lastCommand?.finishedAt.map({ Date().timeIntervalSince($0) < 1 }) == true { return nil }
            return CloseCheck.unnamed
        case .program(let group, _):
            let all = PtyHost.members(ofGroup: group)
            let program = all.contains { PtyHost.isClaude($0.pid) } ? "claude" : (all.first { $0.pid == group } ?? all.min { $0.pid < $1.pid })?.comm
            // Something started from a nested shell: that shell's own command line says nothing about it.
            if CloseCheck.isShell(typed), !CloseCheck.isShell(program), let program { return program }
            return typed ?? program ?? CloseCheck.unnamed
        }
    }

    /// A session of Claude's is the program in front, ready for keys: between turns nothing is lost with it. `claude -p "…"`, which
    /// works without a word, leaves the terminal in line mode and doesn't count; nor does one at the other end of ssh.
    /// `known`: its process, as its sessions file says.
    func claudeInFront(known: pid_t?) -> Bool {
        guard case .program(let group, let raw) = front, raw || !entered else { return false }   // not entered: Luar's own start of it
        return hasClaude(group, known: known)
    }
    func hasClaude(_ group: pid_t, known: pid_t? = nil) -> Bool {
        PtyHost.members(ofGroup: group).contains { $0.pid == known || PtyHost.isClaude($0.pid) }
    }
}
