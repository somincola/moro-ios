//
//  RemoteInstanceTimelineClient.swift
//  moro
//
//  Unauthenticated public local timeline reader for remote Mastodon instances,
//  with automatic fallback to public trending statuses when a server restricts
//  unauthenticated access to /api/v1/timelines/public (HTTP 401/403/422),
//  plus cross-instance status/account resolution against the signed-in server.
//

import Foundation

struct RemoteInstancePreview: Equatable, Sendable {
    let domain: String
    let title: String
    let description: String?
}

enum RemoteTimelineFeedKind: Equatable, Sendable {
    case local
    case trendingFallback
}

struct RemoteTimelinePage: Sendable {
    let statuses: [Status]
    let kind: RemoteTimelineFeedKind
    let nextMaxID: String?
    let nextOffset: Int?
}

protocol RemoteInstanceTimelineFetching: Sendable {
    func fetchTimelinePage(
        domain: String,
        preferredKind: RemoteTimelineFeedKind,
        maxID: String?,
        offset: Int,
        limit: Int
    ) async throws -> RemoteTimelinePage
    func fetchInstancePreview(domain: String) async throws -> RemoteInstancePreview
}

struct RemoteInstanceTimelineClient: RemoteInstanceTimelineFetching {
    private let session: URLSession

    init(session: URLSession = MastodonClient.defaultSession) {
        self.session = session
    }

    static func normalizeDomain(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }

        if value.hasPrefix("https://") {
            value.removeFirst("https://".count)
        } else if value.hasPrefix("http://") {
            value.removeFirst("http://".count)
        }

        if value.hasPrefix("@") {
            value.removeFirst()
        }

        if let slashIndex = value.firstIndex(of: "/") {
            value = String(value[..<slashIndex])
        }
        if let queryIndex = value.firstIndex(of: "?") {
            value = String(value[..<queryIndex])
        }
        if let hashIndex = value.firstIndex(of: "#") {
            value = String(value[..<hashIndex])
        }
        if let colonIndex = value.firstIndex(of: ":") {
            value = String(value[..<colonIndex])
        }

