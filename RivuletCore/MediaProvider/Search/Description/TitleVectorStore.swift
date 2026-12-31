// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import Foundation

/// Each title's `TitleMeaningModel` vector, kept in Caches so a title is read once. Keyed by a hash
/// of its text: no title or server is written, and a changed plot is read again.
nonisolated struct TitleVectorStore: Sendable {
    private let file: URL
    /// Nil until first asked for.
    private var loaded: [UInt64: TitleMeaningModel.Vector]?
    private var isChanged = false

    init(file: URL = URL.cachesDirectory.appending(path: "TitleMeanings.v1.bin")) { self.file = file }

    private var vectors: [UInt64: TitleMeaningModel.Vector] {
        mutating get {
            if loaded == nil { loaded = load() }
            return loaded ?? [:]
        }
    }

    var count: Int { mutating get { vectors.count } }

    mutating func has(_ text: String) -> Bool { vectors[Self.hash(text)] != nil }

    mutating func add(_ vector: TitleMeaningModel.Vector, for text: String) {
        _ = vectors
        loaded?[Self.hash(text)] = vector
        isChanged = true
    }

    /// One vector a text, nil when any is missing.
    mutating func vectors(for texts: [String]) -> [TitleMeaningModel.Vector]? {
        var found: [TitleMeaningModel.Vector] = []
        found.reserveCapacity(texts.count)
        let vectors = vectors
        for text in texts {
            guard let vector = vectors[Self.hash(text)] else { return nil }
            found.append(vector)
        }
        return found
    }

    mutating func keep(only texts: [String]) {
        let wanted = Set(texts.map(Self.hash))
        guard vectors.keys.contains(where: { !wanted.contains($0) }) else { return }
        loaded = vectors.filter { wanted.contains($0.key) }
        isChanged = true
    }

    mutating func save() {
        guard isChanged, let vectors = loaded else { return }
        var data = Data(capacity: vectors.count * Self.recordSize)
        for (hash, vector) in vectors {
            withUnsafeBytes(of: hash.littleEndian) { data.append(contentsOf: $0) }
            vector.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        if (try? data.write(to: file, options: .atomic)) != nil { isChanged = false }
    }

    private static let recordSize = 8 + TitleMeaningModel.width

    private func load() -> [UInt64: TitleMeaningModel.Vector] {
        guard let data = try? Data(contentsOf: file), data.count.isMultiple(of: Self.recordSize) else { return [:] }
        var out: [UInt64: TitleMeaningModel.Vector] = [:]
        data.withUnsafeBytes { bytes in
            for start in stride(from: 0, to: bytes.count, by: Self.recordSize) {
                let hash = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: start, as: UInt64.self))
                out[hash] = bytes[(start + 8)..<(start + Self.recordSize)].map { Int8(bitPattern: $0) }
            }
        }
        return out
    }

    /// FNV-1a: the same on every launch, unlike `Hasher`.
    private static func hash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf29ce484222325) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }
}
