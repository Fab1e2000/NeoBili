import Foundation
import CoreGraphics

public struct VideoPreviewID: Hashable, Sendable {
    public let bvid: String
    public let cid: Int

    public init(
        bvid: String,
        cid: Int
    ) {
        self.bvid = bvid
        self.cid = cid
    }
}

/// Bilibili's storyboard tiles; the first two index entries precede tile zero.
/// Matches PiliPlus updatePreviewIndex, including the leading sentinel.
public struct VideoStoryboard: Decodable, Sendable {
    public let imgXLen: Int
    public let imgYLen: Int
    public let imgXSize: Double
    public let imgYSize: Double
    public let image: [String]
    public let index: [Double]
    private let orderedMarkers: [Double]

    enum CodingKeys: String, CodingKey {
        case imgXLen = "img_x_len", imgYLen = "img_y_len"
        case imgXSize = "img_x_size", imgYSize = "img_y_size"
        case image, index
    }

    init(imgXLen: Int, imgYLen: Int, imgXSize: Double, imgYSize: Double, image: [String], index: [Double]) {
        self.imgXLen = imgXLen
        self.imgYLen = imgYLen
        self.imgXSize = imgXSize
        self.imgYSize = imgYSize
        self.image = image
        self.index = index
        // Keep the decoded order available to callers. Sorted indexes can share
        // their storage, and NaN never counted as a marker in a time lookup.
        if index.first?.isNaN != true, zip(index, index.dropFirst()).allSatisfy({ $0 <= $1 }) {
            orderedMarkers = index
        } else {
            orderedMarkers = index.filter { !$0.isNaN }.sorted()
        }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(imgXLen: values.decode(Int.self, forKey: .imgXLen),
                      imgYLen: values.decode(Int.self, forKey: .imgYLen),
                      imgXSize: values.decode(Double.self, forKey: .imgXSize),
                      imgYSize: values.decode(Double.self, forKey: .imgYSize),
                      image: values.decode([String].self, forKey: .image),
                      index: values.decode([Double].self, forKey: .index))
    }

    public struct Tile: Equatable {
        public let url: URL
        public let rect: CGRect
    }

    public func tile(at seconds: Double) -> Tile? {
        guard seconds.isFinite, !index.isEmpty, imgXLen > 0, imgYLen > 0,
              imgXLen <= 100, imgYLen <= 100,
              imgXSize.isFinite, imgYSize.isFinite, imgXSize > 0, imgYSize > 0, !image.isEmpty else { return nil }
        let perImage = imgXLen * imgYLen
        var lower = 0
        var upper = orderedMarkers.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if orderedMarkers[middle] <= seconds { lower = middle + 1 }
            else { upper = middle }
        }
        let offset = min(max(0, lower - 2), image.count * perImage - 1)
        let raw = image[offset / perImage]
        guard let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw.replacingOccurrences(of: "http://", with: "https://")),
              url.scheme == "https" else { return nil }
        let local = offset % perImage
        return Tile(url: url, rect: CGRect(x: Double(local % imgXLen) * imgXSize,
                                          y: Double(local / imgXLen) * imgYSize,
                                          width: imgXSize, height: imgYSize))
    }
}
