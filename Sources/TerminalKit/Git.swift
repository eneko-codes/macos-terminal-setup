import Foundation

/// A git repository read from its own files, never through git: HEAD, refs,
/// packed-refs, config, reflogs and worktrees, as gitrepository-layout(5)
/// describes them. What needs git's object database is not read: whether
/// the working tree has changes, and how far two commits are apart.
package struct GitRepository {
    /// The folder with the files.
    package var workTree: URL
    /// .git, or .git/worktrees/<name> for a linked worktree.
    package var gitDirectory: URL
    /// .git: refs, config and objects shared by every worktree.
    package var commonDirectory: URL

    /// Nil when `workTree` holds no .git folder or file.
    package init?(workTree: URL) {
        let dotGit = workTree.appendingPathComponent(".git")
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isFolder) else { return nil }
        let gitDirectory: URL
        if isFolder.boolValue {
            gitDirectory = dotGit
        } else {
            // A linked worktree or a submodule: "gitdir: <path>".
            guard let line = Self.firstLine(of: dotGit), line.hasPrefix("gitdir: ") else { return nil }
            gitDirectory = Self.path(String(line.dropFirst(8)), from: workTree)
        }
        self.workTree = workTree
        self.gitDirectory = gitDirectory
        // A linked worktree's commondir names the shared folder.
        commonDirectory = Self.firstLine(of: gitDirectory.appendingPathComponent("commondir")).map { Self.path($0, from: gitDirectory) }
            ?? gitDirectory
    }

    /// A path git wrote, absolute or relative to `folder`.
    static func path(_ path: String, from folder: URL) -> URL {
        (path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)).standardizedFileURL
    }

    static func firstLine(of file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    package var config: GitConfig { GitConfig(file: commonDirectory.appendingPathComponent("config")) }

    /// Refs kept in a reftable instead of files and packed-refs, which this
    /// does not read.
    package var usesReftable: Bool { config.value("extensions.refstorage")?.lowercased() == "reftable" }

    // MARK: HEAD and refs

    package enum Head: Equatable {
        case branch(String)
        case detached(String)
    }

    package var head: Head? {
        guard let line = Self.firstLine(of: gitDirectory.appendingPathComponent("HEAD")) else { return nil }
        if line.hasPrefix("ref: refs/heads/") { return .branch(String(line.dropFirst("ref: refs/heads/".count))) }
        return .detached(line)
    }

    package var branch: String? {
        if case .branch(let name)? = head { return name }
        return nil
    }

    /// The commit a ref names: its loose file, else its packed-refs line.
    package func resolve(_ ref: String) -> String? {
        if let line = Self.firstLine(of: commonDirectory.appendingPathComponent(ref)), !line.isEmpty { return line }
        return packedRefs[ref]
    }

    /// packed-refs: "<id> <ref>" lines, a "#" header, "^<id>" peeled tags.
    package var packedRefs: [String: String] {
        let text = (try? String(contentsOf: commonDirectory.appendingPathComponent("packed-refs"), encoding: .utf8)) ?? ""
        return Self.packedRefs(text)
    }

    static func packedRefs(_ text: String) -> [String: String] {
        var refs: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") && !line.hasPrefix("^") {
            let fields = line.split(separator: " ", maxSplits: 1)
            if fields.count == 2 { refs[String(fields[1])] = String(fields[0]) }
        }
        return refs
    }

    /// Local branch names, from loose files and packed-refs.
    package var branches: [String] {
        let heads = commonDirectory.appendingPathComponent("refs/heads")
        var names = Set(packedRefs.keys.filter { $0.hasPrefix("refs/heads/") }.map { String($0.dropFirst("refs/heads/".count)) })
        if let walk = FileManager.default.enumerator(at: heads, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                names.insert(String(url.standardizedFileURL.path.dropFirst(heads.standardizedFileURL.path.count + 1)))
            }
        }
        return names.sorted()
    }

    // MARK: Upstreams

    /// The remote-tracking ref a branch follows, from branch.<name>.remote
    /// and .merge mapped through that remote's fetch refspecs. Nil when it
    /// follows nothing.
    package func upstream(of branch: String) -> String? {
        let config = config
        guard let remote = config.value("branch.\(branch).remote"), let merge = config.value("branch.\(branch).merge") else { return nil }
        // "." is the repository itself: the branch follows a local branch.
        if remote == "." { return merge }
        for refspec in config.values("remote.\(remote).fetch") {
            if let destination = Self.map(merge, through: refspec) { return destination }
        }
        return nil
    }

    /// Where a fetch refspec puts `ref`: "+refs/heads/*:refs/remotes/origin/*"
    /// puts refs/heads/main at refs/remotes/origin/main.
    static func map(_ ref: String, through refspec: String) -> String? {
        let spec = refspec.hasPrefix("+") ? String(refspec.dropFirst()) : refspec
        let sides = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard sides.count == 2, !spec.hasPrefix("^") else { return nil }
        let (source, destination) = (sides[0], sides[1])
        guard let star = source.firstIndex(of: "*") else { return ref == source ? destination : nil }
        let prefix = source[..<star], suffix = source[source.index(after: star)...]
        guard ref.hasPrefix(prefix), ref.hasSuffix(suffix), ref.count >= prefix.count + suffix.count else { return nil }
        let matched = ref.dropFirst(prefix.count).dropLast(suffix.count)
        return destination.replacingOccurrences(of: "*", with: matched)
    }

    package enum Tracking: Equatable {
        /// The branch follows nothing.
        case none
        /// It follows a ref that no longer exists.
        case gone(String)
        /// It and its upstream name the same commit.
        case same(String)
        /// They name different commits; how many apart needs the objects.
        case differs(String)
    }

    package func tracking(of branch: String) -> Tracking {
        guard let upstream = upstream(of: branch) else { return .none }
        let name = Self.shortName(upstream)
        guard let theirs = resolve(upstream) else { return .gone(name) }
        return resolve("refs/heads/\(branch)") == theirs ? .same(name) : .differs(name)
    }

    /// "origin/main" for refs/remotes/origin/main, "main" for refs/heads/main.
    package static func shortName(_ ref: String) -> String {
        for prefix in ["refs/remotes/", "refs/heads/"] where ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
        return ref
    }

    // MARK: Remotes, stashes, fetches, worktrees

    package var remotes: [String] { config.subsections(of: "remote") }

    /// One reflog line per stash entry.
    package var stashCount: Int {
        let text = (try? String(contentsOf: commonDirectory.appendingPathComponent("logs/refs/stash"), encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).count
    }

    /// When the remote-tracking branches were last brought up to date.
    /// FETCH_HEAD is rewritten by every fetch and pull; a clone writes none,
    /// but it, and every fetch or push that moved a branch, appends to that
    /// branch's reflog under logs/refs/remotes.
    package var lastFetch: Date? {
        func modified(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        var dates = [modified(commonDirectory.appendingPathComponent("FETCH_HEAD"))].compactMap { $0 }
        let logs = commonDirectory.appendingPathComponent("logs/refs/remotes")
        if let walk = FileManager.default.enumerator(at: logs, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]) {
            for case let url as URL in walk where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                if let date = modified(url) { dates.append(date) }
            }
        }
        return dates.max()
    }

    package struct Worktree: Equatable {
        package var path: String
        package var head: Head?
        /// Its folder is gone; git keeps the entry until it is pruned.
        package var isMissing: Bool
    }

    /// The linked worktrees: one folder each under .git/worktrees, whose
    /// gitdir file names the worktree's own .git file.
    package var worktrees: [Worktree] {
        let folder = commonDirectory.appendingPathComponent("worktrees")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        return names.compactMap { name in
            let entry = folder.appendingPathComponent(name)
            guard let gitFile = Self.firstLine(of: entry.appendingPathComponent("gitdir")) else { return nil }
            // Absolute, or relative to the entry when git writes relative
            // paths (worktree.useRelativePaths).
            let gitFileURL = Self.path(gitFile, from: entry)
            // The entry is the worktree's own git folder: its HEAD is there.
            var worktree = self
            worktree.gitDirectory = entry
            return Worktree(
                path: gitFileURL.deletingLastPathComponent().path, head: worktree.head,
                isMissing: !FileManager.default.fileExists(atPath: gitFileURL.path))
        }
    }
}

