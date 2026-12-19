// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated struct HTTPSRemoteOrigin: Equatable, Hashable, Sendable {
    let scheme: String
    let host: String
    let port: Int?

    var origin: String {
        "\(scheme)://\(host)\(port.map { ":\($0)" } ?? "")/"
    }

    var configKey: String { "http.\(origin).sslVerify" }

    init?(remoteURL: String) {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let rawHost = components.host, !rawHost.isEmpty,
              !rawHost.contains("*"),
              components.port.map({ (1...65535).contains($0) }) ?? true,
              let normalizedHost = Self.normalizeHost(rawHost) else {
            return nil
        }
        scheme = "https"
        host = normalizedHost
        port = components.port == 443 ? nil : components.port
    }

    /// Builds a credential-free URL suitable for `git config --get-urlmatch`:
    /// keeps any username (without password), normalizes the host to ASCII punycode
    /// or bracketed IPv6, omits default port 443, and preserves the path.
    static func urlmatchTarget(for remoteURL: String) -> String? {
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let origin = HTTPSRemoteOrigin(remoteURL: trimmed),
              let components = URLComponents(string: trimmed) else {
            return nil
        }
        let userPrefix: String
        if let user = components.percentEncodedUser, !user.isEmpty {
            userPrefix = "\(user)@"
        } else {
            userPrefix = ""
        }
        let portSuffix = origin.port.map { ":\($0)" } ?? ""
        let rawPath = components.percentEncodedPath
        let path = rawPath.isEmpty ? "/" : (rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)")
        return "\(origin.scheme)://\(userPrefix)\(origin.host)\(portSuffix)\(path)"
    }

    /// Returns whether a Git config key from `http.*.sslverify` (such as `http.sslverify`
    /// or `http.https://example.com/team/.sslverify`) applies to `remoteURL` under Git's
    /// `http.<url>.*` urlmatch rules.
    static func configKeyMatches(_ key: String, remoteURL: String) -> Bool {
        let trimmedTarget = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let targetOrigin = HTTPSRemoteOrigin(remoteURL: trimmedTarget),
              let targetComponents = URLComponents(string: trimmedTarget) else {
            return false
        }
        let lowerKey = key.lowercased()
        if lowerKey == "http.sslverify" {
            return true
        }
        guard lowerKey.hasPrefix("http."), lowerKey.hasSuffix(".sslverify") else {
            return false
        }
        let patternStart = key.index(key.startIndex, offsetBy: 5)
        let patternEnd = key.index(key.endIndex, offsetBy: -10)
        guard patternStart < patternEnd else { return false }
        let patternString = String(key[patternStart..<patternEnd])
        guard let patternComponents = URLComponents(string: patternString),
              patternComponents.scheme?.lowercased() == "https",
              let rawPatternHost = patternComponents.host, !rawPatternHost.isEmpty else {
            return false
        }
        let patternPort = patternComponents.port == 443 ? nil : patternComponents.port
        guard patternPort == targetOrigin.port else { return false }

        guard hostPatternMatches(rawPatternHost, targetHost: targetOrigin.host) else {
            return false
        }

        if let patternUser = patternComponents.user, !patternUser.isEmpty {
            guard targetComponents.user == patternUser else { return false }
        }

        let patternPath = normalizedMatchPath(patternComponents.path)
        if patternPath.isEmpty {
            return true
        }
        let targetPath = normalizedMatchPath(targetComponents.path)
        return targetPath == patternPath || targetPath.hasPrefix(patternPath + "/")
    }

    private static func normalizeHost(_ rawHost: String) -> String? {
        let normalized: String
        if rawHost.hasPrefix("[") && rawHost.hasSuffix("]") {
            normalized = rawHost.lowercased()
        } else if rawHost.contains(":") {
            normalized = "[\(rawHost.lowercased())]"
        } else {
            // NSURL(string:) performs IDNA ASCII/punycode encoding for Unicode hostnames,
            // matching the ASCII hostnames required by Git's urlmatch.
            let candidate = NSURL(string: "https://\(rawHost)/")?.host ?? rawHost
            normalized = candidate.lowercased()
        }
        guard !normalized.isEmpty,
              normalized.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }) else {
            return nil
        }
        return normalized
    }

    private static func hostPatternMatches(_ rawPatternHost: String, targetHost: String) -> Bool {
        if rawPatternHost.hasPrefix("*.") {
            let suffixRaw = String(rawPatternHost.dropFirst(2))
            guard !suffixRaw.isEmpty,
                  !suffixRaw.contains("*"),
                  let normalizedSuffixHost = normalizeHost(suffixRaw) else {
                return false
            }
            let suffix = "." + normalizedSuffixHost
            guard targetHost.hasSuffix(suffix) else { return false }
            let prefix = targetHost.dropLast(suffix.count)
            return !prefix.isEmpty && !prefix.contains(".")
        }
        guard !rawPatternHost.contains("*"),
              let normalizedPatternHost = normalizeHost(rawPatternHost) else {
            return false
        }
        return normalizedPatternHost == targetHost
    }

    private static func normalizedMatchPath(_ path: String) -> String {
        var trimmed = path
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}

