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

    // Different representations of ONE pasteboard item. Never retry a paste keystroke.
    static func prepare(_ file: MediaFile, mode: SendMode) async throws -> MediaPayload {
        try Task.checkCancellation()
        return try autoreleasepool {
            try file.checkFile()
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
