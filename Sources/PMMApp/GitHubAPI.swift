import Foundation
import PMMCore

struct GitHubCLI {
    static let enabledKey = "useGitHubCLI"
    private static let retryKey = "gitHubCLIRetryAfter"

    var defaults = UserDefaults.standard
    var runner: any CommandRunning = SystemCommandRunner()
    var now: () -> Date = Date.init

    var isAvailable: Bool {
        guard defaults.object(forKey: Self.enabledKey) as? Bool ?? true else { return false }
        guard let retry = defaults.object(forKey: Self.retryKey) as? Date else { return true }
        return retry <= now()
    }

    func fetch(_ url: URL) -> Data? {
        guard isAvailable else { return nil }

        var endpoint = url.path(percentEncoded: true)
        if let query = url.query(percentEncoded: true) { endpoint += "?" + query }
        let result = try? runner.run(
            "/usr/bin/env",
            ["gh", "api", "--hostname", "github.com", "-H", "Accept: application/vnd.github+json", endpoint],
            options: CommandRunOptions(
                environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"],
                inactivityTimeout: 15
            )
        )
        if let result, result.status == 0, result.stdout.utf8.count <= 10 * 1024 * 1024 {
            let data = Data(result.stdout.utf8)
            if let json = try? JSONSerialization.jsonObject(with: data),
               url.lastPathComponent == "releases" ? json is [Any] : json is [String: Any] {
                return data
            }
        }
        defaults.set(now().addingTimeInterval(3600), forKey: Self.retryKey)
        return nil
    }
}

/// Installed only on AppUpdater's session. Keep asset downloads on its normal transport.
class GitHubAPIProtocol: URLProtocol, @unchecked Sendable {
    private static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return config
    }

    class var updaterConfiguration: URLSessionConfiguration {
        let config = configuration()
        config.protocolClasses?.insert(self, at: 0)
        return config
    }

    private static let directSession = URLSession(configuration: configuration())
    class var anonymous: URLSession { directSession }
    class var cli: GitHubCLI { GitHubCLI() }

    // Serialize the blocking commands so queued requests observe the first failure's cooldown.
    private static let queue = DispatchQueue(label: "dev.mxcl.pmm.github")
    private var load: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        guard request.httpMethod == "GET", let url = request.url,
              url.scheme == "https", url.host == "api.github.com" else { return false }
        return url.path.hasPrefix("/repos/") && cli.isAvailable
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        guard let url = request.url else { return }
        load = Task {
            let output = await withCheckedContinuation { continuation in
                Self.queue.async { continuation.resume(returning: Self.cli.fetch(url)) }
            }
            guard !Task.isCancelled else { return }
            do {
                let data: Data
                let response: URLResponse
                if let output {
                    data = output
                    response = HTTPURLResponse(
                        url: url, statusCode: 200, httpVersion: nil,
                        headerFields: ["Content-Type": "application/json", "Content-Length": String(data.count)]
                    )!
                } else {
                    // Keep the updater's response limit effective on the anonymous path.
                    let (bytes, directResponse) = try await Self.anonymous.bytes(for: request)
                    response = directResponse
                    var body = Data()
                    for try await byte in bytes {
                        guard body.count < 10 * 1024 * 1024 else {
                            throw URLError(.dataLengthExceedsMaximum)
                        }
                        body.append(byte)
                    }
                    data = body
                }
                guard !Task.isCancelled else { return }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) }
            }
        }
    }

    override func stopLoading() { load?.cancel() }
}