nonisolated struct GitSSLVerificationEntry: Equatable, Sendable, Identifiable {
    let scope: String
    let origin: String
    let key: String
    let value: String
    let isImplicitTrue: Bool

    init(scope: String, origin: String, key: String, value: String, isImplicitTrue: Bool = false) {
        self.scope = scope
        self.origin = origin
        self.key = key
        self.value = value
        self.isImplicitTrue = isImplicitTrue
    }

    var id: String { "\(scope)|\(origin)|\(key)|\(value)|\(isImplicitTrue)" }

    var displayValue: String {
        if isImplicitTrue { return "true (implicit)" }
        if value.isEmpty { return "\"\" (false)" }
        return value
    }

    var scopeDisplayName: String {
        switch scope {
        case "local": "Repository (local)"
        case "worktree": "Worktree (overrides local)"
        case "global": "Global"
        case "system": "System"
        case "command": "Command"
        default: scope
        }
    }
}

nonisolated struct RepositorySSLVerificationState: Equatable, Sendable {
    let origin: HTTPSRemoteOrigin
    /// Whether the exact repository-local managed key (`http.<origin>.sslVerify`) is set to false.
    let isExceptionEnabled: Bool
    /// Parsed boolean value of the exact repository-local managed key, if present.
    let localManagedValue: Bool?
    /// Effective `http.sslVerify` boolean resolved by Git (`--type=bool --get-urlmatch`), or `nil` when unset (defaults to true).
    let effectiveSSLVerify: Bool?
    /// Matching inherited entries (global, system, command, etc.) that apply to this remote URL.
    let inheritedEntries: [GitSSLVerificationEntry]
    /// Other matching repository-local or worktree entries (excluding the active managed exception entry).
    let otherLocalEntries: [GitSSLVerificationEntry]

    var isVerificationEffectivelyEnabled: Bool {
        effectiveSSLVerify ?? true
    }
}

nonisolated struct RemoteSSLVerificationEndpoint: Equatable, Sendable, Identifiable {
    enum Role: Equatable, Sendable {
        case fetchAndPush
        case fetch
        case push

        var originLabel: String {
            switch self {
            case .fetchAndPush: "Covered origin"
            case .fetch: "Fetch origin"
            case .push: "Push origin"
            }
        }
    }

    let role: Role
    let remoteURL: String
    let state: RepositorySSLVerificationState

    var id: String { "\(role)-\(state.origin.origin)" }
}

nonisolated struct RemoteSSLVerificationOverview: Equatable, Sendable {
    let fetchURL: String
    let pushURL: String
    let endpoints: [RemoteSSLVerificationEndpoint]
    let hasNonHTTPSFetchURL: Bool
    let hasNonHTTPSPushURL: Bool
}

