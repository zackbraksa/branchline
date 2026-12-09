import Foundation
import CryptoKit

/// Repository-local settings and hooks that would make Git run another program.
public struct RepositoryCommandReview: Hashable, Sendable {
    public let repositoryPath: String
    public let commonDirectory: String
    /// Readable descriptions, such as `filter.lfs.clean = git-lfs clean -- %f` or `hook post-merge`.
    public let commands: [String]
    /// Changes whenever a listed setting or hook changes, so trust does not carry over to new commands.
    public let fingerprint: String

    public var requiresTrust: Bool { !commands.isEmpty }

    public init(repositoryPath: String, commonDirectory: String, commands: [String], fingerprint: String) {
        self.repositoryPath = repositoryPath
        self.commonDirectory = commonDirectory
        self.commands = commands
        self.fingerprint = fingerprint
    }
}

enum RepositoryCommandPolicy {
    private static let commandVariables: Set<String> = [
        "clean", "smudge", "process", "textconv", "driver", "helper", "uploadpack", "receivepack",
        "program", "external", "vcs", "packobjectshook", "difffilter", "editor", "askpass", "pager",
        "hookspath", "gitproxy", "browser", "smtpserver"
    ]
    private static let booleans: Set<String> = ["", "true", "false", "yes", "no", "on", "off", "1", "0"]

    /// Whether a repository-scoped setting names a program Git may run. Errs toward asking.
    static func runsCommand(key: String, value: String) -> Bool {
        let lower = key.lowercased()
        guard let first = lower.firstIndex(of: "."), let last = lower.lastIndex(of: ".") else { return false }
        let section = String(lower[..<first])
        let variable = String(lower[lower.index(after: last)...])
        let normalized = value.trimmingCharacters(in: .whitespaces).lowercased()
        switch section {
        case "include", "includeif":
            // Included files are listed with their own entries.
            return false
        case "pager":
            return !booleans.contains(normalized)
        case "protocol":
            // The ext transport runs arbitrary commands.
            if lower == "protocol.allow" { return normalized == "always" }
            if lower == "protocol.ext.allow" { return normalized != "never" }
            return false
        case "submodule":
            return variable == "update" && value.hasPrefix("!")
        case "mergetool", "difftool", "man":
            if variable == "path" { return true }
        case "core":
            // `true` selects Git's own fsmonitor daemon rather than a configured program.
            if variable == "fsmonitor" { return !booleans.contains(normalized) }
        default:
            break
        }
        return commandVariables.contains(variable) || variable.hasSuffix("command") || variable.hasSuffix("cmd")
    }

    static func fingerprint(_ lines: [String]) -> String {
        var hash = SHA256()
        for line in lines.sorted() { hash.update(data: Data((line + "\0").utf8)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
