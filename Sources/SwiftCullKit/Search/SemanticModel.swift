import Accelerate
import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// Pinned metadata and download locations for the optional on-device semantic model.
struct SemanticModelManifest: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        let name: String
        let sha256: String
        let bytes: Int64

        var url: URL { SemanticModelManifest.hostedBaseURL.appending(path: name) }
    }

    struct Files: Codable, Equatable, Sendable {
        let imageEncoder: File
        let textEncoder: File
        let tokenizer: File

        var all: [File] { [imageEncoder, textEncoder, tokenizer] }
    }

    let model: String
    let version: Int
    let embeddingDim: Int
    let imageSize: Int
    let contextLength: Int
    let files: Files

    /// Converted by palmier-io from google/siglip2-base-patch16-256 (Apache-2.0).
    static let hostedBaseURL = URL(string: "https://huggingface.co/palmier-io/siglip2-base-coreml/resolve/753b68cedb8061dde4ca3d5fb90dff1e382642a0")!

    static let siglip2 = SemanticModelManifest(
        model: "siglip2-base-patch16-256",
        version: 1,
        embeddingDim: 768,
        imageSize: 256,
        contextLength: 64,
        files: Files(
            imageEncoder: File(name: "ImageEncoder.mlpackage.zip",
                               sha256: "426115f240ead5faf69b073e08dd1b959d850ca5c592537cd81886992283b2fb",
                               bytes: 91_700_398),
            textEncoder: File(name: "TextEncoder.mlpackage.zip",
                              sha256: "48f80e35ce40a9dcdc55bef986a104d3153e1cfa78229bb45c4724f3f3427368",
                              bytes: 258_593_083),
            tokenizer: File(name: "tokenizer.zip",
                            sha256: "c37f2a8e8555d8561109564c4f60ee962b0072abddcfcfd599d321469d6d1ef5",
                            bytes: 5_460_173)
        )
    )

    var identifier: String { "\(model)-v\(version)" }
    var displayName: String { "SigLIP 2 Base" }
    var totalDownloadBytes: Int64 { files.all.reduce(0) { $0 + $1.bytes } }
}

enum SemanticVectors {
    /// Cosine scores are dot products because both encoders emit L2-normalized vectors.
    static let absoluteFloor: Float = 0.055
    static let relativeCutoff: Float = 0.82

    static func normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite) else { return [] }
        var result = vector
        var norm: Float = 0
        vDSP_svesq(vector, 1, &norm, vDSP_Length(vector.count))
        norm = norm.squareRoot()
        guard norm > 1e-12 else { return [] }
        let scale = 1 / norm
        vDSP_vsmul(vector, 1, [scale], &result, 1, vDSP_Length(vector.count))
        return result
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty, !b.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    /// Negative prompt strength for `normalize(vec(positive) - α * vec(negative))`.
    static let negativeWeight: Float = 0.65

    static func subtract(_ positive: [Float], _ negative: [Float],
                         weight: Float = negativeWeight) -> [Float] {
        guard !positive.isEmpty else { return [] }
        let base = normalize(positive)
        guard base.count == positive.count else { return [] }
        let negativeBase = normalize(negative)
        guard negative.count == positive.count, !negative.isEmpty,
              negativeBase.count == base.count else { return base }
        var combined = [Float](repeating: 0, count: base.count)
        for index in combined.indices {
            combined[index] = base[index] - weight * negativeBase[index]
        }
        let normalized = normalize(combined)
        return normalized.isEmpty ? combined : normalized
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let denominator = dot(a, a).squareRoot() * dot(b, b).squareRoot()
        guard denominator > 1e-12 else { return 0 }
        return dot(a, b) / denominator
    }

    /// Returns the minimum semantic score accepted for a query, or nil when nothing is close enough.
    static func cutoff(top: Float) -> Float? {
        guard top.isFinite, top >= absoluteFloor else { return nil }
        return max(absoluteFloor, top * relativeCutoff)
    }

    static func data(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func vector(from data: Data) -> [Float]? {
        guard data.count >= 4, data.count % 4 == 0 else { return nil }
        let vector = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite) else { return nil }
        return vector
    }
}

