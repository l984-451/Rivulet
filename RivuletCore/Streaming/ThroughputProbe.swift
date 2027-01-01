// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

/// Measures the link to a server by timing a ranged read of the file Auto would play.
nonisolated enum ThroughputProbe {
    static let byteLimit = 4 << 20

    /// Rate from bytes received after the first byte; nil when too little arrived to judge.
    /// A read too quick to time counts as 50 ms: a fast link, rated at its floor.
    static func kbps(bytes: Int, seconds: TimeInterval) -> Int? {
        guard bytes >= 64 * 1024 else { return nil }
        return Int(Double(bytes) * 8 / max(seconds, 0.05) / 1000)
    }

    /// The whole range is read under `deadline`. A read cut off there still measures, so a
    /// slow link reads slow, not failed.
    static let deadline: TimeInterval = 4

    /// The rate of a read cut off at the deadline: everything received over the whole wait.
    static func partialKbps(bytes: Int64, seconds: TimeInterval) -> Int? {
        guard bytes > 0, seconds > 0 else { return nil }
        return Int(Double(bytes) * 8 / seconds / 1000)
    }

    /// Timed by URLSession's own metrics (first to last body byte). A byte-at-a-time read loop
    /// under-measured about 2.5x, even on a Mac, because the loop's own cost capped the rate.
    /// `data` performs the request with a task delegate; a Plex caller passes its trusting
    /// session (raw-IP servers fail TLS on `.shared`).
    @concurrent static func measure(
        url: URL, headers: [String: String] = [:],
        data perform: @escaping @Sendable (URLRequest, URLSessionTaskDelegate) async throws -> (Data, URLResponse)
            = { try await URLSession.shared.data(for: $0, delegate: $1) }
    ) async -> Int? {
        var request = URLRequest(url: url, timeoutInterval: 5)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-\(byteLimit - 1)", forHTTPHeaderField: "Range")
        let metrics = MetricsCollector()
        let fetch = Task { try await perform(request, metrics) }
        let started = Date()
        // Cut off at the deadline, or as soon as more than the range has arrived: a server
        // that ignores Range must not fill memory. Checked every 100 ms.
        let timer = Task {
            while Date().timeIntervalSince(started) < deadline, metrics.bytesReceived <= Int64(byteLimit) {
                guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
            }
            metrics.cutOff(after: Date().timeIntervalSince(started))
            fetch.cancel()
        }
        defer { timer.cancel() }
        guard let (data, response) = try? await fetch.value else {
            return metrics.cutOffRead.flatMap { partialKbps(bytes: $0.bytes, seconds: $0.seconds) }
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            return nil
        }
        // Metrics arrive before the call returns; without them, no guess.
        guard let transfer = metrics.transferSeconds else { return nil }
        return kbps(bytes: data.count, seconds: transfer)
    }

    /// Collects the body's transfer time from the task's metrics, and what a read cut off at
    /// the deadline had received by then (only when the response was a success).
    private final class MetricsCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval?
        private var task: URLSessionTask?
        private var cutOff: (bytes: Int64, seconds: TimeInterval)?
        var transferSeconds: TimeInterval? { lock.lock(); defer { lock.unlock() }; return seconds }
        var cutOffRead: (bytes: Int64, seconds: TimeInterval)? { lock.lock(); defer { lock.unlock() }; return cutOff }
        var bytesReceived: Int64 { lock.lock(); defer { lock.unlock() }; return task?.countOfBytesReceived ?? 0 }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            lock.lock(); self.task = task; lock.unlock()
        }

        func cutOff(after elapsed: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            guard let task, let status = (task.response as? HTTPURLResponse)?.statusCode,
                  (200..<300).contains(status) else { return }
            cutOff = (task.countOfBytesReceived, elapsed)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            guard let last = metrics.transactionMetrics.last,
                  let start = last.responseStartDate, let end = last.responseEndDate else { return }
            lock.lock(); seconds = end.timeIntervalSince(start); lock.unlock()
        }
    }
}
