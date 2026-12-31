// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Copyright (C) 2026 Bain Gurley

import CoreML
import Foundation

/// bge-small-en-v1.5 as Core ML with 4-bit weights: turns English text into a vector that points
/// the same way for texts that mean the same. Runs on the device; nothing is sent anywhere.
nonisolated final class TitleMeaningModel {
    typealias Vector = [Int8]
    static let width = 384
    private static let tokenLimit = 128
    /// Vectors have length 1, so their values are small; this fills an Int8. Only their order matters.
    private static let scale: Float = 400
    /// What the model expects in front of a search, but not in front of what is searched.
    private static let queryPrefix = "Represent this sentence for searching relevant passages: "

    private let model: MLModel
    private let tokenizer: WordPiece

    /// The Apple TV HD (2 GB) searches by words alone.
    static var isSupported: Bool { ProcessInfo.processInfo.physicalMemory > 2_500_000_000 }

    init?(bundle: Bundle = .main) {
        let configuration = MLModelConfiguration()
        // The speech model's lesson: other units cost over 1 GB on older Apple TVs.
        configuration.computeUnits = .cpuOnly
        guard let url = bundle.url(forResource: "TitleMeaning", withExtension: "mlmodelc"),
              let vocabulary = bundle.url(forResource: "TitleMeaningVocab", withExtension: "txt"),
              let text = try? String(contentsOf: vocabulary, encoding: .utf8),
              let tokenizer = WordPiece(vocabulary: text),
              let model = try? MLModel(contentsOf: url, configuration: configuration) else { return nil }
        self.model = model
        self.tokenizer = tokenizer
    }

    func query(_ text: String) -> Vector? { vector(Self.queryPrefix + text) }

    func vector(_ text: String) -> Vector? {
        let ids = tokenizer.encode(text, limit: Self.tokenLimit)
        let shape = [1, NSNumber(value: Self.tokenLimit)]
        guard let input = try? MLMultiArray(shape: shape, dataType: .int32),
              let mask = try? MLMultiArray(shape: shape, dataType: .int32) else { return nil }
        for index in 0..<Self.tokenLimit {
            input[index] = NSNumber(value: index < ids.count ? ids[index] : 0)
            mask[index] = index < ids.count ? 1 : 0
        }
        guard let features = try? MLDictionaryFeatureProvider(dictionary: ["input_ids": input, "attention_mask": mask]),
              let output = try? model.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
              output.count == Self.width else { return nil }
        return (0..<Self.width).map { Int8(max(-127, min(127, (output[$0].floatValue * Self.scale).rounded()))) }
    }

    /// How alike two vectors are, 1 the same.
    static func likeness(_ a: Vector, _ b: Vector) -> Float {
        var sum: Int32 = 0
        for index in 0..<min(a.count, b.count) { sum += Int32(a[index]) * Int32(b[index]) }
        return Float(sum) / (scale * scale)
    }
}
