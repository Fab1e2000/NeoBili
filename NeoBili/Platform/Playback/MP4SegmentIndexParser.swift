import Foundation

/// 解析 ISO BMFF (`.m4s` / fMP4) 的顶层 box 与 `sidx` 分片索引，
/// 用于将 B 站分离的 DASH 音视频流零转码封装为苹果原生 HLS v7 fMP4 播放列表，
/// 让 `AVPlayer` 直接享受硬件解码、秒级定位与 0 卡顿系统画中画。
struct MP4SegmentIndex: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        let offset: UInt64
        let size: UInt64
        let duration: Double
    }

    let initOffset: UInt64
    let initSize: UInt64
    let segments: [Segment]

    var totalDuration: Double {
        segments.reduce(0) { $0 + $1.duration }
    }

    var targetDuration: Int {
        let maxSeg = segments.map(\.duration).max() ?? 4
        return max(1, Int(ceil(maxSeg)))
    }
}

enum MP4SegmentIndexParseResult: Equatable, Sendable {
    case parsed(MP4SegmentIndex)
    /// 头部探测字节不足以完整包含 `sidx` box，需要继续拉取到 `requiredByteCount`。
    case needsMoreBytes(requiredByteCount: Int)
    /// 文件中不含 `sidx`（例如普通合并 MP4 或非标准分片）。
    case unavailable
}

enum MP4SegmentIndexParser {
    private static let maxAllowedSidxEnd: UInt64 = 4 * 1024 * 1024 // 4 MiB 安全上限

    static func parse(headerData data: Data) -> MP4SegmentIndexParseResult {
        let count = UInt64(data.count)
        var cursor: UInt64 = 0
        var moovEnd: UInt64?

        while cursor + 8 <= count {
            guard let size32 = readUInt32(data, at: cursor),
                  let type = readFourCC(data, at: cursor + 4) else {
                return .unavailable
            }
            var boxSize = UInt64(size32)
            var headerLen: UInt64 = 8
            if boxSize == 1 {
                guard cursor + 16 <= count, let size64 = readUInt64(data, at: cursor + 8) else {
                    return .needsMoreBytes(requiredByteCount: Int(min(cursor + 65_536, maxAllowedSidxEnd)))
                }
                boxSize = size64
                headerLen = 16
            } else if boxSize == 0 {
                // 延伸至文件末尾的 box（通常是 mdat），不可能再出现 sidx。
                return .unavailable
            }
            guard boxSize >= headerLen else { return .unavailable }
            let boxEnd = cursor + boxSize

            if type == "moov" {
                moovEnd = boxEnd
            } else if type == "sidx" {
                guard boxEnd <= maxAllowedSidxEnd else { return .unavailable }
                if boxEnd > count {
                    return .needsMoreBytes(requiredByteCount: Int(boxEnd))
                }
                let initEnd = moovEnd ?? cursor
                guard initEnd > 0,
                      let segments = parseSidxBody(data: data, bodyStart: cursor + headerLen, boxEnd: boxEnd) else {
                    return .unavailable
                }
                return .parsed(MP4SegmentIndex(initOffset: 0, initSize: initEnd, segments: segments))
            } else if type == "moof" || type == "mdat" {
                // 已经进入媒体数据段，不再有前置 sidx。
                return .unavailable
            }

            if boxEnd > count {
                // 某些大 moov 可能超过初次探测长度，请求读到 boxEnd 以后再找 sidx。
                let target = min(boxEnd + 65_536, maxAllowedSidxEnd)
                if boxEnd < maxAllowedSidxEnd && target > count {
                    return .needsMoreBytes(requiredByteCount: Int(target))
                }
                return .unavailable
            }
            cursor = boxEnd
        }
        return .unavailable
    }

