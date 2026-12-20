import Foundation
import Synchronization

extension LocalMediaProxyServer {
    /// 连接混流生产线程与异步 `NWConnection.send` 的有界背压闸门，避免慢速电视端撑爆内存。
    final class BoundedChunkGate: @unchecked Sendable {
        private let maxPendingBytes: Int
        private let lowWatermarkBytes: Int
        private let condition = NSCondition()
        private var pendingBytes = 0
        private var aborted = false

        init(maxPendingBytes: Int, lowWatermarkBytes: Int) {
            self.maxPendingBytes = maxPendingBytes
            self.lowWatermarkBytes = lowWatermarkBytes
        }

        func reserve(_ bytes: Int) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            while !aborted, pendingBytes >= maxPendingBytes {
                condition.wait()
            }
            guard !aborted else { return false }
            pendingBytes += bytes
            return true
        }

        func release(_ bytes: Int) {
            condition.lock()
            pendingBytes = max(0, pendingBytes - bytes)
            if pendingBytes <= lowWatermarkBytes || aborted {
                condition.broadcast()
            }
            condition.unlock()
        }

        func abort() {
            condition.lock()
            aborted = true
            condition.broadcast()
            condition.unlock()
        }
    }

    enum UpstreamEvent: Sendable {
        case response(HTTPURLResponse)
        case chunk(Data)
    }

    final class UpstreamDelegate: NSObject, URLSessionDataDelegate {
        private struct Flow {
            var pendingBytes = 0
            var suspended = false
            var finished = false
        }

        private let flow = Mutex(Flow())
        private let continuation: AsyncThrowingStream<UpstreamEvent, any Error>.Continuation
        private let allowedDomains: Set<String>

        init(
            continuation: AsyncThrowingStream<UpstreamEvent, any Error>.Continuation,
            allowedDomains: Set<String>
        ) {
            self.continuation = continuation
            self.allowedDomains = allowedDomains
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let target = request.url,
                  HTTPRequestParser.isAllowedUpstreamURL(target, allowedDomainSuffixes: allowedDomains) else {
                flow.withLock { $0.finished = true }
                continuation.finish(throwing: URLError(.noPermissionsToReadFile))
                task.cancel()
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let response = response as? HTTPURLResponse else {
                continuation.finish(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            continuation.yield(.response(response))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            flow.withLock { flow in
                flow.pendingBytes += data.count
                if !flow.suspended, flow.pendingBytes >= 256 * 1024 {
                    flow.suspended = true
                    dataTask.suspend()
                }
            }
            continuation.yield(.chunk(data))
        }

        func didForward(_ count: Int, from task: URLSessionDataTask) {
            flow.withLock { flow in
                flow.pendingBytes = max(0, flow.pendingBytes - count)
                if !flow.finished, flow.suspended, flow.pendingBytes <= 128 * 1024 {
                    flow.suspended = false
                    task.resume()
                }
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            flow.withLock { $0.finished = true }
            continuation.finish(throwing: error)
        }
    }
}
