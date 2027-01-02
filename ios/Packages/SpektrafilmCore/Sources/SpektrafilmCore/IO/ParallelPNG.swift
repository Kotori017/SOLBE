#if os(macOS)
import CoreGraphics
import Foundation
import zlib

/// Writes 16-bit RGB PNG files on all cores. ImageIO compresses on one core, which takes seconds for a full-size
/// photo. The pixels are the same; only the compressed bytes differ.
enum ParallelPNG {
    /// `pixels` is RGB, 16 bits a channel in the byte order of the Mac. `template` makes an RGB PNG
    /// of the same size; its color profile and metadata are kept and its picture is replaced.
    static func encode(pixels: UnsafePointer<UInt16>, width: Int, height: Int, template: @escaping @Sendable () -> Data?) -> Data? {
        guard width > 0, height > 0 else { return nil }
        nonisolated(unsafe) var made: Data?
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) { made = template() }
        let compressed = compress(filter(pixels, width: width, height: height))
        group.wait()
        guard let parts = compressed, let template = made, var chunks = parse(template),
              let header = chunks.firstIndex(where: { $0.type == "IHDR" }), chunks[header].body.count == 13,
              let first = chunks.firstIndex(where: { $0.type == "IDAT" }),
              Array(chunks[header].body[9...]) == [2, 0, 0, 0] else { return nil }
        // 16-bit RGB, not interlaced
        chunks[header].body = bigEndian(width) + bigEndian(height) + [16, 2, 0, 0, 0]

        var out = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        out.reserveCapacity(parts.reduce(template.count) { $0 + $1.count + 12 })
        for (index, chunk) in chunks.enumerated() {
            if index == first {
                for part in parts { append("IDAT", part, to: &out) }
            } else if chunk.type != "IDAT" {
                append(chunk.type, chunk.body, to: &out)
            }
        }
        return out
    }

    private static func bigEndian(_ value: Int) -> [UInt8] {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Array($0) }
    }

    private static func parse(_ png: Data) -> [(type: String, body: [UInt8])]? {
        let bytes = [UInt8](png)
        var chunks: [(type: String, body: [UInt8])] = []
        var at = 8
        while at + 12 <= bytes.count {
            let length = bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
            guard at + 12 + length <= bytes.count else { return nil }
            chunks.append((String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self),
                           Array(bytes[(at + 8)..<(at + 8 + length)])))
            at += 12 + length
        }
        return chunks.last?.type == "IEND" ? chunks : nil
    }

    private static func append(_ type: String, _ body: [UInt8], to out: inout Data) {
        out.append(contentsOf: bigEndian(body.count))
        let name = Array(type.utf8)
        out.append(contentsOf: name)
        out.append(contentsOf: body)
        let crc = crc32(crc32(0, name, 4), body, UInt32(body.count))
        out.append(contentsOf: bigEndian(Int(crc)))
    }

    /// Each row with the filter that leaves the smallest numbers, the usual choice of PNG writers.
    private static func filter(_ pixels: UnsafePointer<UInt16>, width: Int, height: Int) -> [UInt8] {
        let stride = width * 6, step = 6
        nonisolated(unsafe) let pixels = pixels
        return [UInt8](unsafeUninitializedCapacity: (stride + 1) * height) { buffer, count in
            nonisolated(unsafe) let out = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: height) { y in
                // This row and the one above, each with one empty pixel in front.
                var rows = [[UInt8]](repeating: [UInt8](repeating: 0, count: stride + step), count: 2)
                for (i, line) in [y, y - 1].enumerated() where line >= 0 {
                    let source = pixels + line * width * 3
                    rows[i].withUnsafeMutableBytes { raw in
                        let target = (raw.baseAddress! + step).assumingMemoryBound(to: UInt16.self)
                        for x in 0..<(width * 3) { target[x] = source[x].bigEndian }
                    }
                }
                var tries = [[UInt8]](repeating: [UInt8](repeating: 0, count: stride), count: 4)
                var best = 0, bestSum = Int.max
                rows[0].withUnsafeBufferPointer { now in
                    rows[1].withUnsafeBufferPointer { above in
                        for kind in 0..<4 {
                            var sum = 0
                            tries[kind].withUnsafeMutableBufferPointer { row in
                                for x in 0..<stride {
                                    let a = Int32(now[x]), b = Int32(above[x + step]), c = Int32(above[x])
                                    let guess: Int32
                                    switch kind {
                                    case 0: guess = a
                                    case 1: guess = b
                                    case 2: guess = (a + b) >> 1
                                    default:
                                        let pa = abs(b - c), pb = abs(a - c), pc = abs(a + b - 2 * c)
                                        guess = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
                                    }
                                    let value = UInt8(truncatingIfNeeded: Int32(now[x + step]) - guess)
                                    row[x] = value
                                    sum += Int(Int8(bitPattern: value).magnitude)
                                }
                            }
                            if sum < bestSum { bestSum = sum; best = kind }
                        }
                    }
                }
                let target = out + y * (stride + 1)
                target[0] = UInt8(best + 1)
                tries[best].withUnsafeBufferPointer { (target + 1).update(from: $0.baseAddress!, count: stride) }
            }
            count = (stride + 1) * height
        }
    }

    /// One zlib stream, made of parts that were compressed at the same time.
    private static func compress(_ input: [UInt8], level: Int32 = 5) -> [[UInt8]]? {
        let size = 1 << 20, window = 32768
        let count = (input.count + size - 1) / size
        var parts = [[UInt8]](repeating: [], count: count)
        var sums = [UInt](repeating: 1, count: count)
        input.withUnsafeBufferPointer { source in
            parts.withUnsafeMutableBufferPointer { parts in
                sums.withUnsafeMutableBufferPointer { sums in
                    nonisolated(unsafe) let parts = parts
                    nonisolated(unsafe) let sums = sums
                    nonisolated(unsafe) let base = UnsafeMutablePointer(mutating: source.baseAddress!)
                    DispatchQueue.concurrentPerform(iterations: count) { i in
                        let start = i * size, length = min(size, input.count - start)
                        var stream = z_stream()
                        guard deflateInit2_(&stream, level, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                                            Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return }
                        defer { deflateEnd(&stream) }
                        if start > 0 { deflateSetDictionary(&stream, base + start - window, UInt32(window)) }
                        stream.next_in = base + start
                        stream.avail_in = UInt32(length)
                        let room = Int(deflateBound(&stream, UInt(length))) + 64
                        let isLast = i == count - 1
                        var isDone = false
                        let part = [UInt8](unsafeUninitializedCapacity: room) { out, used in
                            stream.next_out = out.baseAddress
                            stream.avail_out = UInt32(room)
                            let status = deflate(&stream, isLast ? Z_FINISH : Z_SYNC_FLUSH)
                            isDone = stream.avail_in == 0 && stream.avail_out > 0 && status == (isLast ? Z_STREAM_END : Z_OK)
                            used = room - Int(stream.avail_out)
                        }
                        guard isDone else { return }
                        parts[i] = part
                        sums[i] = adler32(1, base + start, UInt32(length))
                    }
                }
            }
        }
        guard !parts.contains(where: \.isEmpty) else { return nil }
        var sum = sums[0]
        for i in 1..<max(count, 1) where i < count {
            sum = adler32_combine(sum, sums[i], min(size, input.count - i * size))
        }
        parts[0].insert(contentsOf: [0x78, 0x5E], at: 0)
        parts[count - 1] += bigEndian(Int(sum))
        return parts
    }
}
#endif