        value = value.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !value.isEmpty,
            value.contains("."),
            !value.contains(".."),
            value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else {
            return nil
        }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = value
        guard components.url?.host == value else { return nil }
        return value
    }

    func fetchLocalTimeline(domain: String, maxID: String? = nil, limit: Int = 20) async throws -> [Status] {
        guard let normalized = Self.normalizeDomain(domain) else {
            throw APIError.invalidURL
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = normalized
        components.path = "/api/v1/timelines/public"
        var queryItems = [
            URLQueryItem(name: "local", value: "true"),
            URLQueryItem(name: "limit", value: "\(limit)"),
        ]
        if let maxID, !maxID.isEmpty {
            queryItems.append(URLQueryItem(name: "max_id", value: maxID))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        try validateHTTP(response: response, data: data)

        let decoder = makeDecoder()
        return try decoder.decode([Status].self, from: data)
    }

    func fetchTrendingStatuses(domain: String, offset: Int = 0, limit: Int = 20) async throws -> [Status] {
        guard let normalized = Self.normalizeDomain(domain) else {
            throw APIError.invalidURL
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = normalized
        components.path = "/api/v1/trends/statuses"
        var queryItems = [
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        if offset > 0 {
            queryItems.append(URLQueryItem(name: "offset", value: "\(offset)"))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        try validateHTTP(response: response, data: data)

        let decoder = makeDecoder()
        return try decoder.decode([Status].self, from: data)
    }

    func fetchTimelinePage(
        domain: String,
        preferredKind: RemoteTimelineFeedKind = .local,
        maxID: String? = nil,
        offset: Int = 0,
        limit: Int = 20
    ) async throws -> RemoteTimelinePage {
        if preferredKind == .trendingFallback {
            let statuses = try await fetchTrendingStatuses(domain: domain, offset: offset, limit: limit)
            return RemoteTimelinePage(
                statuses: statuses,
                kind: .trendingFallback,
                nextMaxID: nil,
                nextOffset: offset + statuses.count
            )
        }

        do {
            let statuses = try await fetchLocalTimeline(domain: domain, maxID: maxID, limit: limit)
            return RemoteTimelinePage(
                statuses: statuses,
                kind: .local,
                nextMaxID: statuses.last?.id,
                nextOffset: nil
            )
        } catch let error as APIError where shouldFallbackToTrending(error) {
            if let normalized = Self.normalizeDomain(domain) {
                Task { @MainActor in
                    ServerCapabilityStore.shared.recordPublicLocalTimelineSupported(false, for: normalized)
                }
            }
            let statuses = try await fetchTrendingStatuses(domain: domain, offset: offset, limit: limit)
            return RemoteTimelinePage(
                statuses: statuses,
                kind: .trendingFallback,
                nextMaxID: nil,
                nextOffset: offset + statuses.count
            )
        }
    }

    func fetchInstancePreview(domain: String) async throws -> RemoteInstancePreview {
        guard let normalized = Self.normalizeDomain(domain) else {
            throw APIError.invalidURL
        }

        struct InstancePayload: Decodable {
            let domain: String?
            let uri: String?
            let title: String?
            let description: String?
            let shortDescription: String?

            enum CodingKeys: String, CodingKey {
                case domain
                case uri
                case title
                case description
                case shortDescription = "short_description"
            }
        }

        let decoder = makeDecoder()
        for path in ["/api/v2/instance", "/api/v1/instance"] {
            var components = URLComponents()
            components.scheme = "https"
            components.host = normalized
            components.path = path
            guard let url = components.url else { continue }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                let payload = try? decoder.decode(InstancePayload.self, from: data)
            {
                let resolvedTitle = payload.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawDescription = (payload.shortDescription ?? payload.description)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return RemoteInstancePreview(
                    domain: normalized,
                    title: (resolvedTitle?.isEmpty == false) ? resolvedTitle! : normalized,
                    description: (rawDescription?.isEmpty == false) ? rawDescription : nil
                )
            }
        }

        throw APIError.http(statusCode: 404, data: nil)
    }

    private func shouldFallbackToTrending(_ error: APIError) -> Bool {
        switch error {
        case .http(let statusCode, _):
            return statusCode == 401 || statusCode == 403 || statusCode == 422
        case .serverError(let serverError):
            guard let statusCode = serverError.httpCode else { return false }
            return statusCode == 401 || statusCode == 403 || statusCode == 422
        default:
            return false
        }
    }

    private func validateHTTP(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw APIError.http(statusCode: 0, data: data)
        }
        guard (200..<300).contains(http.statusCode) else {
            if let decoded = try? JSONDecoder().decode(MastodonServerError.self, from: data) {
                throw APIError.serverError(
                    MastodonServerError(
                        error: decoded.error,
                        errorDescription: decoded.serverDescription,
                        httpCode: http.statusCode
                    )
                )
            }
            throw APIError.http(statusCode: http.statusCode, data: data)
        }
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let dateString = try container.decode(String.self)
            if let date = DateFormatting.parseISO8601(dateString) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Cannot decode ISO8601 date string: \(dateString)"
            )
        }
        return decoder
    }
}

enum RemoteStatusResolver {
    // Server-local IDs cannot prove a cross-server match. Compare known canonical aliases
    // before using a search result for a reply, quote or interaction.
    static func matches(_ status: Status, urls: [String]) -> Bool {
        func key(_ value: String) -> String? {
            guard var parts = URLComponents(string: value), let host = parts.host,
                  let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
                  parts.user == nil, parts.password == nil else { return nil }
            parts.host = host.lowercased()
            parts.scheme = scheme
            if (scheme == "https" && parts.port == 443) || (scheme == "http" && parts.port == 80) {
                parts.port = nil
            }
            parts.fragment = nil
            let path = parts.percentEncodedPath.split(separator: "/")
            if path.count == 4, path[0] == "users", path[2] == "statuses" {
                parts.percentEncodedPath = "/@\(path[1])/\(path[3])"
            } else if parts.percentEncodedPath.hasSuffix("/") {
                parts.percentEncodedPath.removeLast()
            }
            return parts.string
        }
        let target = status.displayStatus
        let candidates = Set([target.url?.absoluteString, target.uri].compactMap { $0.flatMap(key) })
        return !candidates.isDisjoint(with: urls.compactMap(key))
    }

    static func resolveStatus(_ remoteStatus: Status, using apiClient: MastodonAPI) async -> Status? {
        let target = remoteStatus.displayStatus
        guard let lookupQuery = target.url?.absoluteString ?? target.uri,
            !lookupQuery.isEmpty
        else { return nil }

        if let results = try? await apiClient.search(
            query: lookupQuery,
            type: .statuses,
            resolve: true,
            limit: 1,
            offset: nil
        ), let resolved = results.statuses.first(where: {
            matches($0, urls: [target.url?.absoluteString, target.uri].compactMap { $0 })
        }) {
            return resolved
        }
        return nil
    }

    static func resolveAccount(
        _ remoteAccount: Account,
        remoteDomain: String,
        using apiClient: MastodonAPI
    ) async -> Account? {
        let matcher = AccountLookupQuery(remoteAccount: remoteAccount, remoteDomain: remoteDomain)
        guard !matcher.searchQuery.isEmpty else { return nil }

        if let results = try? await apiClient.search(
            query: matcher.searchQuery,
            type: .accounts,
            resolve: true,
            limit: 5,
            offset: nil
        ) {
            return matcher.selectMatch(from: results.accounts)
        }
        return nil
    }
}
