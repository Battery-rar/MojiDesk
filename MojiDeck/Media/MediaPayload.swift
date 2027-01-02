import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SendMode: String, CaseIterable, Identifiable {
    case automatic = "自动"
    case file = "文件"
    case still = "静态 PNG"
    var id: Self { self }
}

struct MediaPayload: Sendable {
    let file: MediaFile
    let original: Data?
    let png: Data?
    let includeFile: Bool
    var forcedGIF = false
    var outputKind: MediaKind { forcedGIF ? .gif : file.kind }

    private static func gifData(_ file: MediaFile) throws -> Data {
        if file.kind == .gif { return try Data(contentsOf: file.url, options: .mappedIfSafe) }
        let image = try MediaReader.thumbnail(MediaReader.open(file.url), pixels: 1600)
        try Task.checkCancellation()
        let data = NSMutableData()
        // Two identical frames for clients that only treat multi-frame GIFs as stickers.
        guard let output = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil)
        else { throw MediaError.unavailable }
        CGImageDestinationSetProperties(output, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        let options = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5]] as CFDictionary
        for _ in 0..<2 {
            try Task.checkCancellation()
            CGImageDestinationAddImage(output, image, options)
        }
        guard CGImageDestinationFinalize(output), data.length > 0 else { throw MediaError.damaged }
        guard data.length <= MediaReader.byteLimit else { throw MediaError.tooBig }
        return data as Data
    }

    // Different representations of ONE pasteboard item. Never retry a paste keystroke.
    static func prepare(_ file: MediaFile, mode: SendMode, forceGIF: Bool = false) async throws -> MediaPayload {
        try Task.checkCancellation()
        return try autoreleasepool {
            try file.checkFile()
            if forceGIF {
                return MediaPayload(file: file, original: try gifData(file), png: nil, includeFile: false, forcedGIF: true)
            }
            if mode == .file {
                return MediaPayload(file: file, original: nil, png: nil, includeFile: true)
            }
            let original = mode == .automatic ? try? Data(contentsOf: file.url, options: .mappedIfSafe) : nil
            var png: Data?
            if file.kind != .png || original == nil {
                do {
                    let source = try MediaReader.open(file.url)
                    let image = try MediaReader.thumbnail(source, pixels: 1600)
                    png = try MediaReader.png(image)
                } catch {
                    if mode == .still { throw error }
                }
            }
            return MediaPayload(file: file, original: original, png: png, includeFile: mode == .automatic)
        }
    }
}
