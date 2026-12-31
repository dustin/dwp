#if canImport(Compression)
import Compression
#endif
import XCTest
@testable import DwpFeed

final class MotionLogTests: XCTestCase {
    func testRow() {
        let r = MotionLog.row(t: 1_767_225_600.1234, [0.01234, -0.5, 0, -0.00001, 1, -1.23456, 2, 3, 4])
        XCTAssertEqual(r, "1767225600123,0.0123,-0.5000,0.0000,0.0000,1.0000,-1.2346,2.0000,3.0000,4.0000\n")
    }

    func testCrc32() {
        XCTAssertEqual(MotionLog.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }

    // Linux (CI's DwpFeed job) has no Compression: only the rows and CRC there.
    #if canImport(Compression)
    /// A member is a gzip header, raw deflate of the rows, then CRC and size.
    func testGzipMember() throws {
        let text = MotionLog.header + String(repeating: MotionLog.row(t: 1, [1, 2, 3, 4, 5, 6, 7, 8, 9]), count: 500)
        let data = Data(text.utf8)
        let g = try XCTUnwrap(MotionLog.gzipMember(data))
        XCTAssertEqual(Array(g.prefix(4)), [0x1F, 0x8B, 0x08, 0x00])
        XCTAssertEqual(g.suffix(8), MotionLog.le32(MotionLog.crc32(data)) + MotionLog.le32(UInt32(data.count)))
        let body = Data(g.dropFirst(10).dropLast(8))
        var out = Data(count: data.count + 16)
        let n = out.withUnsafeMutableBytes { dst in
            body.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, data.count + 16,
                                          src.bindMemory(to: UInt8.self).baseAddress!, body.count, nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(out.prefix(n), data)
    }

    /// The header goes in once; a reopened file carries on.
    func testFileAppends() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).motion.csv.gz")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = try MotionFile(url: url)
        try a.append(MotionLog.row(t: 1, Array(repeating: 0, count: 9)))
        a.close()
        let first = try Data(contentsOf: url).count
        let b = try MotionFile(url: url)
        try b.append(MotionLog.row(t: 2, Array(repeating: 0, count: 9)))
        b.close()
        XCTAssertEqual(b.bytes, try Data(contentsOf: url).count)
        let headerMember = try XCTUnwrap(MotionLog.gzipMember(Data(MotionLog.header.utf8)))
        let rowMember = try XCTUnwrap(MotionLog.gzipMember(Data(MotionLog.row(t: 2, Array(repeating: 0, count: 9)).utf8)))
        XCTAssertEqual(first + rowMember.count, b.bytes)
        XCTAssertEqual(try Data(contentsOf: url).prefix(headerMember.count), headerMember)
    }
    #endif
}
