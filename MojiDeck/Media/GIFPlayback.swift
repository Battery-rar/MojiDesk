import Foundation
import ImageIO
import Observation

actor GIFDecoder {
    struct Frame: Sendable {
        let image: CGImage
        let delay: Duration
    }

    private var source: CGImageSource?
    private var index = 0
    private let file: MediaFile

    init(file: MediaFile) { self.file = file }

    func next() throws -> Frame {
        try Task.checkCancellation()
        return try autoreleasepool {
            if source == nil {
                try file.checkFile()
                source = try MediaReader.open(file.url)
            }
            guard let source, file.animated, CGImageSourceGetCount(source) == file.frames else {
                throw MediaError.changed
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
            let image = try MediaReader.thumbnail(source, index: index, pixels: 160)
            index = (index + 1) % file.frames
            return Frame(image: image, delay: .seconds(delay.isFinite && delay > 0 ? max(0.04, delay) : 0.1))
        }
    }
}

@Observable @MainActor
final class GIFPlayback {
    private(set) var activeID: String?
    private(set) var frame: CGImage?
    @ObservationIgnored private var task: Task<Void, Never>?

    func play(_ file: MediaFile) {
        if activeID == file.id { return }
        stop()
        guard file.animated else { return }
        activeID = file.id
        task = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(100))
                let decoder = GIFDecoder(file: file)
                while !Task.isCancelled, self != nil {
                    let start = ContinuousClock.now
                    let next = try await decoder.next()
                    try Task.checkCancellation()
                    self?.frame = next.image
                    try await Task.sleep(until: start + next.delay, clock: .continuous)
                }
            } catch {
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    func stop(ifPlaying id: String? = nil) {
        guard id == nil || activeID == id else { return }
        task?.cancel()
        task = nil
        frame = nil
        activeID = nil
    }
}
