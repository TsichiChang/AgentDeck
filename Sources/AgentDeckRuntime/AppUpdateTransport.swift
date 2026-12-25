import AgentDeckDomain
import Foundation

// MARK: - Transport Port

public struct AppUpdateHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public let etag: String?

    public init(statusCode: Int, data: Data, etag: String? = nil) {
        self.statusCode = statusCode
        self.data = data
        self.etag = etag
    }
}

public protocol AppUpdateTransport: Sendable {
    func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse
    func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int
}

// MARK: - Live URLSession Transport

public final class URLSessionAppUpdateTransport: AppUpdateTransport, @unchecked Sendable {
    private let userAgent: String
    private let configurationFactory: @Sendable () -> URLSessionConfiguration

    public init(userAgent: String) {
        self.userAgent = userAgent
        self.configurationFactory = { .ephemeral }
    }

    init(
        userAgent: String,
        configurationFactory: @escaping @Sendable () -> URLSessionConfiguration
    ) {
        self.userAgent = userAgent
        self.configurationFactory = configurationFactory
    }

    public func fetch(url: URL, accept: String?, ifNoneMatch: String?) async throws -> AppUpdateHTTPResponse {
        guard GitHubReleaseParser.isTrustedDownloadHost(url) else {
            throw AppUpdateError.untrustedDownloadURL(url.absoluteString)
        }
        let config = configurationFactory()
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let delegate = TrustedHostRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        if url.host?.lowercased() == "api.github.com" {
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        if let ifNoneMatch {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdateError.httpStatus(0)
        }
        return AppUpdateHTTPResponse(
            statusCode: http.statusCode,
            data: data,
            etag: http.value(forHTTPHeaderField: "ETag")
        )
    }

    public func download(
        url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> Int {
        guard GitHubReleaseParser.isTrustedDownloadHost(url) else {
            throw AppUpdateError.untrustedDownloadURL(url.absoluteString)
        }
        try Task.checkCancellation()

        let config = configurationFactory()
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        let cancelHandle = DownloadCancellationHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = StreamingDownloadDelegate(
                    destinationURL: destinationURL,
                    onProgress: onProgress,
                    continuation: continuation,
                    onFinished: { cancelHandle.clear() }
                )
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                let task = session.downloadTask(with: request)
                delegate.attach(session: session, task: task)
                if cancelHandle.attach(delegate: delegate) {
                    task.resume()
                } else {
                    delegate.cancel()
                }
            }
        } onCancel: {
            cancelHandle.cancel()
        }
    }
}

final class DownloadProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let minInterval: Duration
    private let minDelta: Double
    private var lastEmittedTime: ContinuousClock.Instant?
    private var lastEmittedProgress: Double?
    private var hasEmittedIndeterminate = false

    init(minInterval: Duration = .milliseconds(80), minDelta: Double = 0.01) {
        self.minInterval = minInterval
        self.minDelta = minDelta
    }

    func shouldEmit(_ progress: Double?, now: ContinuousClock.Instant = .now) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let progress else {
            guard !hasEmittedIndeterminate else { return false }
            hasEmittedIndeterminate = true
            lastEmittedTime = now
            lastEmittedProgress = nil
            return true
        }

        let clamped = min(1.0, max(0.0, progress))
        if lastEmittedTime == nil {
            lastEmittedTime = now
            lastEmittedProgress = clamped
            hasEmittedIndeterminate = false
            return true
        }
        if clamped >= 1.0 {
            if let prev = lastEmittedProgress, prev >= 1.0 {
                return false
            }
            lastEmittedTime = now
            lastEmittedProgress = 1.0
            hasEmittedIndeterminate = false
            return true
        }

        let intervalMet = lastEmittedTime.map { $0.duration(to: now) >= minInterval } ?? true
        let deltaMet = lastEmittedProgress.map { abs(clamped - $0) >= minDelta } ?? true
        guard intervalMet && deltaMet else {
            return false
        }
        lastEmittedTime = now
        lastEmittedProgress = clamped
        hasEmittedIndeterminate = false
        return true
    }
}

private final class DownloadCancellationHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var delegate: StreamingDownloadDelegate?

    func attach(delegate: StreamingDownloadDelegate) -> Bool {
        lock.lock()
        if cancelled {
            lock.unlock()
            return false
        }
        self.delegate = delegate
        lock.unlock()
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let activeDelegate = delegate
        delegate = nil
        lock.unlock()
        activeDelegate?.cancel()
    }

    func clear() {
        lock.lock()
        delegate = nil
        lock.unlock()
    }
}

private final class TrustedHostRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let nextURL = request.url, GitHubReleaseParser.isTrustedDownloadHost(nextURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double?) -> Void
    private let onFinished: @Sendable () -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Error>?
    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var moveError: Error?

    init(
        destinationURL: URL,
        onProgress: @escaping @Sendable (Double?) -> Void,
        continuation: CheckedContinuation<Int, Error>,
        onFinished: @escaping @Sendable () -> Void = {}
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        self.continuation = continuation
        self.onFinished = onFinished
    }

    func attach(session: URLSession, task: URLSessionDownloadTask) {
        lock.lock()
        self.session = session
        self.downloadTask = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        let activeTask = downloadTask
        downloadTask = nil
        lock.unlock()
        onFinished()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        cont?.resume(throwing: CancellationError())
    }

    private func finish(with result: Result<Int, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        downloadTask = nil
        lock.unlock()
        onFinished()
        activeSession?.finishTasksAndInvalidate()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let nextURL = request.url, GitHubReleaseParser.isTrustedDownloadHost(nextURL) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 {
            let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            onProgress(fraction)
        } else {
            onProgress(nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Must relocate the temporary file synchronously before this delegate callback returns.
        let isStillActive = lock.withLock { continuation != nil }
        guard isStillActive else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
        } catch {
            lock.lock()
            moveError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
            return
        }
        lock.lock()
        let recordedMoveError = moveError
        lock.unlock()
        if let recordedMoveError {
            finish(with: .failure(recordedMoveError))
            return
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        finish(with: .success(status))
    }
}
