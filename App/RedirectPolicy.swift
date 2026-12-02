import Foundation

extension URLSessionConfiguration {
    static func forPallasConnection(to url: URL?) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        return config
    }
}

final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Follows HTTPS redirects only, stripping Authorization headers across hosts.
final class SafeHTTPSRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let nextURL = request.url, nextURL.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        var sanitized = request
        if task.originalRequest?.url?.host?.lowercased() != nextURL.host?.lowercased() {
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }
}

enum BoundedTransferError: Error {
    case tooLarge
    case cancelled
}

/// Chunked URLSession transfer that aborts immediately if the response exceeds `maxBytes`,
/// avoiding byte-by-byte AsyncBytes overhead while keeping memory strictly bounded.
enum BoundedHTTP {
    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        let followHTTPSRedirects: Bool
        private let lock = NSLock()
        private var response: URLResponse?
        private var buffer = Data()
        private var overflowed = false
        private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        private var session: URLSession?
        private var task: URLSessionDataTask?

        init(limit: Int, followHTTPSRedirects: Bool) {
            self.limit = limit
            self.followHTTPSRedirects = followHTTPSRedirects
        }

        func start(_ request: URLRequest, configuration: URLSessionConfiguration, continuation: CheckedContinuation<(Data, URLResponse), Error>) {
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            let task = session.dataTask(with: request)
            lock.lock()
            self.continuation = continuation
            self.session = session
            self.task = task
            lock.unlock()
            task.resume()
        }

        func cancel() {
            lock.lock()
            let task = self.task
            let cont = self.continuation
            self.continuation = nil
            let session = self.session
            self.session = nil
            self.task = nil
            lock.unlock()
            task?.cancel()
            session?.invalidateAndCancel()
            cont?.resume(throwing: CancellationError())
        }

        private func finish(_ result: Result<(Data, URLResponse), Error>) {
            lock.lock()
            let cont = self.continuation
            self.continuation = nil
            let session = self.session
            self.session = nil
            self.task = nil
            lock.unlock()
            session?.finishTasksAndInvalidate()
            cont?.resume(with: result)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard followHTTPSRedirects, let nextURL = request.url, nextURL.scheme?.lowercased() == "https" else {
                completionHandler(nil)
                return
            }
            var sanitized = request
            if task.originalRequest?.url?.host?.lowercased() != nextURL.host?.lowercased() {
                sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
                sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            }
            completionHandler(sanitized)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let expected = response.expectedContentLength
            if expected > 0 && expected > Int64(limit) {
                lock.lock()
                overflowed = true
                lock.unlock()
                completionHandler(.cancel)
                finish(.failure(BoundedTransferError.tooLarge))
                return
            }
            lock.lock()
            self.response = response
            if expected > 0 && expected <= Int64(min(limit, 8 * 1024 * 1024)) {
                buffer.reserveCapacity(Int(expected))
            }
            lock.unlock()
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            if buffer.count + data.count > limit {
                overflowed = true
                lock.unlock()
                dataTask.cancel()
                finish(.failure(BoundedTransferError.tooLarge))
                return
            }
            buffer.append(data)
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let isOverflow = overflowed
            let data = buffer
            let resp = response
            lock.unlock()
            if isOverflow {
                finish(.failure(BoundedTransferError.tooLarge))
            } else if let error {
                finish(.failure(error))
            } else if let resp {
                finish(.success((data, resp)))
            } else {
                finish(.failure(URLError(.badServerResponse)))
            }
        }
    }

    static func data(for request: URLRequest, limit: Int, configuration: URLSessionConfiguration = .ephemeral,
                     followHTTPSRedirects: Bool = false) async throws -> (Data, URLResponse) {
        let collector = Collector(limit: limit, followHTTPSRedirects: followHTTPSRedirects)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                collector.start(request, configuration: configuration, continuation: continuation)
            }
        } onCancel: {
            collector.cancel()
        }
    }
}
