import NeoBiliDomain
import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 准备分享请求时才后台生成 256px 缩略图，避免每次左右翻页都额外解码一次。
struct ImageShareRequest: Identifiable {
    let id = UUID()
    let file: URL
    let preview: UIImage?

    static func prepare(for file: URL) async -> ImageShareRequest {
        let preview: UIImage?
        if let frames = try? await ViewerImageFrames(file: file),
           let image = try? await frames.thumbnail() {
            preview = UIImage(cgImage: image)
        } else {
            preview = nil
        }
        return ImageShareRequest(file: file, preview: preview)
    }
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
