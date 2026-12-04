import Foundation
import TerminalKit

// The prompt zsh shows before each command. zsh runs this in precmd with the
// last command's exit status and its duration in seconds; it is not a command
// to type. It prints the left prompt, a NUL, then the right prompt, in zsh's
// prompt syntax.
let arguments = CommandLine.arguments
let exitStatus = arguments.count > 1 ? Int(arguments[1]) ?? 0 : 0
let elapsed = arguments.count > 2 ? Double(arguments[2]) ?? 0 : 0
let environment = ProcessInfo.processInfo.environment
let directory = environment["PWD"] ?? FileManager.default.currentDirectoryPath
// zsh captures the output, so it is never a terminal: the conventions that
// apply are TERM=dumb and NO_COLOR, not whether stdout is a tty.
let palette = Terminal.palette(isInteractive: true, environment: environment)
let prompt = Prompt.render(directory: directory, exitStatus: exitStatus, elapsed: elapsed, palette: palette)
FileHandle.standardOutput.write(Data((prompt.left + "\0" + prompt.right).utf8))

enum Prompt {
    /// The shared palette's roles: the main accent for the place and the
    /// caret, the primary for the branch, the secondary for how it stands,
    /// text for counts and times, and the failure red for a caret after a
    /// failed command, in the main accent's place.
    enum Tone {
        case place, branch, upstream, plain, failure

        func escape(in palette: Palette) -> String {
            switch self {
            case .place: palette.brand
            case .branch: palette.primary
            case .upstream: palette.secondary
            case .plain: palette.value
            case .failure: palette.failure
            }
        }
    }

    /// Nerd Font glyphs.
    enum Glyph {
        static let branch = "\u{E0A0}"
        static let differs = "\u{F074}"
        static let noUpstream = "\u{F127}"
        static let stash = "\u{F01C}"
    }

    /// An escape sequence zsh must not count as printed width; nothing for
    /// an empty one, as without colour.
    static func invisible(_ escape: String) -> String { escape.isEmpty ? "" : "%{\(escape)%}" }

    /// A literal % would be read as a prompt escape. Folder and branch names
    /// are untrusted text: the README's hook keeps PROMPT_SUBST and
    /// PROMPT_BANG from acting on them.
    static func literal(_ text: String) -> String { text.replacingOccurrences(of: "%", with: "%%") }

    static func chip(_ tone: Tone, _ text: String, palette: Palette) -> String {
        invisible(tone.escape(in: palette)) + " \(literal(text)) " + invisible(palette.reset)
    }

    static func render(directory: String, exitStatus: Int, elapsed: Double, palette: Palette = .phosphor) -> (left: String, right: String) {
        let reset = invisible(palette.reset)
        let place = invisible(Tone.place.escape(in: palette)) + literal(shortened(directory)) + reset
        let repository = repositoryRoot(from: directory).flatMap { GitRepository(workTree: URL(fileURLWithPath: $0)) }
        let chips = repository.map { gitChips($0, palette: palette) } ?? ""
        let caret = invisible((exitStatus == 0 ? Tone.place : .failure).escape(in: palette)) + "›" + reset
        // The leading newline separates each prompt from the previous output.
        let left = "\n\(place) \(chips)\n\(caret) "
        return (left, duration(elapsed).map { chip(.plain, $0, palette: palette) } ?? "")
    }

    /// The folder with the home folder as ~, and only its last three parts
    /// once it is four or more deep.
    static func shortened(_ directory: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var path = directory
        if path == home { path = "~" } else if path.hasPrefix(home + "/") { path = "~" + path.dropFirst(home.count) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        return parts.count >= 4 ? "…/" + parts.suffix(3).joined(separator: "/") : path
    }

    /// The folder holding .git, found without starting git: a folder in a
    /// repository, a file in a linked worktree.
    static func repositoryRoot(from directory: String) -> String? {
        var folder = URL(fileURLWithPath: directory)
        while true {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
            let parent = folder.deletingLastPathComponent()
            if parent.path == folder.path { return nil }
            folder = parent
        }
    }

    /// The branch and where it stands against its upstream, read from the
    /// repository's files. Uncommitted changes need git itself, which the
    /// prompt does not run.
    static func gitChips(_ repository: GitRepository, palette: Palette = .phosphor) -> String {
        func chip(_ tone: Tone, _ text: String) -> String { Prompt.chip(tone, text, palette: palette) }
        // A reftable holds the refs in a format this does not read.
        guard !repository.usesReftable else { return chip(.upstream, "reftable") }
        guard let branch = repository.branch else { return chip(.branch, "\(Glyph.branch) detached") }
        var chips = chip(.branch, "\(Glyph.branch) \(branch)")
        if repository.resolve("refs/heads/\(branch)") == nil {
            chips += chip(.upstream, "no commits")
        } else {
            switch repository.tracking(of: branch) {
            case .same: break
            case .differs(let upstream): chips += chip(.upstream, "\(Glyph.differs) \(upstream)")
            case .gone(let upstream): chips += chip(.upstream, "\(Glyph.noUpstream) \(upstream) gone")
            case .none: chips += chip(.upstream, "\(Glyph.noUpstream) no upstream")
            }
        }
        let stashes = repository.stashCount
        if stashes > 0 { chips += chip(.plain, "\(Glyph.stash) \(stashes)") }
        return chips
    }

    /// "1h 2m", as `status` writes spans; nothing under two seconds.
    static func duration(_ seconds: Double) -> String? {
        seconds >= 2 ? Format.duration(seconds) : nil
    }
}
