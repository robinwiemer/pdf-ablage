import Foundation
import PDFAblageCore

private final class GitHubMockProtocol: URLProtocol, @unchecked Sendable {
    static var responseURL: URL?
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: Self.responseURL ?? request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

enum GitHubUpdateChecks {
    struct Failure: Error { let message: String }
    static func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func run() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GitHubMockProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel(); GitHubMockProtocol.handler = nil; GitHubMockProtocol.responseURL = nil }
        let client = try GitHubUpdateClient(repository: "owner/private-app", session: session)
        let release = #"{"draft":false,"prerelease":false,"assets":[{"id":101,"name":"appcast.xml","state":"uploaded","url":"https://untrusted.invalid/steal"},{"id":102,"name":"PDF-Ablage-0.3.1.zip","state":"uploaded"}]}"#
        var requests: [String] = []
        GitHubMockProtocol.handler = { request in
            try require(request.url?.host == "api.github.com", "Credentials must only go to GitHub's API")
            try require(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-credential", "Missing private-repository authentication")
            try require(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json", "Expected GitHub JSON metadata")
            try require(request.cachePolicy == .reloadIgnoringLocalCacheData, "Release metadata must not become stale")
            requests.append(request.url!.path)
            return (200, Data(release.utf8))
        }
        try await client.validateAccess(token: "test-credential")
        let feed = try await client.latestFeedURL(token: "test-credential")
        try require(feed.absoluteString == "https://api.github.com/repos/owner/private-app/releases/assets/101", "Ignore untrusted response URLs")
        try require(requests == ["/repos/owner/private-app", "/repos/owner/private-app/releases/latest"], "Check repository permission before resolving release assets")

        GitHubMockProtocol.responseURL = URL(string: "https://release-assets.githubusercontent.com/fixture/signed.xml")!
        GitHubMockProtocol.handler = { request in
            try require(request.value(forHTTPHeaderField: "Accept") == "application/octet-stream", "Resolve private assets before Sparkle overrides Accept")
            try require(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-credential", "Authenticate the asset API request")
            return (200, Data("signed-feed".utf8))
        }
        let resolved = try await client.resolveFeedDownloadURL(feed, token: "test-credential")
        try require(resolved.host == "release-assets.githubusercontent.com", "Use GitHub's temporary CDN URL for Sparkle")
        GitHubMockProtocol.responseURL = URL(string: "https://untrusted.invalid/feed.xml")!
        do { _ = try await client.resolveFeedDownloadURL(feed, token: "test-credential"); throw Failure(message: "Untrusted CDN accepted") }
        catch GitHubUpdateError.invalidResponse {}
        GitHubMockProtocol.responseURL = nil

        for malformed in [release.replacingOccurrences(of: #""draft":false"#, with: #""draft":true"#),
                          release.replacingOccurrences(of: #""prerelease":false"#, with: #""prerelease":true"#),
                          release.replacingOccurrences(of: "appcast.xml", with: "missing.xml"),
                          release.replacingOccurrences(of: ".zip", with: ".txt")] {
            let parsed = try JSONDecoder().decode(GitHubRelease.self, from: Data(malformed.utf8))
            do { _ = try client.feedURL(for: parsed); throw Failure(message: "Incomplete or unpublished release accepted") }
            catch GitHubUpdateError.incompleteRelease {}
        }
        for status in [401, 403, 404, 500] {
            GitHubMockProtocol.handler = { _ in (status, Data()) }
            do { _ = try await client.latestFeedURL(token: "test-credential"); throw Failure(message: "HTTP error accepted") }
            catch GitHubUpdateError.invalidToken where status == 401 {}
            catch GitHubUpdateError.accessDenied where status == 403 {}
            catch GitHubUpdateError.noRelease where status == 404 {}
            catch GitHubUpdateError.response(500) where status == 500 {}
        }
        GitHubMockProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await client.latestFeedURL(token: "test-credential"); throw Failure(message: "Offline error hidden") }
        catch let error as URLError { try require(error.code == .notConnectedToInternet, "Preserve offline error") }
        GitHubMockProtocol.handler = { _ in throw Failure(message: "Invalid token reached network") }
        for token in ["", "bad\nheader", "bad token"] {
            do { _ = try await client.latestFeedURL(token: token); throw Failure(message: "Invalid token accepted") }
            catch GitHubUpdateError.invalidToken {}
        }
        for repository in ["owner/repo/extra", "https://github.com/owner/repo", "owner/repo?token=bad"] {
            do { _ = try GitHubUpdateClient(repository: repository); throw Failure(message: "Invalid repository accepted") }
            catch GitHubUpdateError.invalidRepository {}
        }
    }
}
