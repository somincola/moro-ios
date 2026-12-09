import Foundation

/// URLSession delegate callbacks are serialized, and cancellation may arrive on any thread.
/// The lock protects the continuation, transfer buffer and session across that boundary.
nonisolated final class BoundedAvatarDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumFileBytes = 2 * 1024 * 1024

    struct Result {
        let data: Data
        let cacheable: Bool
    }
    private let allowsRedirect: (@Sendable (URL) -> Bool)?
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Result, Error>?
    private var session: URLSession?
    private var data = Data()
    private var cacheable = true
    private var finished = false

    private init(allowsRedirect: (@Sendable (URL) -> Bool)?) {
        self.allowsRedirect = allowsRedirect
    }

    static func load(_ url: URL, configuration: URLSessionConfiguration = .ephemeral,
                     resourceTimeout: TimeInterval = 30, allowsRedirect: (@Sendable (URL) -> Bool)? = nil) async throws -> Result {
        let download = BoundedAvatarDownload(allowsRedirect: allowsRedirect)
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = min(20, resourceTimeout)
        configuration.timeoutIntervalForResource = resourceTimeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { download.start(url, configuration: configuration, continuation: $0) }
        } onCancel: { download.finish(.failure(CancellationError())) }
    }

    private func start(_ url: URL, configuration: URLSessionConfiguration, continuation: CheckedContinuation<Result, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        lock.unlock()
        session.dataTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if let allowsRedirect, request.url.map(allowsRedirect) != true { completionHandler(nil) }
        else { completionHandler(request) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.expectedContentLength <= Self.maximumFileBytes else {
            completionHandler(.cancel)
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        lock.withLock {
            cacheable = !(response.value(forHTTPHeaderField: "Cache-Control") ?? "")
                .lowercased().contains("no-store")
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let accepted = lock.withLock {
            guard !finished, data.count + chunk.count <= Self.maximumFileBytes else { return false }
            data.append(chunk)
            return true
        }
        if !accepted { finish(.failure(URLError(.dataLengthExceedsMaximum))) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
        else {
            let result = lock.withLock { Result(data: data, cacheable: cacheable) }
            finish(.success(result))
        }
    }

    private func finish(_ result: Swift.Result<Result, Error>) {
        let state = lock.withLock { () -> (CheckedContinuation<Result, Error>?, URLSession?) in
            guard !finished else { return (nil, nil) }
            finished = true
            let state = (continuation, session)
            continuation = nil
            session = nil
            data = Data()
            return state
        }
        state.1?.invalidateAndCancel()
        state.0?.resume(with: result)
    }
}
