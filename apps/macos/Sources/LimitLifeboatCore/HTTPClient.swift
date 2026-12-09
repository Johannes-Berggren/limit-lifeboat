import Foundation

/// The one seam every network call in Core goes through, so tests can swap in
/// a recording mock instead of hitting real endpoints.
public protocol HTTPClienting: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionHTTPClient: HTTPClienting {
    private let session: URLSession

    /// Usage reads stay snappy at 15 seconds. Callers whose request cannot be
    /// repeated safely, like the single-use OAuth token exchange, pass a longer
    /// limit so a slow answer is waited for instead of abandoned.
    public init(timeoutInterval: TimeInterval = 15) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeoutInterval
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }
}
