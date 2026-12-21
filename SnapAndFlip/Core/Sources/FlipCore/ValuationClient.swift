import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public enum ValuationError: Error, Hashable, Sendable {
    case notConfigured
    case offline
    case unauthorised
    case rateLimited(retryAfter: TimeInterval?)
    case server(status: Int)
    case rejected(message: String)
    case unexpectedResponse

    public var message: String {
        switch self {
        case .notConfigured: "Add your backend address and access token in Settings."
        case .offline: "No signal. This will finish when you're back online."
        case .unauthorised: "The backend didn't accept your access token. Check it in Settings."
        case .rateLimited: "The photo reader's limit is used up for now. Try again later."
        case .server(let status): "The backend had a problem (\(status)). Try again."
        case .rejected(let message): message
        case .unexpectedResponse: "The backend sent an answer this version of the app can't read."
        }
    }
}

public protocol Valuing: Sendable {
    func value(_ request: ValuationRequest) async throws(ValuationError) -> Valuation
}

/// One attempt per call. `BatchQueueActor` owns retry and backoff, so they are never multiplied.
public struct ValuationClient: Valuing {
    public struct Configuration: Hashable, Sendable {
        public var baseURL: URL
        public var token: String

        /// Nil unless the address is https (or http on this machine, for development) and there is a token.
        public init?(address: String, token: String) {
            let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), let host = url.host(), !token.isEmpty,
                  url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) else { return nil }
            baseURL = url; self.token = token
        }
    }

    private let configuration: @Sendable () async -> Configuration?
    private let transport: any HTTPTransport

    /// The configuration is read per request, so a corrected token applies to items already queued.
    public init(transport: any HTTPTransport = URLSessionTransport(), configuration: @escaping @Sendable () async -> Configuration?) {
        self.transport = transport; self.configuration = configuration
    }

    public func value(_ request: ValuationRequest) async throws(ValuationError) -> Valuation {
        guard let configuration = await configuration() else { throw .notConfigured }
        var http = URLRequest(url: configuration.baseURL.appending(path: "v1/valuations"))
        http.httpMethod = "POST"
        http.timeoutInterval = 90
        http.setValue("Bearer \(configuration.token)", forHTTPHeaderField: "Authorization")
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let data: Data, response: HTTPURLResponse
        do {
            http.httpBody = try JSONEncoder().encode(request)
            (data, response) = try await transport.send(http)
        } catch {
            // Every transport failure is treated as poor signal: keep the item and try again.
            throw .offline
        }

        switch response.statusCode {
        case 200..<300:
            guard let valuation = try? JSONDecoder().decode(Valuation.self, from: data), valuation.schemaVersion == 1 else {
                throw .unexpectedResponse
            }
            return valuation
        case 401, 403: throw .unauthorised
        case 429: throw .rateLimited(retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        case 408, 500...: throw .server(status: response.statusCode)
        default:
            struct Body: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
            let message = (try? JSONDecoder().decode(Body.self, from: data))?.error.message
            throw .rejected(message: message ?? "The backend refused this photo (\(response.statusCode)).")
        }
    }
}
