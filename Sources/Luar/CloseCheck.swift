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

    /// nil when closing loses nothing: a shell at its prompt, a Claude session between turns, an ended tab.
    @MainActor
    static func busy(_ tab: TerminalTab) -> Busy? {
        if tab.isWorking { return .claudeWorking }
        if tab.live?.blockedMidTurn == true { return .claudeAsking }
        guard let core = tab.core as? SwiftTermCore, core.isRunning else { return nil }
        // Claude itself is the program in front: between turns it holds nothing up.
        if tab.state != .exited, tab.live?.isClaude == true || core.claudeActive { return nil }
        return core.foregroundCommand.map { .command($0) }
    }

    static func message(_ b: Busy) -> String {
        switch b {
        case .claudeWorking: return "Claude is still working in this tab. Closing it ends the session."
        case .claudeAsking: return "Claude is in the middle of a turn, waiting for your answer. Closing this tab ends the session."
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
    /// What runs in front of the tab's shell right now, by its command line (shell integration) or its process
    /// name; nil while a shell sits at its prompt. The pty's foreground process group is the shell's own at the
    /// prompt and for the shell's builtins and loops; a prompt reads keys raw, a running command leaves the
    /// terminal in line mode, which tells those two apart (and a nested shell's prompt from a script it runs).
    var foregroundCommand: String? {
        let fd = ptyMasterFd, shell = shellPid
        guard fd >= 0, shell > 0 else { return nil }
        let front = tcgetpgrp(fd)
        guard front > 0 else { return nil }
        var t = termios()
        let lineMode = tcgetattr(fd, &t) == 0 && t.c_lflag & tcflag_t(ICANON) != 0
        let typed = commandBlocks.last.flatMap { $0.isRunning ? CloseCheck.label($0.command) : nil }.flatMap { $0.isEmpty ? nil : $0 }
        if front == shell { return lineMode ? typed : nil }
        let program = Self.processName(front)
        if CloseCheck.isShell(program), !lineMode { return nil }
        // Something started from a nested shell: that shell's own command line says nothing about it.
        if CloseCheck.isShell(typed), !CloseCheck.isShell(program), let program { return program }
        return typed ?? program ?? "A command"
    }

    private static func processName(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        var c = kp.kp_proc.p_comm
        let name = withUnsafeBytes(of: &c) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return name.isEmpty ? nil : name
    }
}
