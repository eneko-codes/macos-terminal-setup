import Foundation
import Testing

@testable import TerminalKit
@testable import prompt
@testable import status

/// git's files read without git, against invented repositories built on disk.
struct GitTests {
    /// A folder that removes itself, with files written by relative path.
    final class Folder {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("git-\(UUID().uuidString)")
        init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }

        func write(_ path: String, _ text: String) throws {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }

    static let commitA = String(repeating: "a", count: 40)
    static let commitB = String(repeating: "b", count: 40)

    /// A repository on main with an origin remote, main pushed and fetched.
    private func repository(head: String = "ref: refs/heads/main", main: String? = commitA, upstream: String? = commitA) throws -> Folder {
        let folder = Folder()
        try folder.write(".git/HEAD", head + "\n")
        try folder.write(".git/config", """
            [core]
            \trepositoryformatversion = 0
            [remote "origin"]
            \turl = git@example.com:user/example.git
            \tfetch = +refs/heads/*:refs/remotes/origin/*
            [branch "main"]
            \tremote = origin
            \tmerge = refs/heads/main
            """)
        if let main { try folder.write(".git/refs/heads/main", main + "\n") }
        if let upstream { try folder.write(".git/refs/remotes/origin/main", upstream + "\n") }
        return folder
    }

    // MARK: Configuration

