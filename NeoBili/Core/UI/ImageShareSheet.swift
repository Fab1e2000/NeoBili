import NeoBiliDomain
import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 点击分享时才后台生成 256px 小图，避免每次左右翻页都额外解码一次。
struct ImageShareButton: View {
    let file: URL
    var onPresentationChanged: (Bool) -> Void = { _ in }
    @State private var request: ImageShareRequest?
    @State private var preparingTask: Task<Void, Never>?

    var body: some View {
        Button {
            preparingTask?.cancel()
            let targetFile = file
            preparingTask = Task {
                let preview: UIImage?
                if let frames = try? await ViewerImageFrames(file: targetFile),
                   let image = try? await frames.thumbnail() {
                    preview = UIImage(cgImage: image)
                } else {
                    preview = nil
                }
                guard !Task.isCancelled else { return }
                request = ImageShareRequest(file: targetFile, preview: preview)
                onPresentationChanged(true)
            }
        } label: {
            Label("分享图片", systemImage: "square.and.arrow.up")
        }
        .accessibilityIdentifier("imageViewer.share")
        .sheet(item: $request, onDismiss: { onPresentationChanged(false) }) { request in
            ImageShareSheet(source: ImageShareSource(file: request.file, preview: request.preview))
        }
        .onChange(of: file) { preparingTask?.cancel() }
        .onDisappear { preparingTask?.cancel() }
    }
}

private struct ImageShareRequest: Identifiable {
    let id = UUID()
    let file: URL
    let preview: UIImage?
}

struct ImageShareSheet: UIViewControllerRepresentable {
    let source: ImageShareSource
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [source], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 主线程回调中不读文件、不解码图片；分享接收方取到完整文件，动图也保留原格式。
final class ImageShareSource: NSObject, UIActivityItemSource {
    let file: URL
    private let metadata: LPLinkMetadata
    init(file: URL, preview: UIImage?) {
        self.file = file
        metadata = LPLinkMetadata()
        metadata.title = String(localized: "图片")
        if let preview { metadata.imageProvider = NSItemProvider(object: preview) }
        super.init()
    }
    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { file }
    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { file }
    func activityViewController(_ controller: UIActivityViewController, dataTypeIdentifierForActivityType type: UIActivity.ActivityType?) -> String {
        UTType(filenameExtension: file.pathExtension)?.identifier ?? UTType.image.identifier
    }
    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? { metadata }
}
