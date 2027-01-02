import SwiftUI

struct MediaTile: View {
    let file: MediaFile
    let playback: GIFPlayback
    var showsBackdrop = true
    var verticalPadding: CGFloat = 3
    @State private var still: CGImage?
    @State private var failed = false

    var body: some View {
        let playing = playback.activeID == file.id
        ZStack(alignment: .bottomTrailing) {
            if showsBackdrop {
                RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.04))
            } else {
                Color.clear
            }
            if let image = playing ? playback.frame ?? still : still {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(.rect(cornerRadius: 9))
            } else if failed {
                Image(systemName: "exclamationmark.triangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .help("无法读取原图，请重新导入")
            }
            if file.animated && !playing {
                Text("GIF").font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .foregroundStyle(.white).background(.black.opacity(0.65), in: .capsule)
                    .padding(3)
            }
        }
        .padding(.vertical, verticalPadding)
        .task(id: file) {
            failed = false
            do {
                let image = try await ThumbnailCache.shared.image(for: file)
                try Task.checkCancellation()
                still = image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onDisappear {
            playback.stop(ifPlaying: file.id)
            still = nil
        }
    }
}
