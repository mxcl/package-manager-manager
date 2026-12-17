import Foundation
import PMMCore
import Testing
@testable import PMMApp

private let releases = URL(string: "https://api.github.com/repos/mxcl/package-manager-manager/releases")!

private struct StubGH: CommandRunning {
    let output: String
    var status: Int32 = 0

    func run(_ executable: String, _ arguments: [String]) throws -> CommandResult {
        #expect(executable == "/usr/bin/env")
        #expect(arguments.prefix(4) == ["gh", "api", "--hostname", "github.com"])
        #expect(arguments.last == releases.path)
        return CommandResult(stdout: output, stderr: "", status: status)
    }
}

@Test func githubCLIDefaultAndOptOut() {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let cli = GitHubCLI(defaults: defaults, runner: StubGH(output: "[]"))
    #expect(cli.fetch(releases) == Data("[]".utf8))
    defaults.set(false, forKey: GitHubCLI.enabledKey)
    #expect(cli.fetch(releases) == nil)
    defaults.set(true, forKey: GitHubCLI.enabledKey)
    #expect(cli.fetch(releases) != nil)
}

@Test func githubCLIFailureBacksOffAcrossClientsForOneHour() {
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let start = Date(timeIntervalSince1970: 10000)
    let first = GitHubCLI(defaults: defaults, runner: StubGH(output: "[]", status: 1), now: { start })
    #expect(first.fetch(releases) == nil)
    var retry = GitHubCLI(defaults: UserDefaults(suiteName: suite)!, runner: StubGH(output: "[]"),
                          now: { start.addingTimeInterval(3599) })
    #expect(retry.fetch(releases) == nil)
    retry.now = { start.addingTimeInterval(3600) }
    #expect(retry.fetch(releases) != nil)
    retry.runner = StubGH(output: "invalid")
    #expect(retry.fetch(releases) == nil)
    retry.runner = StubGH(output: "[]")
    #expect(retry.fetch(releases) == nil)
}

private final class AnonymousStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        #expect(request.url == releases)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        let response = HTTPURLResponse(url: releases, statusCode: 403, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("rate limited".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class TestGitHubProtocol: GitHubAPIProtocol, @unchecked Sendable {
    static let suite = UUID().uuidString
    static let settings = UserDefaults(suiteName: suite)!
    override class var cli: GitHubCLI {
        GitHubCLI(defaults: settings, runner: StubGH(output: "[]", status: Int32(settings.integer(forKey: "status"))))
    }
    override class var anonymous: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AnonymousStub.self]
        return URLSession(configuration: config)
    }
}

@Test func updaterSessionUsesCLIThenForwardsAnonymousResponseOnFailure() async throws {
    let settings = TestGitHubProtocol.settings
    defer { settings.removePersistentDomain(forName: TestGitHubProtocol.suite) }
    let session = URLSession(configuration: TestGitHubProtocol.updaterConfiguration)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: releases)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (data, response) = try await session.data(for: request)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(data == Data("[]".utf8))
    settings.set(1, forKey: "status")
    let (fallback, direct) = try await session.data(for: request)
    #expect((direct as? HTTPURLResponse)?.statusCode == 403)
    #expect(fallback == Data("rate limited".utf8))
    #expect(!TestGitHubProtocol.canInit(with: request))
    let asset = URL(string: "https://github.com/mxcl/pmm/releases/download/v1/PMM.dmg")!
    #expect(!GitHubAPIProtocol.canInit(with: URLRequest(url: asset)))
}
