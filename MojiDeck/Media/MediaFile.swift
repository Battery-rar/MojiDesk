import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaKind: String, Sendable, CaseIterable {
    case gif, png, jpeg

    // ImageIO may successfully decode even a truncated JPEG.
    var trailer: [UInt8] {
        switch self {
        case .jpeg: [0xff, 0xd9]
        case .gif: [0x3b]
        case .png: [0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]
        }
    }

    var type: UTType {
        switch self {
        case .gif: .gif
        case .png: .png
        case .jpeg: .jpeg
        }
    }
}

struct MediaFile: Equatable, Sendable {
    let id: String
    let url: URL
    let kind: MediaKind
    let hash: String
    let bytes: Int
    let frames: Int
    var animated: Bool { kind == .gif && frames > 1 }

    func checkFile() throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular, attributes[.size] as? Int == bytes,
              (1...MediaReader.byteLimit).contains(bytes) else { throw MediaError.changed }
    }
}

enum MediaError: LocalizedError {
    case unsupported, tooBig, tooManyFrames, damaged, changed, unavailable

    var errorDescription: String? {
        switch self {
        case .unsupported: "仅支持 GIF、PNG 或 JPEG 图片"
        case .tooBig: "文件超过 50 MiB 或图像尺寸过大"
        case .tooManyFrames: "动图帧数或总像素超出安全范围"
        case .damaged: "图片损坏或数据不完整"
        case .changed: "原图已丢失或变化，请重新导入"
        case .unavailable: "无法创建图库文件，请检查磁盘空间与权限"
        }
    }
}

enum MediaReader {
    static let byteLimit = 50 * 1024 * 1024

    static func open(_ url: URL) throws -> CGImageSource {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else {
            throw MediaError.damaged
        }
        return source
    }

    static func thumbnail(_ source: CGImageSource, index: Int = 0, pixels: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        defer { CGImageSourceRemoveCacheAtIndex(source, index) }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else {
            throw MediaError.damaged
        }
        return image
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw MediaError.unavailable }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw MediaError.unavailable }
        return data as Data
    }
}

// Keep the serial validation workload off the SQLite actor, including checks of long animations.
actor MediaStager {
    private var swept = false

    private func removeAbandonedCopies(in directory: URL) {
        let manager = FileManager.default
        guard let files = manager.enumerator(at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                                             options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else { return }
        let cutoff = Date().addingTimeInterval(-86_400)
        for case let url as URL in files where url.pathExtension == "partial" {
            guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date < cutoff else { continue }
            try? manager.removeItem(at: url)
        }
    }

    func prepare(_ input: URL, in directory: URL) throws -> StagedMedia {
        try autoreleasepool {
            try Task.checkCancellation()
            if !swept {
                removeAbandonedCopies(in: directory)
                swept = true
            }
            let scoped = input.startAccessingSecurityScopedResource()
            defer { if scoped { input.stopAccessingSecurityScopedResource() } }
            return try StagedMedia.prepare(input, in: directory)
        }
    }
}

struct StagedMedia: Sendable {
    let file: URL
    let name: String
    let hash: String
    let bytes: Int
    let kind: MediaKind
    let width: Int
    let height: Int
    let frames: Int

    // Hash the exact bytes written, even if the source changes during the copy.
    static func prepare(_ input: URL, in directory: URL) throws -> StagedMedia {
        guard input.isFileURL else { throw MediaError.unsupported }
        let values = try input.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw MediaError.unsupported }
        guard let length = values.fileSize, length > 0 else { throw MediaError.damaged }
        guard length <= MediaReader.byteLimit else { throw MediaError.tooBig }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(UUID().uuidString + ".partial")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw MediaError.unavailable
        }
        do {
            let reader = try FileHandle(forReadingFrom: input)
            defer { try? reader.close() }
            let writer = try FileHandle(forWritingTo: file)
            defer { try? writer.close() }
            var hash = SHA256()
            var count = 0
            var tail = Data()
            while let chunk = try autoreleasepool(invoking: { try reader.read(upToCount: 256 * 1024) }),
                  !chunk.isEmpty {
                try Task.checkCancellation()
                count += chunk.count
                guard count <= MediaReader.byteLimit else { throw MediaError.tooBig }
                tail = Data((tail + chunk.suffix(12)).suffix(12))
                hash.update(data: chunk)
                try writer.write(contentsOf: chunk)
            }
            guard count == length else { throw MediaError.changed }
            try writer.synchronize()
            let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
            let source = try MediaReader.open(file)
            guard let type = CGImageSourceGetType(source),
                  let kind = MediaKind.allCases.first(where: { $0.type.identifier == type as String })
            else { throw MediaError.unsupported }
            guard tail.suffix(kind.trailer.count).elementsEqual(kind.trailer) else { throw MediaError.damaged }
            let frames = CGImageSourceGetCount(source)
            guard frames > 0, CGImageSourceGetStatus(source) == .statusComplete else {
                throw MediaError.damaged
            }
            guard frames <= 400, frames == 1 || kind == .gif else { throw MediaError.tooManyFrames }
            let global = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
            var width = global?[kCGImagePropertyPixelWidth] as? Int ?? 0
            var height = global?[kCGImagePropertyPixelHeight] as? Int ?? 0
            var budget = 120_000_000
            for index in 0..<frames {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
                            as? [CFString: Any],
                          let w = properties[kCGImagePropertyPixelWidth] as? Int,
                          let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
                    else { throw MediaError.damaged }
                    let limit = kind == .gif ? 4_000_000 : 40_000_000
                    width = max(width, w)
                    height = max(height, h)
                    guard width <= 16_384, height <= 16_384, width <= limit / height else {
                        throw MediaError.tooBig
                    }
                    budget -= width * height
                    guard budget >= 0 else { throw MediaError.tooManyFrames }
                    _ = try MediaReader.thumbnail(source, index: index, pixels: 128)
                }
            }
            return StagedMedia(file: file, name: input.lastPathComponent, hash: digest,
                               bytes: length, kind: kind, width: width, height: height, frames: frames)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }
}
