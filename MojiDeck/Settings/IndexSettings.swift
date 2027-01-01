import SwiftUI

struct IndexSettings: View {
    let indexing: IndexController
    @State private var rebuilding = false

    private var title: String {
        if indexing.error != nil { return "索引已中断" }
        if indexing.progress.paused { return indexing.running ? "正在完成当前步骤…" : "索引已暂停" }
        if indexing.progress.total == 0 { return "等待导入图片" }
        if indexing.progress.pending == 0 { return indexing.progress.failed == 0 ? "索引已完成" : "部分图片需要重试" }
        return "正在建立索引"
    }

    var body: some View {
        let state = indexing.progress
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(title, systemImage: "text.viewfinder").font(.headline)
                    Spacer()
                    Text("已完成 \(state.complete) / \(state.total)").monospacedDigit()
                }
                ProgressView(value: Double(state.total - state.pending), total: Double(max(1, state.total)))
                HStack {
                    Text("文字识别 \(state.recognized)   ·   图像向量 \(state.embedded)")
                    Spacer()
                    Text("待处理 \(state.pending)   ·   失败 \(state.failed)")
                }.foregroundStyle(.secondary).font(.callout)
            }.padding(.vertical, 4)
            HStack {
                Button(state.paused ? "继续索引" : "暂停索引",
                       systemImage: state.paused ? "play.fill" : "pause.fill") {
                    Task { await indexing.setPaused(!state.paused) }
                }
                if state.failed > 0 || indexing.error != nil {
                    Button("重试") { Task { await indexing.retry() } }
                }
                Spacer()
                Button("重建索引…") { rebuilding = true }.disabled(state.total == 0)
            }.disabled(indexing.busy)
            if let message = indexing.error ?? state.example {
                Text(message).foregroundStyle(.orange).font(.callout).textSelection(.enabled)
            }
        } footer: {
            Text("Vision 识别图片文字，Chinese-CLIP 理解画面内容。所有处理均在本机完成。暂停或退出后保留进度，已完成的部分仍可搜索。")
        }
        .alert("重新识别图库中的所有图片？", isPresented: $rebuilding) {
            Button("取消", role: .cancel) {}
            Button("重建", role: .destructive) { Task { await indexing.rebuild() } }
        } message: {
            Text("清除旧的文字和向量索引，保留原图、标签、角色和使用记录。暂停期间不会开始处理。")
        }
    }
}
