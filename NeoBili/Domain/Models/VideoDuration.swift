import Foundation

public enum VideoDuration {
    /// 接口的时长文本使用 M:SS 或 H:MM:SS；无法解析时交给详情补查。
    public static func seconds(from text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0
        for (index, part) in parts.enumerated() {
            guard let value = Int(part), value >= 0,
                  index == 0 || value < 60,
                  total <= (Int.max - value) / 60 else { return nil }
            total = total * 60 + value
        }
        return total > 0 ? total : nil
    }

    /// 格式化秒数为 M:SS（<1小时）或 H:MM:SS（>=1小时）。
    public static func formatted(seconds: Int, emptyWhenNonPositive: Bool = false) -> String {
        if emptyWhenNonPositive, seconds <= 0 { return "" }
        let clamped = max(0, seconds)
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

public enum VideoIdentifier {
    private static let alphabet = Array("FcwAPNKTMug3GV5Lj7EJnHpWsx4tb8haYeviqBz6rkCy12mUSDQX9RdoZf")
    private static let xorMask: Int = 23_442_827_791_579
    private static let maxAid: Int = 1 << 51
    private static let alphabetIndex: [Character: Int] = {
        Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($0.element, $0.offset) })
    }()

    public static func bvid(aid: Int) -> String? {
        guard aid > 0, aid < maxAid else { return nil }
        var result = Array("BV1000000000")
        var value = (maxAid | aid) ^ xorMask
        var index = result.count - 1
        while value > 0, index >= 3 {
            result[index] = alphabet[value % 58]
            value /= 58
            index -= 1
        }
        result.swapAt(3, 9)
        result.swapAt(4, 7)
        return String(result)
    }

    public static func aid(bvid: String) -> Int? {
        var chars = Array(bvid.trimmingCharacters(in: .whitespacesAndNewlines))
        guard chars.count == 12, chars[0] == "B", chars[1] == "V", chars[2] == "1" else { return nil }
        chars.swapAt(4, 7)
        chars.swapAt(3, 9)
        var value = 0
        for char in chars[3...] {
            guard let digit = alphabetIndex[char],
                  value <= (Int.max - digit) / 58 else { return nil }
            value = value * 58 + digit
        }
        let decoded = (value ^ xorMask) & (maxAid - 1)
        return decoded > 0 ? decoded : nil
    }

    /// 64-bit FNV-1a 确定性负数 ID，用于既无 aid 又非标准 BV1 号的异常条目，永不依赖跨进程随机的 `hashValue`。
    public static func deterministicFallbackID(for key: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let magnitude = Int(hash & 0x3FFF_FFFF_FFFF_FFFF)
        return -(magnitude + 1)
    }
}
