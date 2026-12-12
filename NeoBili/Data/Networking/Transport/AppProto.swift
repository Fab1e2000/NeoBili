import Foundation
import Compression

/// Bounded Protobuf and unary gRPC framing shared by requests, responses and behavior logs.
struct AppProto {
    enum Value { case integer(UInt64), bytes(Data) }
    enum Failure: Error { case malformed, oversized }
    private static let crc32Table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c >> 1) ^ ((c & 1) == 0 ? 0 : 0xedb88320) }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            var crc: UInt32 = 0xffffffff
            let table = crc32Table
            for i in 0..<raw.count {
                crc = (crc >> 8) ^ table[Int((crc ^ UInt32(base[i])) & 0xff)]
            }
            return ~crc
        }
    }

    let fields: [Int: [Value]]
    init(_ data: Data) throws {
        guard data.count <= 16 * 1024 * 1024 else { throw Failure.oversized }
        fields = try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            func varint() throws -> UInt64 {
                var value: UInt64 = 0
                for shift in stride(from: 0, through: 63, by: 7) {
                    guard index < bytes.count else { throw Failure.malformed }
                    let byte = bytes[index]; index += 1
                    if shift == 63 && byte > 1 { throw Failure.malformed }
                    value |= UInt64(byte & 127) << shift
                    if byte < 128 { return value }
                }
                throw Failure.malformed
            }
            var result: [Int: [Value]] = [:]
            var count = 0
            while index < bytes.count {
                count += 1
                guard count <= 100_000 else { throw Failure.oversized }
                let tag = try varint(), number = tag >> 3
                guard number > 0, number <= UInt64(Int.max) else { throw Failure.malformed }
                let field = Int(number)
                switch tag & 7 {
                case 0: result[field, default: []].append(.integer(try varint()))
                case 2:
                    let length = try varint()
                    guard length <= UInt64(bytes.count - index) else { throw Failure.malformed }
                    let end = index + Int(length)
                    let slice = bytes.baseAddress.map { Data(bytes: $0.advanced(by: index), count: end - index) } ?? Data()
                    result[field, default: []].append(.bytes(slice))
                    index = end
                case 1, 5:
                    let length = tag & 7 == 1 ? 8 : 4
                    guard bytes.count - index >= length else { throw Failure.malformed }
                    index += length
                default: throw Failure.malformed
                }
            }
            return result
        }
    }
    func number(_ field: Int) -> Int {
        guard case .integer(let value) = fields[field]?.first, value <= UInt64(Int.max) else { return 0 }
        return Int(value)
    }
    func data(_ field: Int) -> Data? {
        guard case .bytes(let data) = fields[field]?.first else { return nil }; return data
    }
    func text(_ field: Int) -> String? { data(field).flatMap { String(data: $0, encoding: .utf8) } }
    func messages(_ field: Int) -> [AppProto] {
        (fields[field] ?? []).compactMap { if case .bytes(let data) = $0 { return try? Self(data) }; return nil }
    }
    static func varint(_ value: UInt64) -> Data {
        var value = value, data = Data()
        repeat { let byte = UInt8(value & 127); value >>= 7; data.append(byte | (value == 0 ? 0 : 128)) } while value > 0
        return data
    }
    static func integer(_ field: Int, _ value: Int) -> Data {
        guard value > 0 else { return Data() }
        return varint(UInt64(field << 3)) + varint(UInt64(value))
    }
    static func bytes(_ field: Int, _ data: Data) -> Data { varint(UInt64(field << 3 | 2)) + varint(UInt64(data.count)) + data }
    static func string(_ field: Int, _ value: String?) -> Data {
        guard let value, !value.isEmpty else { return Data() }; return bytes(field, Data(value.utf8))
    }
    static func frame(_ payload: Data) -> Data {
        let length = UInt32(payload.count)
        return Data([0, UInt8(length >> 24), UInt8((length >> 16) & 255), UInt8((length >> 8) & 255), UInt8(length & 255)]) + payload
    }
    static func unframe(_ data: Data) throws -> Data {
        guard data.count >= 5 else { throw Failure.malformed }
        let (compressed, length) = data.withUnsafeBytes { raw -> (UInt8, Int) in
            let b = raw.bindMemory(to: UInt8.self)
            let len = (Int(b[1]) << 24) | (Int(b[2]) << 16) | (Int(b[3]) << 8) | Int(b[4])
            return (b[0], len)
        }
        guard length == data.count - 5, length <= 16 * 1024 * 1024 else { throw Failure.malformed }
        let payload = data.subdata(in: 5..<data.count)
        if compressed == 0 { return payload }
        guard compressed == 1 else { throw Failure.malformed }
        return try gunzip(payload)
    }
    static func gunzip(_ data: Data) throws -> Data {
        guard data.count >= 18 else { throw Failure.malformed }
        return try data.withUnsafeBytes { raw in
            let input = raw.bindMemory(to: UInt8.self)
            guard input[0] == 31, input[1] == 139, input[2] == 8 else { throw Failure.malformed }
            let flags = input[3]; var start = 10
            guard flags & 224 == 0 else { throw Failure.malformed }
            if flags & 4 != 0 {
                guard start + 2 <= input.count - 8 else { throw Failure.malformed }
                let extra = Int(input[start]) | Int(input[start + 1]) << 8; start += 2 + extra
            }
            for flag in [UInt8(8), UInt8(16)] where flags & flag != 0 {
                while start < input.count - 8 && input[start] != 0 { start += 1 }; start += 1
            }
            if flags & 2 != 0 { start += 2 }
            guard start < input.count - 8, let base = input.baseAddress else { throw Failure.malformed }
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 16_384)
            defer { buffer.deallocate() }
            var stream = compression_stream(dst_ptr: buffer, dst_size: 0,
                src_ptr: base.advanced(by: start), src_size: 0, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) != COMPRESSION_STATUS_ERROR else { throw Failure.malformed }
            defer { compression_stream_destroy(&stream) }
            stream.src_ptr = base.advanced(by: start)
            stream.src_size = (input.count - 8) - start
            var output = Data()
            while true {
                stream.dst_ptr = buffer; stream.dst_size = 16_384
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                guard status != COMPRESSION_STATUS_ERROR else { throw Failure.malformed }
                let count = 16_384 - stream.dst_size
                guard output.count + count <= 16 * 1024 * 1024 else { throw Failure.oversized }
                output.append(buffer, count: count)
                if status == COMPRESSION_STATUS_END {
                    let trailer = input.count - 8
                    func littleEndian(_ offset: Int) -> UInt32 {
                        UInt32(input[offset]) | (UInt32(input[offset + 1]) << 8)
                            | (UInt32(input[offset + 2]) << 16) | (UInt32(input[offset + 3]) << 24)
                    }
                    guard stream.src_size == 0, UInt32(output.count) == littleEndian(trailer + 4),
                          crc32(output) == littleEndian(trailer) else { throw Failure.malformed }
                    return output
                }
                guard count > 0 else { throw Failure.malformed }
            }
        }
    }
}

