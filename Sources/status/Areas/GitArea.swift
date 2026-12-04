import Foundation
import TerminalKit

/// Every repository in the home folder, read from its own files: the
/// branch, where it stands against its upstream, stashes, other branches,
/// worktrees and the last fetch. Uncommitted changes and how many commits
/// two branches are apart live in git's object database, which needs git to
/// read; they are not shown.
///
/// git keeps no list of a machine's repositories (maintenance.repo holds only
/// those registered for background maintenance), so they are found on disk.
enum GitArea {
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    static func report() -> Report {
        var repositories: [GitRepository] = []
        findRepositories(in: home) { folder in
            if let repository = GitRepository(workTree: folder) { repositories.append(repository) }
        }
        repositories.sort { $0.workTree.path < $1.workTree.path }
        guard !repositories.isEmpty else {
            return Report(area: "git", sections: [Section(title: "Repositories", rows: [Row("Repositories", "none in the home folder")])])
        }

        // One table per folder that holds repositories, in path order.
        let byFolder = Dictionary(grouping: repositories) { $0.workTree.deletingLastPathComponent().path }
        var sections = byFolder.keys.sorted().map { folder in
            Section(
                title: shown(folder),
                table: Table(["Repository", "Branch", "Upstream", "Last fetch", "Stashes"], byFolder[folder]!.map { row(for: $0) }))
        }
        let others = repositories.flatMap(otherBranches)
        // Each record is titled by what it is about: a branch, a worktree's path.
        let branchRecords = others.map { [$0[1], $0[0], $0[2]] }
        if !others.isEmpty { sections.append(Section(title: "Other branches", table: Table(["Branch", "Repository", "Upstream"], branchRecords))) }
        let worktrees = repositories.flatMap(worktreeRows)
        let worktreeRecords = worktrees.map { [$0[3], $0[0], $0[1], $0[2]] }
        if !worktrees.isEmpty { sections.append(Section(title: "Worktrees", table: Table(["Path", "Repository", "Branch", "Folder"], worktreeRecords))) }
        return Report(area: "git", sections: sections)
    }

    /// One repository on one line: its branch, how it stands against its
    /// upstream, when it last fetched and how many stashes it keeps.
    static func row(for repository: GitRepository, now: Date = Date()) -> [String] {
        let name = repository.workTree.lastPathComponent
        guard !repository.usesReftable else { return [name, "reftable, not read", "", "", ""] }
        let branch: String
        let upstream: String
        switch repository.head {
        case .branch(let name)?:
            branch = name
            upstream = repository.resolve("refs/heads/\(name)") == nil ? "no commits yet" : describe(repository.tracking(of: name))
        case .detached(let commit)?: (branch, upstream) = ("detached at \(commit.prefix(7))", "none")
        case nil: (branch, upstream) = ("HEAD not readable", "none")
        }
        let fetch = repository.remotes.isEmpty
            ? "no remote"
            : repository.lastFetch.map { "\(Format.duration(now.timeIntervalSince($0))) ago" } ?? "never"
        return [name, branch, upstream, fetch, "\(repository.stashCount)"]
    }

    /// Branches not checked out whose upstream is gone or on another commit.
    static func otherBranches(_ repository: GitRepository) -> [[String]] {
        repository.branches.filter { $0 != repository.branch }.compactMap { branch in
            let tracking = repository.tracking(of: branch)
            if case .same = tracking { return nil }
            return [repository.workTree.lastPathComponent, branch, describe(tracking)]
        }
    }

    static func worktreeRows(_ repository: GitRepository) -> [[String]] {
        repository.worktrees.map { worktree in
            let head: String
            switch worktree.head {
            case .branch(let branch)?: head = branch
            case .detached(let commit)?: head = "detached at \(commit.prefix(7))"
            case nil: head = "HEAD not readable"
            }
            // A missing folder is an entry git keeps until it is pruned.
            return [repository.workTree.lastPathComponent, head, worktree.isMissing ? "missing" : "present", shown(worktree.path)]
        }
    }

    static func describe(_ tracking: GitRepository.Tracking) -> String {
        switch tracking {
        case .none: "none"
        case .gone(let upstream): "\(upstream) gone"
        case .same(let upstream): "same as \(upstream)"
        case .differs(let upstream): "differs from \(upstream)"
        }
    }

    private static func shown(_ path: String) -> String {
        path == home.path ? "~" : path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }

    /// Folders that hold application data, builds or downloaded
    /// dependencies: no repository of yours lives there, and they are large.
    static let skippedNames: Set<String> = ["node_modules", ".build", "DerivedData", ".Trash"]

    /// Every folder under `root` that holds a .git folder, nested ones
    /// included, ~/Library left out. A .git file marks a linked worktree or a
    /// submodule, which its own repository reports. Symbolic links are not
    /// followed and bundles (apps, virtual machines) are not looked into.
    static func findRepositories(in root: URL, _ found: (URL) -> Void) {
        guard let walk = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true })
        else { return }
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                values.isDirectory == true, values.isSymbolicLink != true
            else { continue }
            let name = url.lastPathComponent
            if name == ".git" {
                found(url.deletingLastPathComponent())
                walk.skipDescendants()
            } else if skippedNames.contains(name) || (walk.level == 1 && name == "Library") {
                // ~/Library is told by its depth: a path compared as text
                // can differ by a /private the enumerator adds.
                walk.skipDescendants()
            }
        }
    }
}
