import Foundation
#if canImport(Compression)
import Compression
#endif

/// Raw watch motion during a run, a test capture for working out paddle
/// strokes, pumping, on-foil and crashes later (dwp #235, #236).
///
/// The file is a gzipped CSV, written as one gzip member per batch so a
/// crash loses only the batch in memory; gzip readers (and DuckDB's
/// read_csv) read the members as one file. Columns:
///
/// - `t_ms`: epoch milliseconds
/// - `ax, ay, az`: user acceleration in g (gravity taken out)
/// - `gx, gy, gz`: gravity in g, i.e. which way the watch faces
/// - `rx, ry, rz`: rotation rate in rad/s
///
/// all in the watch's own axes, as Core Motion's device motion gives them.
public enum MotionLog {
    public static let header = "t_ms,ax,ay,az,gx,gy,gz,rx,ry,rz\n"
    public static let columns = 9

    /// One CSV line: `t` in epoch seconds and the nine values, 4 decimals.
    public static func row(t: Double, _ v: [Double]) -> String {
        var s = String(Int64((t * 1000).rounded()))
        for x in v.prefix(columns) {
            s += ","
            s += fixed4(x)
        }
        s += "\n"
        return s
    }

    /// A number with 4 decimals, no exponent, "-0.0000" written as "0.0000".
    static func fixed4(_ x: Double) -> String {
        guard x.isFinite else { return "" }
        let n = Int64((x * 10_000).rounded())
        let neg = n < 0
        let a = neg ? -n : n
        let frac = String(a % 10_000)
        return (neg ? "-" : "") + String(a / 10_000) + "." + String(repeating: "0", count: 4 - frac.count) + frac
    }

    /// The IEEE CRC-32 gzip uses.
    public static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data {
            c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
        }
        return c ^ 0xFFFF_FFFF
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    #if canImport(Compression)
    /// `data` as one complete gzip member (RFC 1952), or nil if it can't be
    /// compressed.
    public static func gzipMember(_ data: Data) -> Data? {
        let cap = data.count + data.count / 8 + 1024
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // COMPRESSION_ZLIB is raw deflate (RFC 1951), gzip's body.
                return compression_encode_buffer(d, cap, s, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0 || data.isEmpty else { return nil }
        var g = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xFF])
        if data.isEmpty {
            g.append(contentsOf: [0x03, 0x00])  // an empty final block
        } else {
            g.append(out.prefix(n))
        }
        g.append(le32(crc32(data)))
        g.append(le32(UInt32(truncatingIfNeeded: data.count)))
        return g
    }
    #endif

    static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)])
    }
}

#if canImport(Compression)
/// A motion capture file being written: each `append` adds a gzip member.
/// A new file starts with the header line; a reopened one (the app came
/// back after a crash) carries on where it was.
public final class MotionFile: @unchecked Sendable {
    public let url: URL
    private let handle: FileHandle
    private let lock = NSLock()
    public private(set) var bytes: Int

    public init(url: URL) throws {
        self.url = url
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fresh = !fm.fileExists(atPath: url.path)
            || ((try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) == 0
        if fresh { fm.createFile(atPath: url.path, contents: nil) }
        handle = try FileHandle(forWritingTo: url)
        bytes = Int(try handle.seekToEnd())
        if fresh { try append(MotionLog.header) }
    }

    /// Rows as `MotionLog.row` writes them.
    public func append(_ rows: String) throws {
        guard !rows.isEmpty else { return }
        guard let member = MotionLog.gzipMember(Data(rows.utf8)) else { throw CocoaError(.fileWriteUnknown) }
        lock.lock()
        defer { lock.unlock() }
        try handle.write(contentsOf: member)
        bytes += member.count
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.synchronize()
        try? handle.close()
    }
}
#endif
