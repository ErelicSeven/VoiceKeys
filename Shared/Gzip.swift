import Foundation
import Compression

/// 纯 Swift 的 gzip 压缩/解压（豆包语音识别二进制协议要用）。
enum Gzip {

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data {
            c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
        }
        return c ^ 0xFFFFFFFF
    }

    /// gzip 压缩：10 字节头 + raw deflate + CRC32 + ISIZE（小端）
    static func compress(_ data: Data) -> Data {
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF])
        if data.isEmpty {
            out.append(contentsOf: [0x03, 0x00])
        } else {
            let capacity = data.count + data.count / 8 + 256
            var buffer = [UInt8](repeating: 0, count: capacity)
            let written: Int = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
                guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(&buffer, capacity, src, data.count, nil, COMPRESSION_ZLIB)
            }
            if written > 0 {
                out.append(contentsOf: buffer[0..<written])
            }
        }
        var crc = crc32(data).littleEndian
        var size = UInt32(truncatingIfNeeded: data.count).littleEndian
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    /// gzip 解压。失败返回 nil。
    static func decompress(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        let n = bytes.count
        guard n > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else { return nil }
        let expected = Int(bytes[n - 4]) | (Int(bytes[n - 3]) << 8) | (Int(bytes[n - 2]) << 16) | (Int(bytes[n - 1]) << 24)
        let start = 10
        let length = n - 18
        if length <= 0 {
            return expected == 0 ? Data() : nil
        }
        var capacity = max(expected, 512)
        for _ in 0..<5 {
            var buffer = [UInt8](repeating: 0, count: capacity)
            let written = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(&buffer, capacity, base + start, length, nil, COMPRESSION_ZLIB)
            }
            if written > 0 {
                return Data(buffer[0..<written])
            }
            capacity *= 4
        }
        return nil
    }
}
