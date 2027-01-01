import Accelerate
import CoreML
import Foundation
import ImageIO

enum EncoderError: LocalizedError {
    case resource(String), invalidVector, noTokens
    var errorDescription: String? {
        switch self {
        case .resource(let name): "缺少模型资源 \(name)"
        case .invalidVector: "编码器未返回有效的 512 维向量"
        case .noTokens: "查询未包含可识别的词"
        }
    }
}

struct WordPiece {
    private let vocab: [String: Int32]

    init() throws {
        guard let url = Bundle.main.url(forResource: "ChineseCLIPVocab", withExtension: "txt") else {
            throw EncoderError.resource("ChineseCLIPVocab.txt")
        }
        let words = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        vocab = Dictionary(words.enumerated().map { ($0.element, Int32($0.offset)) },
                           uniquingKeysWith: { first, _ in first })
        guard vocab["[CLS]"] == 101, vocab["[SEP]"] == 102 else { throw EncoderError.noTokens }
    }

    func tokenize(_ text: String) throws -> [Int32] {
        var tokens: [Int32] = [101]
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            defer { word = "" }
            var rest = word[...]
            var pieces: [Int32] = []
            while !rest.isEmpty {
                var end = rest.endIndex
                var piece: Int32?
                while end > rest.startIndex {
                    if let id = vocab[(pieces.isEmpty ? "" : "##") + rest[..<end]] {
                        piece = id
                        break
                    }
                    end = rest.index(before: end)
                }
                guard let piece else { tokens.append(100); return }
                pieces.append(piece)
                rest = rest[end...]
            }
            tokens += pieces
        }
        let folded = text.prefix(512).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        for char in folded {
            let han = char.unicodeScalars.first.map { (0x3400...0x9fff).contains($0.value) || (0x20000...0x3134f).contains($0.value) } ?? false
            if char.isWhitespace || char.isPunctuation || char.isSymbol || han {
                flush()
                if !char.isWhitespace { tokens.append(vocab[String(char)] ?? 100) }
            } else { word.append(char) }
            if tokens.count >= 51 { break }
        }
        flush()
        tokens = Array(tokens.prefix(51))
        guard tokens.dropFirst().contains(where: { $0 != 100 }) else { throw EncoderError.noTokens }
        tokens.append(102)
        return tokens + Array(repeating: 0, count: 52 - tokens.count)
    }
}

enum CLIPVector {
    static let dimension = 512
    static let byteCount = dimension * MemoryLayout<Float>.size

    static func normalized(_ values: [Float]) throws -> [Float] {
        let norm = sqrt(vDSP.sumOfSquares(values))
        guard values.count == dimension, norm.isFinite, norm > 1e-8 else { throw EncoderError.invalidVector }
        return vDSP.divide(values, norm)
    }
}

// Each encoder is isolated. A foreground query need not wait for a background GIF to finish.
actor ChineseCLIP {
    static let image = ChineseCLIP(name: "DeckImage")
    static let text = ChineseCLIP(name: "DeckText")
    let name: String
    private var model: MLModel?
    private var automatic = false
    private var tokenizer: WordPiece?
    private var eviction: Task<Void, Never>?
    private var lastQuery: (String, [Float])?

    private init(name: String) { self.name = name }

    static func configuration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        #if arch(arm64)
        config.computeUnits = .cpuAndNeuralEngine
        #else
        config.computeUnits = .all
        #endif
        return config
    }

    func unload() {
        eviction?.cancel()
        eviction = nil
        model = nil
        tokenizer = nil
        lastQuery = nil
    }

    private func predict(input: String, value: MLFeatureValue) throws -> [Float] {
        do {
            return try run(input: input, value: value)
        } catch {
            try Task.checkCancellation()
            guard !automatic, Self.configuration().computeUnits != .all else { throw error }
            model = nil
            automatic = true
            return try run(input: input, value: value)
        }
    }

    private func run(input: String, value: MLFeatureValue) throws -> [Float] {
        try Task.checkCancellation()
        if model == nil {
            guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else {
                throw EncoderError.resource(name)
            }
            let config = Self.configuration()
            if automatic { config.computeUnits = .all }
            model = try MLModel(contentsOf: url, configuration: config)
        }
        eviction?.cancel()
        eviction = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            await self?.unload()
        }
        let features = try MLDictionaryFeatureProvider(dictionary: [input: value])
        guard let output = try model?.prediction(from: features).featureValue(for: "embedding")?.multiArrayValue,
              output.count == CLIPVector.dimension else { throw EncoderError.invalidVector }
        return try CLIPVector.normalized((0..<output.count).map { output[$0].floatValue })
    }

    func embed(text: String) throws -> [Float] {
        if let lastQuery, lastQuery.0 == text { return lastQuery.1 }
        return try autoreleasepool {
            if tokenizer == nil { tokenizer = try WordPiece() }
            guard let tokenizer else { throw EncoderError.noTokens }
            let ids = try tokenizer.tokenize(text)
            let input = try MLMultiArray(shape: [1, 52], dataType: .int32)
            for (index, id) in ids.enumerated() { input[index] = NSNumber(value: id) }
            let result = try predict(input: "tokens", value: MLFeatureValue(multiArray: input))
            lastQuery = (text, result)
            return result
        }
    }

    func embed(file: MediaFile) throws -> [Float] {
        try file.checkFile()
        var sum = [Float](repeating: 0, count: CLIPVector.dimension)
        for frame in file.sampleFrames {
            try Task.checkCancellation()
            try autoreleasepool {
                let source = try MediaReader.open(file.url)
                let image = try MediaReader.thumbnail(source, index: frame, pixels: 448)
                let pixels = try MLFeatureValue(cgImage: image, pixelsWide: 224, pixelsHigh: 224,
                    pixelFormatType: kCVPixelFormatType_32BGRA, options: [:])
                let features = try predict(input: "pixels", value: pixels)
                vDSP.add(sum, features, result: &sum)
            }
        }
        return try CLIPVector.normalized(sum)
    }
}