/// Pure Swift Gemma SentencePiece BPE tokenizer for the bundled SigLIP 2 tokenizer.json.
/// Parsing tokenizer.json once is expensive, so a compact binary cache (tokenizer-index.bin)
/// is written next to it and reused on later launches.
final class SemanticTokenizer: @unchecked Sendable {
    struct Dependencies: Sendable {
        let vocab: [String: Int]
        let mergeTable: [UInt64: UInt64]
        let contextLength: Int
        let eosID: Int
        let padID: Int
        let unkID: Int?
    }

    private static let magic = Array("SWT1".utf8)
    private static let cacheName = "tokenizer-index.bin"
    private let vocab: [String: Int]
    private let mergeTable: [UInt64: UInt64]
    private let contextLength: Int
    private let eosID: Int
    private let padID: Int
    private let unkID: Int?

    convenience init(tokenizerFolder: URL, contextLength: Int) throws {
        let jsonURL = tokenizerFolder.appending(path: "tokenizer.json")
        let cacheURL = tokenizerFolder.appending(path: Self.cacheName)
        let dependencies: Dependencies
        if let cached = try? Self.loadCache(cacheURL, contextLength: contextLength) {
            dependencies = cached
        } else {
            let built = try Self.buildFromJSON(jsonURL, contextLength: contextLength)
            try? Self.writeCache(built, to: cacheURL)
            dependencies = built
        }
        self.init(dependencies: dependencies)
    }

    init(dependencies: Dependencies) {
        self.vocab = dependencies.vocab
        self.mergeTable = dependencies.mergeTable
        self.contextLength = dependencies.contextLength
        self.eosID = dependencies.eosID
        self.padID = dependencies.padID
        self.unkID = dependencies.unkID
    }

    static func prepareCache(tokenizerFolder: URL, contextLength: Int) throws {
        let jsonURL = tokenizerFolder.appending(path: "tokenizer.json")
        let cacheURL = tokenizerFolder.appending(path: cacheName)
        let built = try buildFromJSON(jsonURL, contextLength: contextLength)
        try writeCache(built, to: cacheURL)
    }

    func tokenize(_ text: String) -> [Int32] {
        var normalized = String.UnicodeScalarView()
        normalized.reserveCapacity(text.unicodeScalars.count)
        let spaceReplacement = Unicode.Scalar(0x2581)!
        for scalar in text.unicodeScalars {
            normalized.append(scalar == " " ? spaceReplacement : scalar)
        }
        let piece = String(normalized)

        var symbols: [UInt32] = []
        symbols.reserveCapacity(piece.unicodeScalars.count)
        for scalar in piece.unicodeScalars {
            let character = String(scalar)
            if let id = vocab[character] {
                symbols.append(UInt32(id))
            } else if let unkID {
                // Fall back to UTF-8 byte tokens, matching SentencePiece byte fallback.
                for byte in character.utf8 {
                    let token = String(format: "<0x%02X>", byte)
                    symbols.append(UInt32(vocab[token] ?? unkID))
                }
            }
        }

        if symbols.count > 1 {
            while symbols.count > 1 {
                var bestRank = UInt64.max
                var bestKey: UInt64 = 0
                var index = 0
                while index + 1 < symbols.count {
                    let key = (UInt64(symbols[index]) << 32) | UInt64(symbols[index + 1])
                    if let entry = mergeTable[key] {
                        let rank = entry >> 32
                        if rank < bestRank {
                            bestRank = rank
                            bestKey = key
                        }
                    }
                    index += 1
                }
                guard bestRank != .max, let entry = mergeTable[bestKey] else { break }
                let left = UInt32(bestKey >> 32)
                let right = UInt32(bestKey & 0xffff_ffff)
                let merged = UInt32(entry & 0xffff_ffff)
                var output: [UInt32] = []
                output.reserveCapacity(symbols.count)
                var cursor = 0
                while cursor < symbols.count {
                    if cursor + 1 < symbols.count,
                       symbols[cursor] == left, symbols[cursor + 1] == right {
                        output.append(merged)
                        cursor += 2
                    } else {
                        output.append(symbols[cursor])
                        cursor += 1
                    }
                }
                guard output.count < symbols.count else { break }
                symbols = output
            }
        }

        var ids = symbols.map(Int32.init)
        ids.append(Int32(eosID))
        if contextLength > 0 {
            if ids.count > contextLength { ids = Array(ids.prefix(contextLength)) }
            if ids.count < contextLength {
                ids += Array(repeating: Int32(padID), count: contextLength - ids.count)
            }
        }
        return ids
    }

