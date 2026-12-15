import NeoBiliDomain
import Foundation

/// 苹果原生 `AVPlayer` 优先选择 HLS（`.m3u8`，fMP4 / TS）直播流，AVC 优先保持全机型硬解兼容。
enum LiveStreamStartupPolicy {
    static func candidates(from candidates: [LiveStreamCandidate]) -> [LiveStreamCandidate] {
        var seen = Set<URL>()
        let ordered = candidates.enumerated().filter { seen.insert($0.element.url).inserted }.sorted {
            let lhs = priority($0.element), rhs = priority($1.element)
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
        guard let first = ordered.first else { return [] }
        var result = [first]
        // 首线路卡住时保留其他 HLS 备用线路，最多尝试 4 路。
        for candidate in ordered.dropFirst() where !result.contains(candidate) {
            guard result.count < 4 else { break }
            result.append(candidate)
        }
        return result
    }

    private static func priority(_ candidate: LiveStreamCandidate) -> Int {
        let protocolCost = candidate.isHLS ? 0 : 100
        let codec = candidate.codecName == "avc" ? 0 : candidate.codecName == "hevc" ? 10 : 20
        let formatCost = candidate.formatName == "fmp4" ? 0 : 1
        return protocolCost + codec + formatCost
    }
}
