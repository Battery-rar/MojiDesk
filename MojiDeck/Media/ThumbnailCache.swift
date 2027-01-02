import Foundation
import ImageIO

actor ThumbnailCache {
    static let shared = ThumbnailCache(directory: URL.cachesDirectory.appending(path: "MojiDeck/Thumbs-v1"))
    private let directory: URL
    private let memory = NSCache<NSString, CGImage>()
    private var writes = 0
    private let diskBudget: Int

    init(directory: URL, diskBudget: Int = 128 * 1024 * 1024) {
        self.directory = directory
        self.diskBudget = diskBudget
        memory.totalCostLimit = 12 * 1024 * 1024
        memory.countLimit = 240
    }

    func image(for file: MediaFile) throws -> CGImage {
        try Task.checkCancellation()
        try file.checkFile()
        let key = file.hash + "-160"
        guard file.hash.count == 64, file.hash.allSatisfy(\.isHexDigit) else { throw MediaError.changed }
        if let hit = memory.object(forKey: key as NSString) { return hit }
        return try autoreleasepool {
            let url = directory.appendingPathComponent(key + ".png")
            let image: CGImage
            if FileManager.default.fileExists(atPath: url.path),
               let cached = try? MediaReader.thumbnail(MediaReader.open(url), pixels: 160) {
                image = cached
            } else {
                image = try MediaReader.thumbnail(MediaReader.open(file.url), pixels: 160)
                try Task.checkCancellation()
                // A full or unavailable cache volume must not prevent display.
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try MediaReader.png(image).write(to: url, options: .atomic)
                    if writes % 128 == 0 { trimDisk() }
                    writes += 1
                } catch { /* The decoded image remains usable in memory. */ }
            }
            memory.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
            return image
        }
    }

    func evict(_ hashes: Set<String>) {
        let canUnlink = (try? FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType) == .typeDirectory
        for hash in hashes where hash.count == 64 && hash.allSatisfy(\.isHexDigit) {
            let key = hash + "-160"
            memory.removeObject(forKey: key as NSString)
            if canUnlink { _ = unlink(directory.appendingPathComponent(key + ".png").path) }
        }
    }

    func clearMemory() { memory.removeAllObjects() }

    private func ownedFiles() throws -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw MediaError.unavailable }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                          options: .skipsHiddenFiles).filter { url in
            let name = url.lastPathComponent
            return name.count == 72 && name.hasSuffix("-160.png") && name.prefix(64).allSatisfy(\.isHexDigit)
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    func diskBytes() throws -> Int {
        try ownedFiles().reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clear() throws {
        clearMemory()
        for file in try ownedFiles() { try FileManager.default.removeItem(at: file) }
        writes = 0
    }

    private func trimDisk() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? ownedFiles() else { return }
        var total = 0
        var entries: [(URL, Int, Date)] = []
        for url in files where url.pathExtension == "png" {
            guard let values = try? url.resourceValues(forKeys: keys), let bytes = values.fileSize else { continue }
            total += bytes
            entries.append((url, bytes, values.contentModificationDate ?? .distantPast))
        }
        guard total > diskBudget else { return }
        for (url, bytes, _) in entries.sorted(by: { $0.2 < $1.2 }) {
            if total <= diskBudget { break }
            do {
                try FileManager.default.removeItem(at: url)
                total -= bytes
            } catch { continue }
        }
    }
}
