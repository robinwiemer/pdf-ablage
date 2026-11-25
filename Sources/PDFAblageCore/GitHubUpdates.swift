import Foundation

public enum GitHubUpdateError: LocalizedError {
    case invalidRepository, invalidToken, accessDenied, noRelease, incompleteRelease, response(Int), invalidResponse
    public var errorDescription: String? {
        switch self {
        case .invalidRepository: return "Das GitHub-Repository ist nicht korrekt eingerichtet."
        case .invalidToken: return "Der GitHub-Zugang ist ungültig oder abgelaufen. Bitte erneut verbinden."
        case .accessDenied: return "GitHub hat den Zugriff abgelehnt. Bitte die Berechtigung Contents: Read für PDF-Ablage und das Anfragelimit prüfen."
        case .noRelease: return "Es ist noch keine fertige Version auf GitHub veröffentlicht."
        case .incompleteRelease: return "Die veröffentlichte Version enthält noch kein vollständiges Update."
        case .response(let status): return "GitHub konnte nicht erreicht werden (HTTP \(status))."
        case .invalidResponse: return "GitHub hat eine unerwartete Antwort gesendet."
        }
    }
}

public struct GitHubRelease: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public let id: Int64
        public let name: String
        public let state: String
    }
    public let assets: [Asset]
    public let draft: Bool
    public let prerelease: Bool
}

public struct GitHubUpdateClient: Sendable {
    public let repository: String
    private let session: URLSession
    public init(repository: String, session: URLSession = URLSession(configuration: .ephemeral)) throws {
        guard repository.range(of: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else {
            throw GitHubUpdateError.invalidRepository
        }
        self.repository = repository
        self.session = session
    }
    public func validateAccess(token: String) async throws {
        _ = try await get(path: "", token: token, missing: .accessDenied)
    }
    public func latestFeedURL(token: String) async throws -> URL {
        let data = try await get(path: "/releases/latest", token: token, missing: .noRelease)
        return try feedURL(for: JSONDecoder().decode(GitHubRelease.self, from: data))
    }
    public func resolveFeedDownloadURL(_ assetURL: URL, token: String) async throws -> URL {
        let prefix = "https://api.github.com/repos/\(repository)/releases/assets/"
        guard assetURL.absoluteString.hasPrefix(prefix),
              Int64(assetURL.absoluteString.dropFirst(prefix.count)) != nil,
              !token.isEmpty, !token.contains(where: { $0.isWhitespace }) else { throw GitHubUpdateError.invalidResponse }
        var request = URLRequest(url: assetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitHubUpdateError.invalidResponse }
        if http.statusCode == 401 { throw GitHubUpdateError.invalidToken }
        guard http.statusCode == 200, let url = response.url, url.scheme == "https",
              ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host ?? "") else {
            throw GitHubUpdateError.invalidResponse
        }
        // Sparkle forces Accept: application/rss+xml for feeds. Resolve GitHub's
        // authenticated redirect first; its temporary CDN URL serves the XML
        // regardless of Accept and must receive no GitHub credential.
        return url
    }
    public func feedURL(for release: GitHubRelease) throws -> URL {
        guard !release.draft, !release.prerelease,
              let feed = release.assets.first(where: { $0.name == "appcast.xml" && $0.state == "uploaded" && $0.id > 0 }),
              release.assets.contains(where: { $0.name.hasSuffix(".zip") && $0.state == "uploaded" && $0.id > 0 }) else {
            throw GitHubUpdateError.incompleteRelease
        }
        // Never forward credentials to a URL supplied by release JSON.
        return URL(string: "https://api.github.com/repos/\(repository)/releases/assets/\(feed.id)")!
    }
    private func get(path: String, token: String, missing: GitHubUpdateError) async throws -> Data {
        guard !token.isEmpty, !token.contains(where: { $0.isWhitespace }) else { throw GitHubUpdateError.invalidToken }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)\(path)")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("PDF-Ablage", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw GitHubUpdateError.invalidResponse }
        switch response.statusCode {
        case 200: return data
        case 401: throw GitHubUpdateError.invalidToken
        case 403: throw GitHubUpdateError.accessDenied
        case 404: throw missing
        default: throw GitHubUpdateError.response(response.statusCode)
        }
    }
}