    private static func parseSidxBody(data: Data, bodyStart: UInt64, boxEnd: UInt64) -> [MP4SegmentIndex.Segment]? {
        guard bodyStart + 12 <= boxEnd else { return nil }
        let version = data[Int(bodyStart)]
        guard let timescale = readUInt32(data, at: bodyStart + 8), timescale > 0 else { return nil }

        var pos = bodyStart + 12
        let firstOffset: UInt64
        if version == 0 {
            guard pos + 8 <= boxEnd, let off32 = readUInt32(data, at: pos + 4) else { return nil }
            firstOffset = UInt64(off32)
            pos += 8
        } else {
            guard pos + 16 <= boxEnd, let off64 = readUInt64(data, at: pos + 8) else { return nil }
            firstOffset = off64
            pos += 16
        }

        // reserved (2 bytes) + reference_count (2 bytes)
        guard pos + 4 <= boxEnd, let refCount = readUInt16(data, at: pos + 2), refCount > 0 else { return nil }
        pos += 4

        var segments: [MP4SegmentIndex.Segment] = []
        segments.reserveCapacity(Int(refCount))
        var currentOffset = boxEnd + firstOffset
        let scale = Double(timescale)

        for _ in 0..<refCount {
            guard pos + 12 <= boxEnd,
                  let entry0 = readUInt32(data, at: pos),
                  let subDuration = readUInt32(data, at: pos + 4) else {
                break
            }
            let referenceType = (entry0 >> 31) & 1
            let referencedSize = UInt64(entry0 & 0x7FFF_FFFF)
            if referenceType == 0, referencedSize > 0, subDuration > 0 {
                segments.append(.init(
                    offset: currentOffset,
                    size: referencedSize,
                    duration: Double(subDuration) / scale
                ))
            }
            currentOffset += referencedSize
            pos += 12
        }
        return segments.isEmpty ? nil : segments
    }

    /// 生成符合苹果 HLS v7 规范的 fMP4 媒体播放列表（`#EXT-X-MAP` + `#EXT-X-BYTERANGE`）。
    static func makeHLSMediaPlaylist(index: MP4SegmentIndex, mediaURI: String) -> String {
        var lines: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-TARGETDURATION:\(index.targetDuration)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-MAP:URI=\"\(mediaURI)\",BYTERANGE=\"\(index.initSize)@\(index.initOffset)\""
        ]
        lines.reserveCapacity(lines.count + index.segments.count * 3 + 1)
        for seg in index.segments {
            lines.append(String(format: "#EXTINF:%.6f,", locale: Locale(identifier: "en_US_POSIX"), seg.duration))
            lines.append("#EXT-X-BYTERANGE:\(seg.size)@\(seg.offset)")
            lines.append(mediaURI)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// 生成 HLS v7 主播放列表，将独立的视频轨与可选音轨绑定给 `AVPlayer`。
    static func makeHLSMasterPlaylist(
        hasAudio: Bool,
        bandwidth: Int = 6_000_000,
        videoPlaylistURI: String = "video.m3u8",
        audioPlaylistURI: String = "audio.m3u8"
    ) -> String {
        var lines: [String] = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-INDEPENDENT-SEGMENTS"
        ]
        if hasAudio {
            lines.append("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aud\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(audioPlaylistURI)\"")
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=\(max(bandwidth, 500_000)),AUDIO=\"aud\"")
        } else {
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=\(max(bandwidth, 500_000))")
        }
        lines.append(videoPlaylistURI)
        return lines.joined(separator: "\n") + "\n"
    }

    private static func readUInt16(_ data: Data, at offset: UInt64) -> UInt16? {
        let i = Int(offset)
        guard i + 2 <= data.count else { return nil }
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    private static func readUInt32(_ data: Data, at offset: UInt64) -> UInt32? {
        let i = Int(offset)
        guard i + 4 <= data.count else { return nil }
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readUInt64(_ data: Data, at offset: UInt64) -> UInt64? {
        guard let hi = readUInt32(data, at: offset), let lo = readUInt32(data, at: offset + 4) else { return nil }
        return (UInt64(hi) << 32) | UInt64(lo)
    }

    private static func readFourCC(_ data: Data, at offset: UInt64) -> String? {
        let i = Int(offset)
        guard i + 4 <= data.count else { return nil }
        return String(bytes: data[i..<(i + 4)], encoding: .ascii)
    }
}
