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
    var gifFileURL: URL?
    var delivery: GIFDelivery = .fileOnly
    var outputKind: MediaKind { forcedGIF ? .gif : file.kind }

    // Stable copies keep the pasteboard's file URL valid after the original is deleted or the
    // clipboard is restored. The bounded cache is pruned whenever a new GIF is written.
    static var clipboardDirectory: URL {
        URL.applicationSupportDirectory
            .appending(path: "MojiDeck", directoryHint: .isDirectory)
            .appending(path: "Clipboard", directoryHint: .isDirectory)
    }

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

    private static func cachedGIF(_ file: MediaFile, data: Data, directory: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(file.hash + "-v1.gif")
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == data.count {
            return url
        }
        try data.write(to: url, options: .atomic)
        trimClipboardCache(directory, keeping: url, manager: manager)
        return url
    }

    private static func trimClipboardCache(_ directory: URL, keeping: URL, manager: FileManager) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                            options: [.skipsHiddenFiles]) else { return }
        var entries: [(url: URL, bytes: Int, date: Date)] = []
        for url in files {
            let name = url.lastPathComponent
            guard name.hasSuffix("-v1.gif"), name.count == 71,
                  name.prefix(64).allSatisfy(\.isHexDigit),
                  let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            entries.append((url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast))
        }
        let countLimit = 60
        let byteLimit = 256 * 1024 * 1024
        var total = entries.reduce(0) { $0 + $1.bytes }
        var count = entries.count
        for entry in entries.sorted(by: { $0.date < $1.date }) where count > countLimit || total > byteLimit {
            guard entry.url != keeping, (try? manager.removeItem(at: entry.url)) != nil else { continue }
            count -= 1
            total -= entry.bytes
        }
    }

    // Different representations of ONE pasteboard item. Never retry a paste keystroke.
    static func prepare(_ file: MediaFile, mode: SendMode, forceGIF: Bool = false,
                        delivery: GIFDelivery = .fileOnly,
                        clipboardDirectory: URL = MediaPayload.clipboardDirectory) async throws -> MediaPayload {
        try Task.checkCancellation()
        return try autoreleasepool {
            try file.checkFile()
            if forceGIF {
                let data = try gifData(file)
                try Task.checkCancellation()
                let url = try cachedGIF(file, data: data, directory: clipboardDirectory)
                return MediaPayload(file: file, original: data, png: nil, includeFile: false,
                                    forcedGIF: true, gifFileURL: url, delivery: delivery)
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