    // MARK: - Compact cache

    private struct RawTokenizer: Decodable {
        struct Model: Decodable {
            let vocab: [String: Int]
            let merges: [[String]]
        }
        let model: Model
    }

    private static func buildFromJSON(_ url: URL, contextLength: Int) throws -> Dependencies {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let raw = try JSONDecoder().decode(RawTokenizer.self, from: data)
        var mergeTable: [UInt64: UInt64] = [:]
        mergeTable.reserveCapacity(raw.model.merges.count)
        var rank: UInt64 = 0
        for pair in raw.model.merges {
            defer { rank &+= 1 }
            guard pair.count == 2,
                  let left = raw.model.vocab[pair[0]],
                  let right = raw.model.vocab[pair[1]],
                  let merged = raw.model.vocab[pair[0] + pair[1]] else { continue }
            let key = (UInt64(UInt32(left)) << 32) | UInt64(UInt32(right))
            if mergeTable[key] == nil {
                mergeTable[key] = (rank << 32) | UInt64(UInt32(merged))
            }
        }
        return Dependencies(vocab: raw.model.vocab,
                            mergeTable: mergeTable,
                            contextLength: contextLength,
                            eosID: raw.model.vocab["<eos>"] ?? 1,
                            padID: raw.model.vocab["<pad>"] ?? 0,
                            unkID: raw.model.vocab["<unk>"])
    }

