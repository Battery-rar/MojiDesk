import Foundation
import Vision

extension MediaFile {
    var sampleFrames: [Int] {
        if frames <= 1 { return [0] }
        if frames == 2 { return [0, 1] }
        return [0, frames / 2, frames - 1]
    }
}

protocol ImageAnalysis: Sendable {
    func recognize(_ file: MediaFile) async throws -> String
    func vector(_ file: MediaFile) async throws -> [Float]
}

actor LocalAnalysis: ImageAnalysis {
    func recognize(_ file: MediaFile) throws -> String {
        try file.checkFile()
        var seen = Set<String>()
        var lines = [String]()
        for index in file.sampleFrames {
            try Task.checkCancellation()
            try autoreleasepool {
                let source = try MediaReader.open(file.url)
                let image = try MediaReader.thumbnail(source, index: index, pixels: 1280)
                let request = VNRecognizeTextRequest()
                request.preferBackgroundProcessing = true
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                let supported = try request.supportedRecognitionLanguages()
                let languages = ["zh-Hans", "zh-Hant", "en-US"].filter(supported.contains)
                if !languages.isEmpty { request.recognitionLanguages = languages }
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                for observation in request.results ?? [] {
                    guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.25 else { continue }
                    let line = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !line.isEmpty, seen.insert(line).inserted { lines.append(line) }
                }
            }
        }
        return String(lines.joined(separator: "\n").prefix(8192))
    }

    func vector(_ file: MediaFile) async throws -> [Float] {
        try await ChineseCLIP.image.embed(file: file)
    }
}
