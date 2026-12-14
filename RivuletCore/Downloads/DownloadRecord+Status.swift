// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2025-2026 Bain Gurley

import Foundation

extension DownloadRecord {
    /// What a row or menu says about this download.
    var statusText: String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        switch state {
        case .waitingForNetwork:
            return String(localized: "Waiting for Wi-Fi")
        case .waitingForServer:
            return String(localized: "Waiting for Server")
        case .preparing(let progress):
            return String(localized: "Preparing on Server")
        case .downloading:
            guard let expected = expectedBytes, expected > 0 else {
                return receivedBytes > 0 ? size(receivedBytes) : String(localized: "Downloading")
            }
            // Received in the total's unit, padded with digit-wide figure spaces to its width.
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            formatter.allowedUnits = expected >= 1_000_000_000 ? .useGB : .useMB
            formatter.zeroPadsFractionDigits = true
            let total = formatter.string(fromByteCount: expected)
            let received = formatter.string(fromByteCount: min(receivedBytes, expected))
            return String(repeating: "\u{2007}", count: max(0, total.count - received.count)) + "\(received) / \(total)"
        case .paused, .pausedByUser:
            return String(localized: "Paused")
        case .failed(let reason):
            return String(localized: "Failed: \(reason)")
        case .completed:
            return [String(localized: "Downloaded"), outputLabel, expectedBytes.map(size)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// The row's trailing percent while there is progress to show.
    var percentText: String? { progress.map { "\(Int($0 * 100))%" } }

    /// 0 to 1 while the server converts or the file transfers.
    var progress: Double? {
        switch state {
        case .preparing(let progress):
            return min(max(progress / 100, 0), 1)
        case .downloading, .pausedByUser:
            guard let expected = expectedBytes, expected > 0 else { return nil }
            return min(Double(receivedBytes) / Double(expected), 1)
        default:
            return nil
        }
    }
}

extension DownloadRecord {
    /// 0 to 1 across the whole download: a conversion's server half, then the transfer.
    var overallFraction: Double {
        let converted = quality != StreamingQuality.original.rawValue
        switch state {
        case .completed, .failed: return 1
        case .preparing: return (progress ?? 0) * 0.5
        case .downloading, .pausedByUser: return (converted ? 0.5 : 0) + (progress ?? 0) * (converted ? 0.5 : 1)
        default: return 0
        }
    }
}