/// git's configuration file format (git-config(1), "CONFIGURATION FILE"):
/// sections, quoted subsections, keys, quoted values, escapes, comments and
/// continued lines. [include] path is followed; [includeIf] is not, since its
/// conditions need git's view of the repository.
package struct GitConfig {
    /// "section.subsection.key" → values in file order. Section and key are
    /// lower-cased; a subsection keeps its case.
    package var entries: [String: [String]] = [:]

    /// An absent or unreadable file has no entries.
    package init(file: URL, depth: Int = 0) {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        self.init(text: text, folder: file.deletingLastPathComponent(), depth: depth)
    }

    package init(text: String, folder: URL? = nil, depth: Int = 0) {
        var section = ""
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)[...]
        while var line = lines.popFirst() {
            while Self.continues(line), let next = lines.popFirst() {
                line = String(line.dropLast()) + next
            }
            var content = line.trimmingCharacters(in: .whitespaces)
            // "[core] bare = false" sets a key on the header's line.
            if content.hasPrefix("["), let end = Self.headerEnd(content) {
                section = Self.section(String(content[...end])) ?? ""
                content = content[content.index(after: end)...].trimmingCharacters(in: .whitespaces)
            }
            guard !section.isEmpty, !content.isEmpty, !content.hasPrefix("#"), !content.hasPrefix(";") else { continue }
            let parts = content.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            // A line with no name before "=" is not an entry; git refuses the file.
            guard !key.isEmpty else { continue }
            // A key alone is a boolean that is true.
            let value = parts.count == 2 ? Self.value(String(parts[1])) : "true"
            let name = "\(section).\(key)"
            entries[name, default: []].append(value)
            if name == "include.path", depth < 10, let folder {
                let path = (value as NSString).expandingTildeInPath
                let included = GitConfig(file: GitRepository.path(path, from: folder), depth: depth + 1)
                for (key, values) in included.entries { entries[key, default: []] += values }
            }
        }
    }

    /// Whether a line goes on in the next: it ends in a backslash that escapes
    /// the newline. A comment runs to the end of its line, so a backslash
    /// inside one continues nothing.
    static func continues(_ line: String) -> Bool {
        var inQuotes = false
        var characters = line[...]
        while let character = characters.popFirst() {
            switch character {
            case "\\": if characters.popFirst() == nil { return true }
            case "\"": inQuotes.toggle()
            case "#" where !inQuotes, ";" where !inQuotes: return false
            default: break
            }
        }
        return false
    }

    /// The "]" that closes a section header: the first outside quotes, since
    /// a subsection may contain one.
    static func headerEnd(_ line: String) -> String.Index? {
        var inQuotes = false
        var index = line.startIndex
        while index < line.endIndex {
            switch line[index] {
            case "\\": index = line.index(after: index)
            case "\"": inQuotes.toggle()
            case "]" where !inQuotes: return index
            default: break
            }
            if index < line.endIndex { index = line.index(after: index) }
        }
        return nil
    }

    /// `[section "Subsection"]`, or the older `[section.subsection]`.
    static func section(_ header: String) -> String? {
        guard header.hasPrefix("["), header.hasSuffix("]") else { return nil }
        let inside = header.dropFirst().dropLast()
        guard let quote = inside.firstIndex(of: "\"") else { return inside.trimmingCharacters(in: .whitespaces).lowercased() }
        let name = inside[..<quote].trimmingCharacters(in: .whitespaces).lowercased()
        var subsection = ""
        var characters = inside[inside.index(after: quote)...]
        while let character = characters.popFirst(), character != "\"" {
            subsection.append(character == "\\" ? characters.popFirst() ?? character : character)
        }
        return "\(name).\(subsection)"
    }

    /// A value as git reads it: quotes removed, escapes applied, a comment
    /// outside quotes cut off, and space outside quotes trimmed at both ends.
    static func value(_ raw: String) -> String {
        var result = ""
        var inQuotes = false
        // Spaces at the end of `result` that came from outside quotes.
        var trailing = 0
        var characters = raw.drop { $0 == " " || $0 == "\t" }
        while let character = characters.popFirst() {
            if !inQuotes, character == "#" || character == ";" { break }
            switch character {
            case "\"":
                inQuotes.toggle()
            case "\\":
                guard let escaped = characters.popFirst() else { break }
                let escapes: [Character: Character] = ["n": "\n", "t": "\t", "b": "\u{8}"]
                result.append(escapes[escaped] ?? escaped)
                trailing = 0
            case " ", "\t":
                result.append(character)
                trailing = inQuotes ? 0 : trailing + 1
            default:
                result.append(character)
                trailing = 0
            }
        }
        return String(result.dropLast(trailing))
    }

    /// The last value of a key, which is the one git uses.
    package func value(_ name: String) -> String? { values(name).last }

    package func values(_ name: String) -> [String] {
        // Section and key compare without case; the subsection between them with it.
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return [] }
        let middle = parts.dropFirst().dropLast().joined(separator: ".")
        let key = "\(parts[0].lowercased())\(middle.isEmpty ? "" : ".\(middle)").\(parts.last!.lowercased())"
        return entries[key] ?? []
    }

    /// The subsections a section has: the names of every [remote "…"].
    package func subsections(of section: String) -> [String] {
        let prefix = section.lowercased() + "."
        let names = entries.keys.filter { $0.hasPrefix(prefix) }.compactMap { key -> String? in
            let rest = key.dropFirst(prefix.count)
            guard let dot = rest.lastIndex(of: ".") else { return nil }
            return String(rest[..<dot])
        }
        return Array(Set(names)).sorted()
    }

    /// The user's global configuration: ~/.gitconfig, then the XDG file,
    /// as git reads them.
    package static var global: GitConfig {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".config")
        var merged = GitConfig(text: "")
        for file in [xdg.appendingPathComponent("git/config"), home.appendingPathComponent(".gitconfig")] {
            for (key, values) in GitConfig(file: file).entries { merged.entries[key, default: []] += values }
        }
        return merged
    }
}
