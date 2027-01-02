import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ClipboardImages {
    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .init(UTType.gif.identifier), .png, .init(UTType.jpeg.identifier), .tiff
    ]

    // Only invoked by an explicit paste. Do not read or replace the pasteboard on activation.
    @MainActor static func read(_ board: NSPasteboard) throws -> [ImportSource] {
        let change = board.changeCount
        var sources = [ImportSource]()
        var remaining = MediaReader.byteLimit
        for item in board.pasteboardItems ?? [] {
            if let path = item.string(forType: .fileURL), let url = URL(string: path),
               url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" {
                sources.append(.file(url))
                continue
            }
            // Use one representation per item and prefer original GIF bytes over a rendered preview.
            guard let type = item.availableType(from: imageTypes),
                  let data = item.data(forType: type), !data.isEmpty else { continue }
            guard data.count <= remaining else { throw MediaError.tooBig }
            remaining -= data.count
            sources.append(.bytes(data))
        }
        guard change == board.changeCount else { throw CocoaError(.fileReadUnknown) }
        return sources
    }
}

enum ImportSource: Sendable {
    case file(URL)
    case bytes(Data)

    var name: String {
        switch self {
        case .file(let url): url.lastPathComponent
        case .bytes: "剪贴板图片"
        }
    }

    func save(in store: LibraryStore, groupID: String?) async throws -> LibraryStore.ImportResult {
        switch self {
        case .file(let url):
            return try await store.importFile(url, groupID: groupID)
        case .bytes(let data):
            try Task.checkCancellation()
            let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = try autoreleasepool { try Self.materialize(data, in: folder) }
            return try await store.importFile(url, groupID: groupID)
        }
    }

    private static func materialize(_ data: Data, in folder: URL) throws -> URL {
        guard data.count <= MediaReader.byteLimit else { throw MediaError.tooBig }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String? else { throw MediaError.damaged }
        let output: Data
        let ext: String
        if type == UTType.tiff.identifier {
            guard CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, max(w, h) <= 16384, w <= 40_000_000 / h else { throw MediaError.tooBig }
            output = try MediaReader.png(MediaReader.thumbnail(source, pixels: max(w, h)))
            ext = "png"
        } else {
            guard let kind = MediaKind.allCases.first(where: { $0.type.identifier == type }) else {
                throw MediaError.unsupported
            }
            output = data
            ext = kind.rawValue
        }
        guard output.count <= MediaReader.byteLimit else { throw MediaError.tooBig }
        let file = folder.appendingPathComponent("剪贴板图片.\(ext)")
        try output.write(to: file, options: .withoutOverwriting)
        return file
    }
}