    private static func writeCache(_ dependencies: Dependencies, to url: URL) throws {
        var data = Data()
        data.append(contentsOf: magic)
        let sorted = dependencies.vocab.sorted { $0.value < $1.value }
        append(UInt32(sorted.count), to: &data)
        for (token, id) in sorted {
            let bytes = Array(token.utf8)
            append(UInt32(id), to: &data)
            append(UInt32(bytes.count), to: &data)
            data.append(contentsOf: bytes)
        }
        // Rebuild the ordered merge list from the rank stored in the high 32 bits.
        let entries = dependencies.mergeTable.map { (key: $0.key, rank: $0.value >> 32, merged: UInt32($0.value & 0xffff_ffff)) }
            .sorted { $0.rank < $1.rank }
        append(UInt32(entries.count), to: &data)
        for entry in entries {
            append(UInt32(entry.key >> 32), to: &data)
            append(UInt32(entry.key & 0xffff_ffff), to: &data)
            append(entry.merged, to: &data)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func loadCache(_ url: URL, contextLength: Int) throws -> Dependencies {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var cursor = 0
        func readUInt32() throws -> UInt32 {
            guard cursor + 4 <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            let value = UInt32(data[cursor]) | (UInt32(data[cursor + 1]) << 8)
                | (UInt32(data[cursor + 2]) << 16) | (UInt32(data[cursor + 3]) << 24)
            cursor += 4
            return value
        }
        guard data.count >= 4, Array(data.prefix(4)) == magic else {
            throw CocoaError(.fileReadCorruptFile)
        }
        cursor = 4
        let vocabCount = try readUInt32()
        var vocab: [String: Int] = [:]
        vocab.reserveCapacity(Int(vocabCount))
        for _ in 0..<vocabCount {
            let id = try Int(readUInt32())
            let length = try Int(readUInt32())
            guard cursor + length <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            let token = String(decoding: data[cursor..<(cursor + length)], as: UTF8.self)
            cursor += length
            vocab[token] = id
        }
        let mergeCount = try readUInt32()
        var mergeTable: [UInt64: UInt64] = [:]
        mergeTable.reserveCapacity(Int(mergeCount))
        for rank in 0..<UInt64(mergeCount) {
            let left = try readUInt32()
            let right = try readUInt32()
            let merged = try readUInt32()
            let key = (UInt64(left) << 32) | UInt64(right)
            if mergeTable[key] == nil {
                mergeTable[key] = (rank << 32) | UInt64(merged)
            }
        }
        return Dependencies(vocab: vocab,
                            mergeTable: mergeTable,
                            contextLength: contextLength,
                            eosID: vocab["<eos>"] ?? 1,
                            padID: vocab["<pad>"] ?? 0,
                            unkID: vocab["<unk>"])
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }
}

/// Loads the downloaded Core ML encoders and turns images or text into 768-d vectors.
final class SemanticEmbedder: @unchecked Sendable {
    let spec: SemanticModelManifest
    private let imageEncoder: MLModel
    private let textEncoder: MLModel
    private let tokenizer: SemanticTokenizer

    enum EmbeddingError: LocalizedError {
        case badOutput
        case pixelBufferFailed

        var errorDescription: String? {
            switch self {
            case .badOutput: "模型输出格式不正确。"
            case .pixelBufferFailed: "无法创建图片输入。"
            }
        }
    }

    init(installed: InstalledSemanticModel,
         manifest: SemanticModelManifest = .siglip2,
         computeUnits: MLComputeUnits = .all) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        imageEncoder = try MLModel(contentsOf: installed.imageEncoderURL, configuration: configuration)
        textEncoder = try MLModel(contentsOf: installed.textEncoderURL, configuration: configuration)
        tokenizer = try SemanticTokenizer(tokenizerFolder: installed.tokenizerFolder,
                                          contextLength: manifest.contextLength)
        spec = manifest
    }

    func encode(image: CGImage) throws -> [Float] {
        let buffer = try Self.pixelBuffer(from: image, size: spec.imageSize)
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)])
        let output = try imageEncoder.prediction(from: input)
        return try Self.vector(from: output, dim: spec.embeddingDim)
    }

    func encode(text: String) throws -> [Float] {
        let tokens = tokenizer.tokenize(text)
        let array = try MLMultiArray(shape: [1, NSNumber(value: spec.contextLength)], dataType: .int32)
        for (index, token) in tokens.enumerated() {
            array[index] = NSNumber(value: token)
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["tokens": MLFeatureValue(multiArray: array)])
        let output = try textEncoder.prediction(from: input)
        return try Self.vector(from: output, dim: spec.embeddingDim)
    }

    private static func vector(from output: MLFeatureProvider, dim: Int) throws -> [Float] {
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue,
              array.count == dim else { throw EmbeddingError.badOutput }
        let values: [Float]
        if array.dataType == .float32 {
            values = array.withUnsafeBufferPointer(ofType: Float.self) { Array($0) }
        } else {
            values = (0..<dim).map { array[$0].floatValue }
        }
        let normalized = SemanticVectors.normalize(values)
        guard normalized.count == dim else { throw EmbeddingError.badOutput }
        return normalized
    }

    private static func pixelBuffer(from image: CGImage, size: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferCGImageCompatibilityKey: true,
                          kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, size, size,
                                  kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { throw EmbeddingError.pixelBufferFailed }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: size, height: size,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw EmbeddingError.pixelBufferFailed }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        // SigLIP 2 squash-resizes the full frame to a square and scales pixels into [-1, 1].
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return buffer
    }
}