extension GitStatusService {
    func repositorySSLVerificationState(
        remoteURL: String,
        in repositoryURL: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> RepositorySSLVerificationState? {
        guard let origin = HTTPSRemoteOrigin(remoteURL: remoteURL),
              let urlmatchTarget = HTTPSRemoteOrigin.urlmatchTarget(for: remoteURL) else {
            return nil
        }

        let localManagedValue: Bool?
        do {
            let rawLocal = try await runGit(
                arguments: ["config", "--local", "--type=bool", "--get", origin.configKey],
                in: repositoryURL,
                environment: environment
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            localManagedValue = Self.parseGitBoolean(rawLocal)
        } catch GitError.commandFailed(let message) where message.isEmpty {
            localManagedValue = nil
        }

        let effectiveSSLVerify: Bool?
        do {
            let rawEffective = try await runGit(
                arguments: ["config", "--type=bool", "--get-urlmatch", "http.sslVerify", urlmatchTarget],
                in: repositoryURL,
                environment: environment
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            effectiveSSLVerify = Self.parseGitBoolean(rawEffective)
        } catch GitError.commandFailed(let message) where message.isEmpty {
            effectiveSSLVerify = nil
        }

        let isExceptionEnabled = localManagedValue == false

        let rawRegexpOutput: String
        do {
            rawRegexpOutput = try await runGit(
                arguments: ["config", "-z", "--show-origin", "--show-scope", "--get-regexp", #"^http(\..*)?\.sslverify$"#],
                in: repositoryURL,
                environment: environment
            )
        } catch GitError.commandFailed(let message) where message.isEmpty {
            return RepositorySSLVerificationState(
                origin: origin,
                isExceptionEnabled: isExceptionEnabled,
                localManagedValue: localManagedValue,
                effectiveSSLVerify: effectiveSSLVerify,
                inheritedEntries: [],
                otherLocalEntries: []
            )
        }

        let allEntries = Self.parseNullSeparatedSSLConfig(rawRegexpOutput)
        let managedKeyLower = origin.configKey.lowercased()
        var inherited: [GitSSLVerificationEntry] = []
        var otherLocal: [GitSSLVerificationEntry] = []

        for entry in allEntries {
            guard HTTPSRemoteOrigin.configKeyMatches(entry.key, remoteURL: remoteURL) else { continue }
            if entry.scope == "local" {
                if isExceptionEnabled && entry.key == managedKeyLower {
                    continue
                }
                otherLocal.append(entry)
            } else if entry.scope == "worktree" {
                otherLocal.append(entry)
            } else {
                inherited.append(entry)
            }
        }

        return RepositorySSLVerificationState(
            origin: origin,
            isExceptionEnabled: isExceptionEnabled,
            localManagedValue: localManagedValue,
            effectiveSSLVerify: effectiveSSLVerify,
            inheritedEntries: inherited,
            otherLocalEntries: otherLocal
        )
    }

    func repositorySSLVerificationOverview(
        fetchURL: String,
        pushURL: String,
        in repositoryURL: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> RemoteSSLVerificationOverview {
        let trimmedFetch = fetchURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPush = pushURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePush = trimmedPush.isEmpty ? trimmedFetch : trimmedPush

        let fetchOrigin = HTTPSRemoteOrigin(remoteURL: trimmedFetch)
        let pushOrigin = HTTPSRemoteOrigin(remoteURL: effectivePush)

        var endpoints: [RemoteSSLVerificationEndpoint] = []
        let hasNonHTTPSFetchURL = !trimmedFetch.isEmpty && fetchOrigin == nil
        let hasNonHTTPSPushURL = !effectivePush.isEmpty && pushOrigin == nil

        if let fetchOrigin, let pushOrigin {
            if fetchOrigin == pushOrigin {
                if let state = try await repositorySSLVerificationState(
                    remoteURL: trimmedFetch,
                    in: repositoryURL,
                    environment: environment
                ) {
                    endpoints.append(RemoteSSLVerificationEndpoint(
                        role: .fetchAndPush,
                        remoteURL: trimmedFetch,
                        state: state
                    ))
                }
            } else {
                if let fetchState = try await repositorySSLVerificationState(
                    remoteURL: trimmedFetch,
                    in: repositoryURL,
                    environment: environment
                ) {
                    endpoints.append(RemoteSSLVerificationEndpoint(
                        role: .fetch,
                        remoteURL: trimmedFetch,
                        state: fetchState
                    ))
                }
                if let pushState = try await repositorySSLVerificationState(
                    remoteURL: effectivePush,
                    in: repositoryURL,
                    environment: environment
                ) {
                    endpoints.append(RemoteSSLVerificationEndpoint(
                        role: .push,
                        remoteURL: effectivePush,
                        state: pushState
                    ))
                }
            }
        } else if fetchOrigin != nil {
            if let fetchState = try await repositorySSLVerificationState(
                remoteURL: trimmedFetch,
                in: repositoryURL,
                environment: environment
            ) {
                endpoints.append(RemoteSSLVerificationEndpoint(
                    role: hasNonHTTPSPushURL ? .fetch : .fetchAndPush,
                    remoteURL: trimmedFetch,
                    state: fetchState
                ))
            }
        } else if pushOrigin != nil {
            if let pushState = try await repositorySSLVerificationState(
                remoteURL: effectivePush,
                in: repositoryURL,
                environment: environment
            ) {
                endpoints.append(RemoteSSLVerificationEndpoint(
                    role: .push,
                    remoteURL: effectivePush,
                    state: pushState
                ))
            }
        }

        return RemoteSSLVerificationOverview(
            fetchURL: trimmedFetch,
            pushURL: effectivePush,
            endpoints: endpoints,
            hasNonHTTPSFetchURL: hasNonHTTPSFetchURL,
            hasNonHTTPSPushURL: hasNonHTTPSPushURL
        )
    }

    func setRepositorySSLVerificationException(
        remoteURL: String,
        enabled: Bool,
        in repositoryURL: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws {
        guard let origin = HTTPSRemoteOrigin(remoteURL: remoteURL) else {
            throw GitError.commandFailed("Choose an HTTPS remote to change certificate verification.")
        }
        if enabled {
            _ = try await runGit(
                arguments: ["config", "--local", "--replace-all", origin.configKey, "false"],
                in: repositoryURL,
                environment: environment
            )
        } else {
            do {
                _ = try await runGit(
                    arguments: ["config", "--local", "--unset-all", origin.configKey],
                    in: repositoryURL,
                    environment: environment
                )
            } catch GitError.commandFailed(let message) where message.isEmpty {
                // The exact entry was already absent.
            }
        }
    }

    /// Parses `git config -z --show-origin --show-scope --get-regexp` output.
    /// Each entry is 3 NUL-terminated fields: `scope\0origin\0key[\nvalue]\0`.
    /// When no `\n` appears in the third field, the key is a bare boolean (implicit `true`).
    nonisolated static func parseNullSeparatedSSLConfig(_ output: String) -> [GitSSLVerificationEntry] {
        guard !output.isEmpty else { return [] }
        var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if fields.last == "" {
            fields.removeLast()
        }
        var entries: [GitSSLVerificationEntry] = []
        var index = 0
        while index + 2 < fields.count {
            let scope = fields[index]
            let origin = fields[index + 1]
            let keyValue = fields[index + 2]
            index += 3

            if let newlineIndex = keyValue.firstIndex(of: "\n") {
                let key = String(keyValue[..<newlineIndex])
                let value = String(keyValue[keyValue.index(after: newlineIndex)...])
                entries.append(GitSSLVerificationEntry(
                    scope: scope,
                    origin: origin,
                    key: key,
                    value: value,
                    isImplicitTrue: false
                ))
            } else if !keyValue.isEmpty {
                entries.append(GitSSLVerificationEntry(
                    scope: scope,
                    origin: origin,
                    key: keyValue,
                    value: "true",
                    isImplicitTrue: true
                ))
            }
        }
        return entries
    }

    nonisolated static func parseGitBoolean(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "true", "yes", "on", "1":
            return true
        case "false", "no", "off", "0", "":
            return false
        default:
            return nil
        }
    }
}
