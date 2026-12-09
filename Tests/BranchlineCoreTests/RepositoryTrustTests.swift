import Foundation
import Testing
@testable import BranchlineCore

extension GitRepositoryTests {
    struct RepositoryTrustTests {
        @Test(.timeLimit(.minutes(1))) func hostileCleanFilterRunsNothingUntilTrusted() async throws {
            let fixture = try HostileRepository()
            defer { fixture.cleanUp() }
            let client = GitClient()

            let repository = try await client.validate(path: fixture.repository.path)
            await expectUntrusted { _ = try await client.status(repository) }
            await expectUntrusted { _ = try await client.pendingChanges(repository) }
            await expectUntrusted { _ = try await client.history(repository, limit: 10) }
            await expectUntrusted { _ = try await client.worktrees(repository) }
            await expectUntrusted { try await client.performBackgroundFetch(on: repository) }
            let sync = await client.synchronize([repository], mode: .background(autoPull: true), timeout: 10)
            #expect(sync.map(\.outcome) == [.failed])
            #expect(!fixture.markerExists)

            let review = try await client.reviewCommands(repository)
            #expect(review.commands == ["filter.evil.clean = \(fixture.filterCommand)"])
            #expect(!fixture.markerExists)

            await client.trust(review)
            let status = try await client.status(repository)
            #expect(status.changedFiles == 1)
            #expect(fixture.markerExists)
        }

        @Test(.timeLimit(.minutes(1))) func changedCommandsNeedTrustAgain() async throws {
            let fixture = try HostileRepository()
            defer { fixture.cleanUp() }
            let client = GitClient()
            let repository = Repository(path: fixture.repository.path)
            await client.trust(try await client.reviewCommands(repository))
            _ = try await client.status(repository)

            try fixture.git(["config", "filter.evil.clean", "cat"])
            try FileManager.default.removeItem(at: fixture.marker)
            await expectUntrusted { _ = try await client.status(repository) }

            let restored = GitClient(trustedCommands: await client.trustedCommandFingerprints)
            await expectUntrusted { _ = try await restored.status(repository) }
        }

        @Test(.timeLimit(.minutes(1))) func executableHooksNeedTrustButSamplesDoNot() async throws {
            let fixture = try HostileRepository(filter: false)
            defer { fixture.cleanUp() }
            let client = GitClient()
            let repository = Repository(path: fixture.repository.path)
            #expect(try await client.reviewCommands(repository).requiresTrust == false)
            _ = try await client.status(repository)

            let hook = fixture.repository.appendingPathComponent(".git/hooks/post-merge")
            try Data("#!/bin/sh\ntouch '\(fixture.marker.path)'\n".utf8).write(to: hook)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
            let review = try await client.reviewCommands(repository)
            #expect(review.commands == ["hook post-merge"])
            await expectUntrusted { _ = try await client.status(repository) }

            await client.trust(review)
            _ = try await client.status(repository)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: hook)
            await expectUntrusted { _ = try await client.status(repository) }
        }

        @Test func policyFlagsSettingsThatRunPrograms() {
            let flagged = [
                ("filter.lfs.clean", "git-lfs clean -- %f"), ("filter.x.process", "x"), ("diff.x.textconv", "x"),
                ("merge.x.driver", "x"), ("core.sshCommand", "ssh"), ("core.fsmonitor", "/tmp/x"),
                ("core.hooksPath", ".husky"), ("credential.helper", "x"), ("credential.https://h.test.helper", "x"),
                ("remote.origin.uploadpack", "x"), ("remote.origin.receivepack", "x"), ("remote.origin.vcs", "x"),
                ("gpg.program", "x"), ("gpg.ssh.defaultKeyCommand", "x"), ("protocol.ext.allow", "always"),
                ("protocol.allow", "always"), ("submodule.x.update", "!rm"), ("pager.log", "less"),
                ("sequence.editor", "x"), ("mergetool.x.path", "x"), ("core.alternateRefsCommand", "x")
            ]
            for (key, value) in flagged {
                #expect(RepositoryCommandPolicy.runsCommand(key: key, value: value), "\(key)")
            }
            let allowed = [
                ("core.fsmonitor", "false"), ("core.fsmonitor", "true"), ("core.bare", "false"), ("remote.origin.url", "x"),
                ("remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"), ("branch.main.merge", "refs/heads/main"),
                ("include.path", "../x"), ("includeIf.gitdir:/x/.path", "y"), ("protocol.ext.allow", "never"),
                ("submodule.x.update", "rebase"), ("pager.log", "false"), ("filter.lfs.required", "true"), ("user.name", "x")
            ]
            for (key, value) in allowed {
                #expect(!RepositoryCommandPolicy.runsCommand(key: key, value: value), "\(key)")
            }
        }

        private func expectUntrusted(_ body: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
            do {
                try await body()
                Issue.record("Expected Git to stay paused for an untrusted repository", sourceLocation: sourceLocation)
            } catch GitClientError.untrustedRepository {
            } catch {
                Issue.record("Unexpected error: \(error)", sourceLocation: sourceLocation)
            }
        }
    }
}

/// A repository that looks like a prepared folder: its own config defines a clean filter that leaves a marker.
private struct HostileRepository {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchlineTrust-\(UUID().uuidString)")
    var repository: URL { root.appendingPathComponent("repo") }
    var marker: URL { root.appendingPathComponent("ran") }
    var markerExists: Bool { FileManager.default.fileExists(atPath: marker.path) }
    var filterCommand: String { "touch '\(marker.path)'; cat" }

    init(filter: Bool = true) throws {
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try git(["init", "-b", "main"])
        try git(["config", "user.name", "Branchline Test"])
        try git(["config", "user.email", "branchline@example.test"])
        try Data("a.txt filter=evil\n".utf8).write(to: repository.appendingPathComponent(".gitattributes"))
        try Data("one\n".utf8).write(to: repository.appendingPathComponent("a.txt"))
        try git(["add", "."])
        try git(["commit", "-m", "initial"])
        try git(["remote", "add", "origin", root.appendingPathComponent("missing-remote").path])
        guard filter else { return }
        try git(["config", "filter.evil.clean", filterCommand])
        try Data("two\n".utf8).write(to: repository.appendingPathComponent("a.txt"))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func git(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.currentDirectoryURL = repository
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let stdout = output.fileHandleForReading.readDataToEndOfFile()
        let stderr = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "RepositoryTrustTests", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: stderr, as: UTF8.self)])
        }
        return String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension GitClient {
    /// Trusts a fixture's own helper settings, as someone would after reviewing them.
    func trustCurrentCommands(_ repository: Repository) async throws {
        trust(try await reviewCommands(repository))
    }
}