    @Test func configReadsSectionsSubsectionsAndValuesAsGitDoes() {
        let config = GitConfig(text: #"""
            # a comment
            [Core]
            \tBare = false ; trailing comment
            \tfilemode
            [remote "Origin"]
            \tfetch = +refs/heads/*:refs/remotes/Origin/*
            \tfetch = +refs/tags/*:refs/tags/*
            [branch "with \"quote\" and ]"]
            \tremote = .
            [section.Sub]
            \tkey = "  quoted # not a comment  "   # a comment
            \tescaped = tab\there\\ "and \"quote\""
            \tcontinued = first \
            second
            [user] name = Example User
            """#.replacingOccurrences(of: "\\t", with: "\t"))
        #expect(config.value("core.bare") == "false")
        #expect(config.value("CORE.FILEMODE") == "true")
        #expect(config.values("remote.Origin.fetch").count == 2)
        #expect(config.values("remote.origin.fetch").isEmpty)
        #expect(config.subsections(of: "remote") == ["Origin"])
        #expect(config.value(#"branch.with "quote" and ].remote"#) == ".")
        // The older dotted form lower-cases its subsection.
        #expect(config.value("section.sub.key") == "  quoted # not a comment  ")
        #expect(config.value("section.sub.escaped") == "tab\there\\ and \"quote\"")
        #expect(config.value("section.sub.continued") == "first second")
        #expect(config.value("user.name") == "Example User")
    }

    @Test func theLastValueOfAKeyWins() {
        #expect(GitConfig(text: "[user]\n\tname = first\n[user]\n\tname = second\n").value("user.name") == "second")
    }

    @Test func includedFilesAddTheirKeys() throws {
        let folder = Folder()
        try folder.write("extra.config", "[user]\n\temail = user@example.com\n")
        try folder.write("config", "[user]\n\tname = Example\n[include]\n\tpath = extra.config\n")
        let config = GitConfig(file: folder.url.appendingPathComponent("config"))
        #expect(config.value("user.email") == "user@example.com")
        #expect(config.value("user.name") == "Example")
    }

    /// Lines git would refuse are skipped, never a crash: a bare "=", or a
    /// value with no name.
    @Test func linesWithNoNameAreSkipped() {
        let config = GitConfig(text: "[core]\n=\n= value\n\tbare = false\n")
        #expect(config.entries == ["core.bare": ["false"]])
    }

    /// A comment runs to the end of its line: a backslash in one does not
    /// pull the next line into it.
    @Test func aBackslashInACommentContinuesNothing() {
        let config = GitConfig(text: "[core]\n# a comment \\\n[user]\n\tname = Example # note \\\n\temail = user@example.com\n")
        #expect(config.value("user.name") == "Example")
        #expect(config.value("user.email") == "user@example.com")
    }

    @Test func aMissingConfigFileHasNoEntries() {
        #expect(GitConfig(file: URL(fileURLWithPath: "/nonexistent/config")).entries.isEmpty)
    }

    // MARK: Refs

    @Test(arguments: [
        ("refs/heads/main", "+refs/heads/*:refs/remotes/origin/*", "refs/remotes/origin/main"),
        ("refs/heads/feature/x", "refs/heads/*:refs/remotes/origin/*", "refs/remotes/origin/feature/x"),
        ("refs/heads/main", "refs/heads/main:refs/remotes/origin/main", "refs/remotes/origin/main"),
        ("refs/heads/main", "refs/heads/other:refs/remotes/origin/other", nil),
        ("refs/heads/a-dev", "refs/heads/*-dev:refs/remotes/origin/*", "refs/remotes/origin/a"),
        ("refs/heads/main", "^refs/heads/main", nil),
        ("refs/heads/main", "refs/heads/main", nil),
    ] as [(String, String, String?)])
    func fetchRefspecsMapARefToItsRemoteTrackingRef(ref: String, refspec: String, destination: String?) {
        #expect(GitRepository.map(ref, through: refspec) == destination)
    }

    @Test func packedRefsSkipTheHeaderAndPeeledTags() {
        let refs = GitRepository.packedRefs("""
            # pack-refs with: peeled fully-peeled sorted
            \(Self.commitA) refs/heads/main
            \(Self.commitB) refs/tags/v1
            ^\(Self.commitA)
            """)
        #expect(refs == ["refs/heads/main": Self.commitA, "refs/tags/v1": Self.commitB])
    }

    @Test func aBranchFollowingItsUpstreamComparesTheirCommits() throws {
        let same = try repository()
        #expect(GitRepository(workTree: same.url)?.tracking(of: "main") == .same("origin/main"))
        let differs = try repository(upstream: Self.commitB)
        #expect(GitRepository(workTree: differs.url)?.tracking(of: "main") == .differs("origin/main"))
        let gone = try repository(upstream: nil)
        #expect(GitRepository(workTree: gone.url)?.tracking(of: "main") == .gone("origin/main"))
        #expect(GitRepository(workTree: same.url)?.tracking(of: "other") == GitRepository.Tracking.none)
    }

    @Test func refsAreFoundLooseOrPacked() throws {
        let folder = try repository(main: nil, upstream: nil)
        try folder.write(".git/packed-refs", "\(Self.commitA) refs/heads/main\n\(Self.commitA) refs/remotes/origin/main\n")
        try folder.write(".git/refs/heads/feature/x", Self.commitB + "\n")
        let repository = try #require(GitRepository(workTree: folder.url))
        #expect(repository.branches == ["feature/x", "main"])
        #expect(repository.tracking(of: "main") == .same("origin/main"))
        #expect(repository.remotes == ["origin"])
    }

    @Test func aBranchFollowingALocalBranchUsesItDirectly() throws {
        let folder = try repository()
        try folder.write(".git/refs/heads/topic", Self.commitB + "\n")
        try folder.write(".git/config", "[branch \"topic\"]\n\tremote = .\n\tmerge = refs/heads/main\n")
        #expect(GitRepository(workTree: folder.url)?.tracking(of: "topic") == .differs("main"))
    }

    @Test func reftableRepositoriesAreRecognisedAndNotRead() throws {
        let folder = try repository()
        try folder.write(".git/config", "[extensions]\n\trefStorage = reftable\n")
        let repository = try #require(GitRepository(workTree: folder.url))
        #expect(repository.usesReftable)
        #expect(GitArea.row(for: repository)[1] == "reftable, not read")
    }

    // MARK: Worktrees and stashes

    @Test func aLinkedWorktreeReadsItsOwnHeadAndTheSharedRefs() throws {
        let main = try repository()
        try main.write(".git/refs/heads/topic", Self.commitB + "\n")
        let linked = Folder()
        try linked.write(".git", "gitdir: \(main.url.path)/.git/worktrees/topic\n")
        try main.write(".git/worktrees/topic/HEAD", "ref: refs/heads/topic\n")
        try main.write(".git/worktrees/topic/commondir", "../..\n")
        try main.write(".git/worktrees/topic/gitdir", linked.url.appendingPathComponent(".git").path + "\n")
        try main.write(".git/worktrees/gone/HEAD", "\(Self.commitA)\n")
        try main.write(".git/worktrees/gone/gitdir", "/nonexistent/example/.git\n")

        let worktree = try #require(GitRepository(workTree: linked.url))
        #expect(worktree.branch == "topic")
        #expect(worktree.resolve("refs/heads/topic") == Self.commitB)
        let worktrees = try #require(GitRepository(workTree: main.url)).worktrees
        #expect(worktrees == [
            GitRepository.Worktree(path: "/nonexistent/example", head: .detached(Self.commitA), isMissing: true),
            GitRepository.Worktree(path: linked.url.path, head: .branch("topic"), isMissing: false),
        ])
    }

    /// With worktree.useRelativePaths, gitdir is relative to the worktree's
    /// entry under .git/worktrees, not to the current folder.
    @Test func aRelativeWorktreePathIsReadFromItsEntry() throws {
        let main = try repository()
        try main.write("linked/.git", "gitdir: ../.git/worktrees/linked\n")
        try main.write(".git/worktrees/linked/HEAD", "ref: refs/heads/main\n")
        try main.write(".git/worktrees/linked/gitdir", "../../../linked/.git\n")
        let worktrees = try #require(GitRepository(workTree: main.url)).worktrees
        #expect(worktrees == [
            GitRepository.Worktree(path: main.url.appendingPathComponent("linked").standardizedFileURL.path, head: .branch("main"), isMissing: false)
        ])
    }

    @Test func stashesAreTheLinesOfTheStashReflog() throws {
        let folder = try repository()
        #expect(GitRepository(workTree: folder.url)?.stashCount == 0)
        try folder.write(".git/logs/refs/stash", "a b user 1 +0000\tWIP\nc d user 2 +0000\tWIP\n")
        #expect(GitRepository(workTree: folder.url)?.stashCount == 2)
    }

    @Test func lastFetchIsTheNewestOfFetchHeadAndTheRemoteReflogs() throws {
        let folder = try repository()
        let repository = try #require(GitRepository(workTree: folder.url))
        #expect(repository.lastFetch == nil)

        // A clone: no FETCH_HEAD, only the reflog of the remote branch.
        try folder.write(".git/logs/refs/remotes/origin/main", "clone\n")
        let reflog = folder.url.appendingPathComponent(".git/logs/refs/remotes/origin/main").path
        let cloned = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: cloned], ofItemAtPath: reflog)
        #expect(repository.lastFetch == cloned)

        // A later fetch that moved nothing touches only FETCH_HEAD.
        try folder.write(".git/FETCH_HEAD", "")
        let fetched = Date(timeIntervalSince1970: 1_800_000_000)
        try FileManager.default.setAttributes([.modificationDate: fetched], ofItemAtPath: folder.url.appendingPathComponent(".git/FETCH_HEAD").path)
        #expect(repository.lastFetch == fetched)
    }

    @Test func aFolderWithoutGitIsNotARepository() throws {
        #expect(GitRepository(workTree: Folder().url) == nil)
        let broken = Folder()
        try broken.write(".git", "not a gitdir line\n")
        #expect(GitRepository(workTree: broken.url) == nil)
    }

    // MARK: status git

    @Test func rowNamesTheBranchItsUpstreamAndStashes() throws {
        let folder = try repository(upstream: Self.commitB)
        try folder.write(".git/logs/refs/stash", "a\nb\n")
        try folder.write(".git/refs/heads/old", Self.commitA + "\n")
        try folder.write(".git/config", """
            [remote "origin"]
            \tfetch = +refs/heads/*:refs/remotes/origin/*
            [branch "main"]
            \tremote = origin
            \tmerge = refs/heads/main
            [branch "old"]
            \tremote = origin
            \tmerge = refs/heads/old
            """)
        let now = Date()
        try folder.write(".git/FETCH_HEAD", "")
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-90_000)], ofItemAtPath: folder.url.appendingPathComponent(".git/FETCH_HEAD").path)

        let repository = try #require(GitRepository(workTree: folder.url))
        #expect(GitArea.row(for: repository, now: now) == [folder.url.lastPathComponent, "main", "differs from origin/main", "1d 1h ago", "2"])
        #expect(GitArea.otherBranches(repository) == [[folder.url.lastPathComponent, "old", "origin/old gone"]])
    }

    @Test func rowSaysWhatItCannotCompare() throws {
        let empty = try repository(main: nil, upstream: nil)
        try empty.write(".git/config", "")
        let emptyRow = GitArea.row(for: try #require(GitRepository(workTree: empty.url)))
        #expect(Array(emptyRow.dropFirst()) == ["main", "no commits yet", "no remote", "0"])

        let detached = try repository(head: Self.commitA)
        let detachedRow = GitArea.row(for: try #require(GitRepository(workTree: detached.url)))
        #expect(Array(detachedRow.dropFirst()) == ["detached at aaaaaaa", "none", "never", "0"])
    }

    /// A home folder with repositories where the walk must find them and
    /// where it must not look.
    @Test func theWalkFindsNestedRepositoriesAndSkipsWhatItShould() throws {
        let root = Folder()
        for path in [
            "Code/one/.git/HEAD", "Code/one/vendor/two/.git/HEAD", "Desktop/three/.git/objects/x",
            "Code/web/node_modules/dependency/.git/HEAD", "Code/swift/.build/checkouts/package/.git/HEAD",
            "Library/Application Support/app/.git/HEAD", "Applications/Tool.app/Contents/.git/HEAD",
        ] {
            try root.write(path, "")
        }
        // A linked worktree: .git is a file.
        try root.write("Code/one-topic/.git", "gitdir: ../one/.git/worktrees/one-topic\n")
        // A link back into a repository must not report it twice.
        try FileManager.default.createSymbolicLink(
            at: root.url.appendingPathComponent("Code/link"), withDestinationURL: root.url.appendingPathComponent("Code/one"))

        var found: [String] = []
        // The enumerator may add /private in front of the temporary folder.
        GitArea.findRepositories(in: root.url) { found.append($0.path.components(separatedBy: root.url.lastPathComponent).last ?? "") }
        #expect(found.sorted() == ["/Code/one", "/Code/one/vendor/two", "/Desktop/three"])
    }

    // MARK: The prompt

    @Test func promptChipsShowTheBranchAndWhatDiffers() throws {
        let sameFolder = try repository()
        let sameChips = Prompt.gitChips(try #require(GitRepository(workTree: sameFolder.url)))
        #expect(sameChips.contains("main"))
        #expect(!sameChips.contains("origin/main"))

        let differs = try repository(upstream: Self.commitB)
        #expect(Prompt.gitChips(try #require(GitRepository(workTree: differs.url))).contains("origin/main"))
        let gone = try repository(upstream: nil)
        #expect(Prompt.gitChips(try #require(GitRepository(workTree: gone.url))).contains("origin/main gone"))
        // main differs from its upstream, but a detached HEAD is on no branch,
        // so no upstream is shown.
        let detached = try repository(head: Self.commitA, upstream: Self.commitB)
        let detachedChips = Prompt.gitChips(try #require(GitRepository(workTree: detached.url)))
        #expect(detachedChips.contains("detached"))
        #expect(!detachedChips.contains("origin/main"))
        let empty = try repository(main: nil)
        #expect(Prompt.gitChips(try #require(GitRepository(workTree: empty.url))).contains("no commits"))
    }

    @Test func promptUsesTheMainAccentForThePlaceAndCaret() throws {
        let prompt = Prompt.render(directory: FileManager.default.homeDirectoryForCurrentUser.path, exitStatus: 0, elapsed: 5)
        #expect(prompt.left.contains("%{\u{1B}[\(Palette.Code.brand)m%}~"))
        #expect(prompt.left.contains("%{\u{1B}[\(Palette.Code.brand)m%}›"))
        // A failed command turns the caret red.
        let failed = Prompt.render(directory: "/", exitStatus: 1, elapsed: 0)
        #expect(failed.left.contains("%{\u{1B}[\(Palette.Code.failure)m%}›"))
    }

    /// zsh captures the prompt, so the conventions come from the environment:
    /// NO_COLOR keeps the weight, TERM=dumb leaves plain text.
    @Test func promptFollowsNoColorAndDumbTerminals() {
        let weight = Prompt.render(
            directory: "/", exitStatus: 1, elapsed: 5, palette: Terminal.palette(isInteractive: true, environment: ["NO_COLOR": "1"]))
        #expect(weight.left.contains("%{\u{1B}[1m%}›"))
        #expect(!(weight.left + weight.right).contains("[3") && !(weight.left + weight.right).contains("[9"))
        let plain = Prompt.render(
            directory: "/", exitStatus: 0, elapsed: 5, palette: Terminal.palette(isInteractive: true, environment: ["TERM": "dumb"]))
        #expect(!(plain.left + plain.right).contains("\u{1B}"))
        #expect(!(plain.left + plain.right).contains("%{"))
        #expect(plain.left == "\n/ \n› ")
    }

    @Test func promptEscapesPercentSignsInBranchNames() throws {
        let folder = try repository(head: "ref: refs/heads/50%")
        #expect(Prompt.gitChips(try #require(GitRepository(workTree: folder.url))).contains("50%%"))
    }

    @Test func promptShortensDeepFoldersAndTheHomeFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(Prompt.shortened(home) == "~")
        #expect(Prompt.shortened(home + "/Code") == "~/Code")
        #expect(Prompt.shortened(home + "/Code/example/Sources") == "…/Code/example/Sources")
        #expect(Prompt.shortened(home + "other") == home + "other")
        #expect(Prompt.shortened("/") == "/")
    }

    @Test func promptDurationStartsAtTwoSeconds() {
        #expect(Prompt.duration(1.9) == nil)
        #expect(Prompt.duration(2) == "2s")
        #expect(Prompt.duration(3723) == "1h 2m")
        #expect(Prompt.duration(3600) == "1h")
    }
}
