// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class RepositorySSLVerificationIntegrationTests: XCTestCase {
    func testHTTPSOriginNormalizationHandlesPortsIPv6PunycodeAndSpecialChars() throws {
        let withPort = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "HTTPS://User:p%40ss@Example.COM:8443/team/repo%20name.git?x=y#ref"))
        XCTAssertEqual(withPort.origin, "https://example.com:8443/")
        XCTAssertEqual(withPort.configKey, "http.https://example.com:8443/.sslVerify")

        let defaultPort = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://Example.COM:443/team/repo.git"))
        XCTAssertEqual(defaultPort.origin, "https://example.com/")
        XCTAssertEqual(defaultPort.configKey, "http.https://example.com/.sslVerify")

        let ipv6 = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://[2001:DB8::1]/repo.git"))
        XCTAssertEqual(ipv6.origin, "https://[2001:db8::1]/")
        XCTAssertEqual(ipv6.configKey, "http.https://[2001:db8::1]/.sslVerify")

        let ipv6DefaultPort = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://[::1]:443/repo.git"))
        XCTAssertEqual(ipv6DefaultPort.origin, "https://[::1]/")

        let ipv6CustomPort = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://[::1]:8443/repo.git"))
        XCTAssertEqual(ipv6CustomPort.origin, "https://[::1]:8443/")

        let punycode = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://XN--MNCHEN-3YA.DE/repo.git"))
        XCTAssertEqual(punycode.origin, "https://xn--mnchen-3ya.de/")
        XCTAssertEqual(punycode.configKey, "http.https://xn--mnchen-3ya.de/.sslVerify")

        let unicodeIDN = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://münchen.de/my repo/team[1].git"))
        XCTAssertEqual(unicodeIDN.origin, "https://xn--mnchen-3ya.de/")
        XCTAssertEqual(unicodeIDN.configKey, "http.https://xn--mnchen-3ya.de/.sslVerify")

        let spacesAndBrackets = try XCTUnwrap(HTTPSRemoteOrigin(remoteURL: "https://example.com/my repo/team[1].git"))
        XCTAssertEqual(spacesAndBrackets.origin, "https://example.com/")

        // Password must never appear in urlmatchTarget.
        let target = try XCTUnwrap(HTTPSRemoteOrigin.urlmatchTarget(for: "https://alice:super-secret@Example.COM:443/my repo/team[1].git"))
        XCTAssertFalse(target.contains("super-secret"))
        XCTAssertEqual(target, "https://alice@example.com/my%20repo/team%5B1%5D.git")
    }

    func testRejectsSSHAndNonHTTPSRemotesAtParserAndServiceLevel() async throws {
        let invalidURLs = [
            "git@github.com:owner/repo.git",
            "ssh://git@github.com/owner/repo.git",
            "file:///tmp/repo",
            "http://example.com/repo",
            "https://*.example.com/repo.git",
            "https://example.com:0/repo.git",
            "https://example.com:65536/repo.git"
        ]
        for url in invalidURLs {
            XCTAssertNil(HTTPSRemoteOrigin(remoteURL: url), "Expected nil for \(url)")
        }

        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared

        let sshState = try await service.repositorySSLVerificationState(
            remoteURL: "git@github.com:owner/repo.git",
            in: repository,
            environment: environment
        )
        XCTAssertNil(sshState)

        let httpState = try await service.repositorySSLVerificationState(
            remoteURL: "http://example.com/repo.git",
            in: repository,
            environment: environment
        )
        XCTAssertNil(httpState)

        do {
            try await service.setRepositorySSLVerificationException(
                remoteURL: "ssh://git@github.com/owner/repo.git",
                enabled: true,
                in: repository,
                environment: environment
            )
            XCTFail("Expected SSH remote to be rejected when enabling exception")
        } catch { }

        do {
            try await service.setRepositorySSLVerificationException(
                remoteURL: "git@github.com:owner/repo.git",
                enabled: false,
                in: repository,
                environment: environment
            )
            XCTFail("Expected SSH remote to be rejected when disabling exception")
        } catch { }
    }

    func testExceptionOnlyAffectsChosenHostAndPortAndRestoresIdempotently() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared

        // Idempotent unset when absent succeeds without error.
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com/group/repo.git",
            enabled: false,
            in: repository,
            environment: environment
        )

        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://USER:secret@example.com/group/repo.git",
            enabled: true,
            in: repository,
            environment: environment
        )

        let sameHostState = try await requireState("https://example.com/another/path.git", in: repository, environment: environment)
        XCTAssertTrue(sameHostState.isExceptionEnabled)
        XCTAssertEqual(sameHostState.effectiveSSLVerify, false)

        // Different host is unaffected.
        let otherHostState = try await requireState("https://other.example.com/group/repo.git", in: repository, environment: environment)
        XCTAssertFalse(otherHostState.isExceptionEnabled)
        XCTAssertNil(otherHostState.effectiveSSLVerify)

        // Non-default port on same host is isolated from default port.
        let customPortState = try await requireState("https://example.com:8443/group/repo.git", in: repository, environment: environment)
        XCTAssertFalse(customPortState.isExceptionEnabled)
        XCTAssertNil(customPortState.effectiveSSLVerify)

        // Enable on custom port and restore default port; custom port remains active.
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com:8443/group/repo.git",
            enabled: true,
            in: repository,
            environment: environment
        )
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com/group/repo.git",
            enabled: false,
            in: repository,
            environment: environment
        )

        let afterRestoreDefault = try await requireState("https://example.com/group/repo.git", in: repository, environment: environment)
        XCTAssertFalse(afterRestoreDefault.isExceptionEnabled)
        XCTAssertNil(afterRestoreDefault.effectiveSSLVerify)

        let afterRestoreCustom = try await requireState("https://example.com:8443/group/repo.git", in: repository, environment: environment)
        XCTAssertTrue(afterRestoreCustom.isExceptionEnabled)
        XCTAssertEqual(afterRestoreCustom.effectiveSSLVerify, false)
    }

    func testDefaultPort443AndMultipleRemotesOnSameHostShareCanonicalKey() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared

        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com:443/org/first.git",
            enabled: true,
            in: repository,
            environment: environment
        )

        let implicitPortState = try await requireState("https://example.com/org/second.git", in: repository, environment: environment)
        XCTAssertEqual(implicitPortState.origin.origin, "https://example.com/")
        XCTAssertTrue(implicitPortState.isExceptionEnabled)
        XCTAssertEqual(implicitPortState.effectiveSSLVerify, false)

        // Restoring via the non-443 remote removes the shared canonical key for both remotes.
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com/org/second.git",
            enabled: false,
            in: repository,
            environment: environment
        )

        let explicitPortAfterRestore = try await requireState("https://example.com:443/org/first.git", in: repository, environment: environment)
        XCTAssertFalse(explicitPortAfterRestore.isExceptionEnabled)
        XCTAssertNil(explicitPortAfterRestore.effectiveSSLVerify)
    }

    func testIPv6AndPunycodeMatchInRealGit() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared

        // IPv6 with and without non-default port
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://[::1]/org/repo.git",
            enabled: true,
            in: repository,
            environment: environment
        )
        let ipv6State = try await requireState("https://[::1]/other/repo.git", in: repository, environment: environment)
        XCTAssertTrue(ipv6State.isExceptionEnabled)
        XCTAssertEqual(ipv6State.effectiveSSLVerify, false)

        let ipv6OtherPort = try await requireState("https://[::1]:8443/org/repo.git", in: repository, environment: environment)
        XCTAssertFalse(ipv6OtherPort.isExceptionEnabled)
        XCTAssertNil(ipv6OtherPort.effectiveSSLVerify)

        // Punycode IDN host
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://xn--mnchen-3ya.de/org/repo.git",
            enabled: true,
            in: repository,
            environment: environment
        )
        let punycodeState = try await requireState("https://xn--mnchen-3ya.de/another/repo.git", in: repository, environment: environment)
        XCTAssertEqual(punycodeState.origin.origin, "https://xn--mnchen-3ya.de/")
        XCTAssertTrue(punycodeState.isExceptionEnabled)
        XCTAssertEqual(punycodeState.effectiveSSLVerify, false)

        // Real git --get-urlmatch agrees
        let rawMatch = try await service.runGit(
            arguments: ["config", "--type=bool", "--get-urlmatch", "http.sslVerify", "https://xn--mnchen-3ya.de/org/repo.git"],
            in: repository,
            environment: environment
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(rawMatch, "false")
    }

    func testBooleanSynonymsImplicitTrueSpacesAndMultiValuedUnset() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared
        let globalConfig = URL(fileURLWithPath: environment["GIT_CONFIG_GLOBAL"]!)

        // Global config with bare implicit true and URL subsection containing spaces.
        try """
        [http]
        \tsslVerify
        [http "https://example.com/my repo/"]
        \tsslVerify = no
        """.write(to: globalConfig, atomically: true, encoding: .utf8)

        let spaceState = try await requireState("https://example.com/my repo/project.git", in: repository, environment: environment)
        XCTAssertFalse(spaceState.isExceptionEnabled)
        XCTAssertEqual(spaceState.effectiveSSLVerify, false)
        XCTAssertTrue(spaceState.inheritedEntries.contains { $0.key == "http.sslverify" && $0.isImplicitTrue && $0.value == "true" })
        XCTAssertTrue(spaceState.inheritedEntries.contains { $0.key == "http.https://example.com/my repo/.sslverify" && $0.value == "no" })

        // Local multi-valued key using Git boolean synonym ("0" and "no")
        _ = try await service.runGit(
            arguments: ["config", "--local", "--add", "http.https://multi.example.com/.sslVerify", "true"],
            in: repository,
            environment: environment
        )
        _ = try await service.runGit(
            arguments: ["config", "--local", "--add", "http.https://multi.example.com/.sslVerify", "no"],
            in: repository,
            environment: environment
        )

        let multiBefore = try await requireState("https://multi.example.com/repo.git", in: repository, environment: environment)
        XCTAssertTrue(multiBefore.isExceptionEnabled)
        XCTAssertEqual(multiBefore.effectiveSSLVerify, false)

        // Restore must succeed with --unset-all even when multiple values existed.
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://multi.example.com/repo.git",
            enabled: false,
            in: repository,
            environment: environment
        )
        let multiAfter = try await requireState("https://multi.example.com/repo.git", in: repository, environment: environment)
        XCTAssertFalse(multiAfter.isExceptionEnabled)
        XCTAssertEqual(multiAfter.effectiveSSLVerify, true) // falls back to global implicit true
    }

    func testUnrelatedGlobalHostsFilteredAndMoreSpecificGlobalPrecedenceReflected() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared
        let globalConfig = URL(fileURLWithPath: environment["GIT_CONFIG_GLOBAL"]!)

        try """
        [http]
        \tsslVerify = true
        [http "https://other.corp/"]
        \tsslVerify = false
        [http "https://example.com/team/"]
        \tsslVerify = true
        [http "https://*.wild.example/"]
        \tsslVerify = false
        """.write(to: globalConfig, atomically: true, encoding: .utf8)

        let initial = try await requireState("https://example.com/team/repo.git", in: repository, environment: environment)
        XCTAssertFalse(initial.isExceptionEnabled)
        XCTAssertEqual(initial.effectiveSSLVerify, true)
        XCTAssertFalse(initial.inheritedEntries.contains { $0.key.contains("other.corp") })
        XCTAssertFalse(initial.inheritedEntries.contains { $0.key.contains("wild.example") })
        XCTAssertTrue(initial.inheritedEntries.contains { $0.key == "http.sslverify" })
        XCTAssertTrue(initial.inheritedEntries.contains { $0.key == "http.https://example.com/team/.sslverify" })

        // Wildcard global matches single-label subdomain, not apex or unrelated host.
        let subState = try await requireState("https://git.wild.example/repo.git", in: repository, environment: environment)
        XCTAssertEqual(subState.effectiveSSLVerify, false)
        XCTAssertTrue(subState.inheritedEntries.contains { $0.key == "http.https://*.wild.example/.sslverify" })

        // Enabling local origin-scoped exception is overridden by more-specific global /team/ rule.
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com/team/repo.git",
            enabled: true,
            in: repository,
            environment: environment
        )
        let afterEnable = try await requireState("https://example.com/team/repo.git", in: repository, environment: environment)
        XCTAssertTrue(afterEnable.isExceptionEnabled)
        XCTAssertEqual(afterEnable.effectiveSSLVerify, true)
        XCTAssertTrue(afterEnable.isVerificationEffectivelyEnabled)

        // Global config remains untouched after enable and disable.
        let globalBefore = try String(contentsOf: globalConfig, encoding: .utf8)
        try await service.setRepositorySSLVerificationException(
            remoteURL: "https://example.com/team/repo.git",
            enabled: false,
            in: repository,
            environment: environment
        )
        XCTAssertEqual(try String(contentsOf: globalConfig, encoding: .utf8), globalBefore)
    }

    func testPreExistingLocalNonCanonicalKeysAreSurfacedInOtherLocalEntries() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared

        // 1. Unscoped local http.sslVerify = false
        _ = try await service.runGit(arguments: ["config", "--local", "http.sslVerify", "false"], in: repository, environment: environment)
        let unscoped = try await requireState("https://example.com/repo.git", in: repository, environment: environment)
        XCTAssertFalse(unscoped.isExceptionEnabled)
        XCTAssertEqual(unscoped.effectiveSSLVerify, false)
        XCTAssertTrue(unscoped.otherLocalEntries.contains { $0.scope == "local" && $0.key == "http.sslverify" && $0.value == "false" })
        _ = try await service.runGit(arguments: ["config", "--local", "--unset-all", "http.sslVerify"], in: repository, environment: environment)

        // 2. Uppercase host key in local config
        _ = try await service.runGit(arguments: ["config", "--local", "http.https://EXAMPLE.COM/.sslVerify", "false"], in: repository, environment: environment)
        let uppercase = try await requireState("https://example.com/repo.git", in: repository, environment: environment)
        XCTAssertFalse(uppercase.isExceptionEnabled)
        XCTAssertEqual(uppercase.effectiveSSLVerify, false)
        XCTAssertTrue(uppercase.otherLocalEntries.contains { $0.scope == "local" && $0.key == "http.https://EXAMPLE.COM/.sslverify" })
        _ = try await service.runGit(arguments: ["config", "--local", "--unset-all", "http.https://EXAMPLE.COM/.sslVerify"], in: repository, environment: environment)

        // 3. No-trailing-slash local key
        _ = try await service.runGit(arguments: ["config", "--local", "http.https://example.com.sslVerify", "false"], in: repository, environment: environment)
        let noSlash = try await requireState("https://example.com/repo.git", in: repository, environment: environment)
        XCTAssertFalse(noSlash.isExceptionEnabled)
        XCTAssertEqual(noSlash.effectiveSSLVerify, false)
        XCTAssertTrue(noSlash.otherLocalEntries.contains { $0.scope == "local" && $0.key == "http.https://example.com.sslverify" })
        _ = try await service.runGit(arguments: ["config", "--local", "--unset-all", "http.https://example.com.sslVerify"], in: repository, environment: environment)

        // 4. Worktree-scoped override when extensions.worktreeConfig is enabled
        _ = try await service.runGit(arguments: ["config", "--local", "extensions.worktreeConfig", "true"], in: repository, environment: environment)
        _ = try await service.runGit(arguments: ["config", "--worktree", "http.https://example.com/.sslVerify", "false"], in: repository, environment: environment)
        let worktreeState = try await requireState("https://example.com/repo.git", in: repository, environment: environment)
        XCTAssertFalse(worktreeState.isExceptionEnabled)
        XCTAssertEqual(worktreeState.effectiveSSLVerify, false)
        XCTAssertTrue(worktreeState.otherLocalEntries.contains { $0.scope == "worktree" && $0.scopeDisplayName == "Worktree (overrides local)" })
        XCTAssertTrue(worktreeState.inheritedEntries.isEmpty)
    }

    func testDistinctPushURLOverviewCoversFetchAndPushOriginsSeparately() async throws {
        let (root, repository, environment) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = GitStatusService.shared

        _ = try await service.runGit(arguments: ["remote", "add", "origin", "https://fetch.example.com/repo.git"], in: repository, environment: environment)
        _ = try await service.runGit(arguments: ["remote", "set-url", "--push", "origin", "https://push.example.com/repo.git"], in: repository, environment: environment)

        let fetchURL = await service.remoteURL(remote: "origin", in: repository, environment: environment)
        let pushURL = await service.remotePushURL(remote: "origin", in: repository, environment: environment)
        XCTAssertEqual(fetchURL, "https://fetch.example.com/repo.git")
        XCTAssertEqual(pushURL, "https://push.example.com/repo.git")

        try await service.setRepositorySSLVerificationException(
            remoteURL: pushURL,
            enabled: true,
            in: repository,
            environment: environment
        )

        let overview = try await service.repositorySSLVerificationOverview(
            fetchURL: fetchURL,
            pushURL: pushURL,
            in: repository,
            environment: environment
        )
        XCTAssertEqual(overview.endpoints.count, 2)
        XCTAssertEqual(overview.endpoints[0].role, .fetch)
        XCTAssertEqual(overview.endpoints[0].state.origin.origin, "https://fetch.example.com/")
        XCTAssertFalse(overview.endpoints[0].state.isExceptionEnabled)
        XCTAssertEqual(overview.endpoints[1].role, .push)
        XCTAssertEqual(overview.endpoints[1].state.origin.origin, "https://push.example.com/")
        XCTAssertTrue(overview.endpoints[1].state.isExceptionEnabled)
        XCTAssertEqual(overview.endpoints[1].state.effectiveSSLVerify, false)

        // SSH fetch + HTTPS push exposes the push origin and flags non-HTTPS fetch.
        let sshFetchOverview = try await service.repositorySSLVerificationOverview(
            fetchURL: "git@github.com:org/repo.git",
            pushURL: "https://push.example.com/repo.git",
            in: repository,
            environment: environment
        )
        XCTAssertTrue(sshFetchOverview.hasNonHTTPSFetchURL)
        XCTAssertFalse(sshFetchOverview.hasNonHTTPSPushURL)
        XCTAssertEqual(sshFetchOverview.endpoints.count, 1)
        XCTAssertEqual(sshFetchOverview.endpoints[0].role, .push)
        XCTAssertTrue(sshFetchOverview.endpoints[0].state.isExceptionEnabled)
    }

    private func requireState(
        _ remoteURL: String,
        in repository: URL,
        environment: [String: String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> RepositorySSLVerificationState {
        let state = try await GitStatusService.shared.repositorySSLVerificationState(
            remoteURL: remoteURL,
            in: repository,
            environment: environment
        )
        return try XCTUnwrap(state, file: file, line: line)
    }

    private func fixture() async throws -> (URL, URL, [String: String]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ssl-verification-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = root.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        let globalConfig = root.appendingPathComponent("global.gitconfig")
        let environment = ProcessInfo.processInfo.environment.merging([
            "GIT_CONFIG_GLOBAL": globalConfig.path,
            "GIT_CONFIG_NOSYSTEM": "1"
        ]) { _, new in new }
        _ = try await GitStatusService.shared.runGit(arguments: ["init", "-q", "-b", "main"], in: repository, environment: environment)
        return (root, repository, environment)
    }
}
