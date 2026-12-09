import Foundation
import Testing
import BranchlineCore
@testable import Branchline

extension GitRepositoryTests {
    @MainActor
    struct RepositoryTrustStoreTests {
        @Test func addingAndRefreshingUntrustedRepositoryRunsNothingUntilTrusted() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("BranchlineTrustStore-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let scanRoot = root.appendingPathComponent("downloads")
            let repository = scanRoot.appendingPathComponent("prepared")
            let marker = root.appendingPathComponent("ran")
            try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
            try git(["init", "-b", "main"], at: repository)
            try git(["config", "user.name", "Branchline Test"], at: repository)
            try git(["config", "user.email", "branchline@example.test"], at: repository)
            try Data("a.txt filter=evil\n".utf8).write(to: repository.appendingPathComponent(".gitattributes"))
            try Data("one\n".utf8).write(to: repository.appendingPathComponent("a.txt"))
            try git(["add", "."], at: repository)
            try git(["commit", "-m", "initial"], at: repository)
            try git(["config", "filter.evil.clean", "touch '\(marker.path)'; cat"], at: repository)
            try Data("two\n".utf8).write(to: repository.appendingPathComponent("a.txt"))
            let path = repository.resolvingSymlinksInPath().path

            let suite = "RepositoryTrustStoreTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let catalog = RepositoryCatalogStore(defaults: defaults)
            catalog.save(RepositoryCatalog(repositories: [], scanRoots: [], selectedRepositoryPath: nil, autoFetchEnabled: false))
            let store = BranchlineStore(arguments: [], catalogStore: catalog)

            await store.scanFolder(scanRoot)
            #expect(await waitUntil { store.selectedRepositoryPath == path && store.commandReviews[path] != nil })
            await store.refreshAllStatuses()
            await store.refreshSelectedStatus()

            #expect(store.repositories.map(\.path) == [path])
            #expect(store.repositoryStatuses[path] == nil)
            #expect(store.commandReviews[path]?.commands.count == 1)
            #expect(!FileManager.default.fileExists(atPath: marker.path))

            await store.trustRepository(at: path)

            #expect(store.commandReviews[path] == nil)
            #expect(store.repositoryStatuses[path]?.changedFiles == 1)
            #expect(FileManager.default.fileExists(atPath: marker.path))
            let saved = catalog.load().trustedRepositoryCommands
            #expect(saved.count == 1 && saved.values.first?.count == 1)

            // A restarted app keeps the decision.
            let restarted = BranchlineStore(arguments: [], catalogStore: catalog)
            #expect(await waitUntil { restarted.repositoryStatuses[path] != nil })
            #expect(restarted.commandReviews[path] == nil)
        }

        @discardableResult
        private func git(_ arguments: [String], at directory: URL) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git"] + arguments
            process.currentDirectoryURL = directory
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
                throw NSError(domain: "RepositoryTrustStoreTests", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: String(decoding: stderr, as: UTF8.self)])
            }
            return String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private func waitUntil(timeout: Duration = .seconds(20), condition: @MainActor () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }
    }
}

/// Fingerprints for fixtures that configure their own helper programs, as if someone had reviewed and trusted them.
func trustedCommands(of repositories: [Repository]) async throws -> [String: [String]] {
    let client = GitClient()
    var trusted: [String: Set<String>] = [:]
    for repository in repositories { trusted = await client.trust(try await client.reviewCommands(repository)) }
    return trusted.mapValues { $0.sorted() }
}
