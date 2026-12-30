import Foundation
import ImageIO

public struct DNGSDRProfile: Sendable {
    public var hasUsableGainTable: Bool { gain != nil }
    public var rgbTableCount: Int { tables.count }
    let geometry: DNGProfileGeometry
    let gain: DNGGainTable?
    let tables: [DNGRGBTable]
    let sequential: Bool
}

struct DNGProfileGeometry: Sendable {
    let orientation: Int
    let origin: SIMD2<Float>
    let size: SIMD2<Float>

    func position(_ uv: SIMD2<Float>) -> SIMD2<Float> {
        let u = uv.x
        let v = uv.y
        let st: SIMD2<Float>
        switch orientation {
        case 2: st = [1-u, v]
        case 3: st = [1-u, 1-v]
        case 4: st = [u, 1-v]
        case 5: st = [v, u]
        case 6: st = [v, 1-u]
        case 7: st = [1-v, 1-u]
        case 8: st = [1-v, u]
        default: st = uv
        }
        return origin + st * size
    }
}

struct DNGGainTable: Sendable {
    let dimensions: SIMD3<Int32>
    let spacing: SIMD2<Float>
    let origin: SIMD2<Float>
    let weights: SIMD3<Float>
    let minMaxWeights: SIMD2<Float>
    let gamma: Float
    let samples: [Float]
}

struct DNGSemanticMask: Sendable {
    let size: SIMD2<Int32>
    let fullSize: SIMD2<Int32>
    let offset: SIMD2<Int32>
    let samples: [UInt8]
}

struct DNGRGBTable: Sendable {
    let name: String
    let divisions: Int
    let extendsGamut: Bool
    let samples: [Float]
    let mask: DNGSemanticMask?
}

public enum DNGProfileExtractor {
    public static func extract(url: URL) -> DNGSDRProfile? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return extract(data: data)
    }

    public static func extract(data: Data) -> DNGSDRProfile? {
        data.withUnsafeBytes { bytes in
            guard bytes.count >= 8 else { return nil }
            let little = bytes[0] == 73 && bytes[1] == 73
            guard little || (bytes[0] == 77 && bytes[1] == 77) else { return nil }
            let tiff = Reader(bytes: bytes, little: little)
            guard tiff.uint(2, 2) == 42, let offset = tiff.uint(4, 4),
                  let root = tiff.directory(offset), root[52544] != nil || root[52543] != nil else { return nil }
            let sub = (tiff.unsigned(root[330]) ?? []).compactMap(tiff.directory)
            let raw = ([root] + sub).first { [32803, 34892].contains(tiff.unsigned($0[262])?.first ?? 0) }
                ?? root
            guard let geometry = geometry(tiff, root: root, raw: raw) else { return nil }
            let gain = root[52544].flatMap { tiff.payload($0, types: [1, 7]) }.flatMap(parseGain)
            let rgb = root[52543].flatMap { tiff.payload($0, types: [1, 7]) }.flatMap {
                parseTables($0, tiff: tiff, sub: sub)
            }
            let tables = rgb?.0 ?? []
            guard gain != nil || !tables.isEmpty else { return nil }
            return DNGSDRProfile(geometry: geometry, gain: gain, tables: tables, sequential: rgb?.1 ?? false)
        }
    }

    static func hasEmbeddedToneCurve(data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard bytes.count >= 8 else { return false }
            let little = bytes[0] == 73 && bytes[1] == 73
            guard little || (bytes[0] == 77 && bytes[1] == 77) else { return false }
            let tiff = Reader(bytes: bytes, little: little)
            guard tiff.uint(2, 2) == 42, let offset = tiff.uint(4, 4),
                  let entry = tiff.directory(offset)?[50940],
                  let curve = tiff.payload(entry, types: [11]) else { return false }
            return curve.bytes.count >= 16 && curve.bytes.count.isMultiple(of: 8)
        }
    }

    private static func geometry(_ reader: Reader, root: Directory, raw: Directory) -> DNGProfileGeometry? {
        let orientation = reader.unsigned(root[274])?.first ?? 1
        guard (1...8).contains(orientation) else { return nil }
        let active: [Int]
        if let tag = raw[50829] {
            guard let bounds = reader.unsigned(tag), bounds.count == 4 else { return nil }
            active = bounds
        } else if let width = reader.unsigned(raw[256])?.first,
                  let height = reader.unsigned(raw[257])?.first {
            active = [0, 0, height, width]
        } else {
            return nil
        }
        let width = Double(active[3] - active[1])
        let height = Double(active[2] - active[0])
        guard width > 0, height > 0 else { return nil }
        let origin = raw[50719].map { reader.pair($0) } ?? SIMD2<Double>(0, 0)
        let size = raw[50720].map { reader.pair($0) } ?? SIMD2<Double>(width, height)
        let dimensions = SIMD2(width, height)
        guard let origin, let size, origin.x >= 0, origin.y >= 0, size.x > 0, size.y > 0,
              origin.x + size.x <= width, origin.y + size.y <= height else { return nil }
        return DNGProfileGeometry(orientation: orientation, origin: SIMD2<Float>(origin / dimensions),
                                  size: SIMD2<Float>(size / dimensions))
    }

    private static func parseGain(_ reader: Reader) -> DNGGainTable? {
        guard reader.bytes.count >= 80,
              let v = reader.uint(0, 4), let h = reader.uint(4, 4), let n = reader.uint(40, 4),
              [v, h, n].allSatisfy({ (1...4096).contains($0) }),
              let type = reader.uint(64, 4), (0...3).contains(type) else { return nil }
        let stride = [1, 2, 2, 4][type]
        let bytes = reader.bytes.count - 80
        let (gridSize, gridOverflow) = v.multipliedReportingOverflow(by: h)
        let (sampleCount, sampleOverflow) = gridSize.multipliedReportingOverflow(by: n)
        guard !gridOverflow, !sampleOverflow, sampleCount <= 4 * 1024 * 1024,
              bytes == sampleCount * stride else { return nil }
        let spacing = SIMD2(Float(reader.double(16)), Float(reader.double(8)))
        let origin = SIMD2(Float(reader.double(32)), Float(reader.double(24)))
        let weights = (0..<5).map { reader.float(44 + $0 * 4) }
        let gamma = reader.float(68)
        let minGain = reader.float(72)
        let maxGain = reader.float(76)
        guard [spacing.x, spacing.y, origin.x, origin.y, gamma].allSatisfy(\.isFinite),
              weights.allSatisfy(\.isFinite), spacing.x > 0, spacing.y > 0, gamma > 0,
              type >= 2 || (minGain.isFinite && maxGain.isFinite && maxGain >= minGain) else { return nil }
        var samples: [Float] = []
        samples.reserveCapacity(sampleCount)
        for offset in Swift.stride(from: 80, to: reader.bytes.count, by: stride) {
            let sample: Float
            switch type {
            case 0, 1:
                let fraction = Double(reader.uint(offset, stride)!) / (stride == 1 ? 255 : 65535)
                sample = Float(Double(minGain) + fraction * (Double(maxGain) - Double(minGain)))
            case 2: sample = Float(Float16(bitPattern: UInt16(reader.uint(offset, 2)!)))
            default: sample = reader.float(offset)
            }
            guard sample.isFinite else { return nil }
            samples.append(sample)
        }
        return DNGGainTable(dimensions: SIMD3(Int32(h), Int32(v), Int32(n)), spacing: spacing, origin: origin,
                            weights: [weights[0], weights[1], weights[2]], minMaxWeights: [weights[3], weights[4]],
                            gamma: gamma, samples: samples)
    }

    private static func parseTables(_ reader: Reader, tiff: Reader, sub: [Directory]) -> ([DNGRGBTable], Bool)? {
        guard let count = reader.uint(0, 4), count <= (reader.bytes.count - 8) / 7,
              let method = reader.uint(4, 4), method <= 1 else { return nil }
        let maskIFDs = Dictionary(grouping: sub.compactMap { directory -> (String, Directory)? in
            guard let name = tiff.string(directory[52526]), !name.isEmpty else { return nil }
            return (name, directory)
        }, by: \.0)
        var offset = 8
        var tables: [DNGRGBTable] = []
        var names = Set<String>()
        for _ in 0..<count {
            guard let length = reader.uint(offset, 2),
                  let name = reader.string(offset + 2, length), names.insert(name).inserted else { return nil }
            offset += 2 + length
            guard let header = reader.slice(offset, 5) else { return nil }
            offset += 5
            let divisions = Int(header.bytes[0])
            let type = Int(header.bytes[1])
            guard (2...32).contains(divisions), (0...2).contains(type) else { return nil }
            let stride = [1, 2, 4][type]
            let size = divisions * divisions * divisions * 3 * stride
            guard let body = reader.slice(offset, size) else { return nil }
            offset += size
            guard header.bytes[2] == 3, header.bytes[3] == 4, header.bytes[4] <= 1 else { continue }
            let mask: DNGSemanticMask?
            if name.isEmpty {
                mask = nil
            } else {
                guard let matches = maskIFDs[name], matches.count == 1,
                      let decoded = decodeMask(tiff, matches[0].1) else { continue }
                mask = decoded
            }
            let samples = Swift.stride(from: 0, to: size, by: stride).map { index in
                type == 2 ? body.float(index) : Float(body.uint(index, stride)!) / (type == 0 ? 255 : 65535)
            }
            guard samples.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { continue }
            tables.append(DNGRGBTable(name: name, divisions: divisions, extendsGamut: header.bytes[4] == 1,
                                      samples: samples, mask: mask))
        }
        return offset == reader.bytes.count ? (tables, method == 1) : nil
    }

    private static func decodeMask(_ tiff: Reader, _ ifd: Directory) -> DNGSemanticMask? {
        func first(_ tag: Int) -> Int? { tiff.unsigned(ifd[tag])?.first }
        guard first(259) == 7, first(258) == 8, (first(277) ?? 1) == 1,
              let width = first(256), let height = first(257), let tw = first(322), let th = first(323),
              [width, height, tw, th].allSatisfy({ (1...65535).contains($0) }),
              width * height <= 64 * 1024 * 1024, tw * th <= 64 * 1024 * 1024,
              let offsets = tiff.unsigned(ifd[324]), let lengths = tiff.unsigned(ifd[325]) else { return nil }
        let columns = (width + tw - 1) / tw
        let rows = (height + th - 1) / th
        guard offsets.count == columns * rows, lengths.count == offsets.count else { return nil }
        let area = ifd[52536].map { tiff.unsigned($0) } ?? [0, 0, width, height]
        guard let area, area.count == 4,
              area[1] + width <= area[2], area[0] + height <= area[3],
              area[2] <= Int(Int32.max), area[3] <= Int(Int32.max) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        for (index, offset) in offsets.enumerated() {
            guard let jpeg = tiff.slice(offset, lengths[index]) else { return nil }
            var bytes = Data(jpeg.bytes)
            if let tables = ifd[347] {
                guard let header = tiff.payload(tables, types: [7]), header.bytes.count >= 4, bytes.count >= 2,
                      header.bytes[0] == 255, header.bytes[1] == 216,
                      header.bytes[header.bytes.count - 2] == 255, header.bytes[header.bytes.count - 1] == 217,
                      bytes[0] == 255, bytes[1] == 216 else { return nil }
                bytes = Data(header.bytes.dropLast(2)) + bytes.dropFirst(2)
            }
            let x = index % columns * tw
            let y = index / columns * th
            let w = min(tw, width - x)
            let h = min(th, height - y)
            guard let tile = DNGMaskJPEG.decode(bytes, width: tw, height: th),
                  tile.width >= w, tile.height >= h else { return nil }
            for row in 0..<h {
                let start = (y + row) * width + x
                let tileStart = row * tile.width
                pixels.replaceSubrange(start..<start + w, with: tile.pixels[tileStart..<tileStart + w])
            }
        }
        return DNGSemanticMask(size: [Int32(width), Int32(height)],
                               fullSize: [Int32(area[2]), Int32(area[3])], offset: [Int32(area[1]), Int32(area[0])],
                               samples: pixels)
    }

    private typealias Directory = [Int: Int]

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        let little: Bool

        func slice(_ offset: Int, _ count: Int) -> Reader? {
            guard offset >= 0, count >= 0, offset <= bytes.count, count <= bytes.count - offset else { return nil }
            return Reader(bytes: UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + count]), little: little)
        }

        func uint(_ offset: Int, _ count: Int) -> Int? {
            guard let value = slice(offset, count) else { return nil }
            var result = 0
            for index in 0..<count {
                let shift = 8 * (little ? index : count - 1 - index)
                result |= Int(value.bytes[index]) << shift
            }
            return result
        }

        func float(_ offset: Int) -> Float { Float(bitPattern: UInt32(uint(offset, 4)!)) }
        func double(_ offset: Int) -> Double { Double(bitPattern: UInt64(bitPattern: Int64(uint(offset, 8)!))) }

        func directory(_ offset: Int) -> Directory? {
            guard offset >= 8, let count = uint(offset, 2),
                  slice(offset + 2, count * 12 + 4) != nil else { return nil }
            var entries: Directory = [:]
            for entry in stride(from: offset + 2, to: offset + 2 + count * 12, by: 12) {
                guard entries.updateValue(entry, forKey: uint(entry, 2)!) == nil else { return nil }
            }
            return entries
        }

        func payload(_ entry: Int, types: Set<Int>) -> Reader? {
            guard let type = uint(entry + 2, 2), types.contains(type),
                  let count = uint(entry + 4, 4) else { return nil }
            let size = count * ([3: 2, 4: 4, 5: 8, 11: 4, 13: 4][type] ?? 1)
            return slice(size <= 4 ? entry + 8 : uint(entry + 8, 4)!, size)
        }

        func unsigned(_ entry: Int?) -> [Int]? {
            guard let entry, let payload = payload(entry, types: [1, 3, 4, 13]),
                  let count = uint(entry + 4, 4), count > 0, count <= 1_048_576 else { return nil }
            let stride = payload.bytes.count / count
            return (0..<count).map { payload.uint($0 * stride, stride)! }
        }

        func pair(_ entry: Int) -> SIMD2<Double>? {
            if let values = unsigned(entry), values.count == 2 {
                return SIMD2(Double(values[0]), Double(values[1]))
            }
            guard let p = payload(entry, types: [5]), p.bytes.count == 16,
                  let d0 = p.uint(4, 4), let d1 = p.uint(12, 4), d0 > 0, d1 > 0 else { return nil }
            return SIMD2(Double(p.uint(0, 4)!) / Double(d0), Double(p.uint(8, 4)!) / Double(d1))
        }

        func string(_ entry: Int?) -> String? {
            guard let entry, let p = payload(entry, types: [1, 2, 7]) else { return nil }
            return String(bytes: p.bytes.prefix { $0 != 0 }, encoding: .utf8)
        }

        func string(_ offset: Int, _ count: Int) -> String? {
            guard let p = slice(offset, count), !p.bytes.contains(0) else { return nil }
            return String(bytes: p.bytes, encoding: .utf8)
        }
    }
}

private enum DNGMaskJPEG {
    struct Tile {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    static func decode(_ data: Data, width expectedWidth: Int, height expectedHeight: Int) -> Tile? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 255, bytes[1] == 216 else { return nil }
        var i = 2
        var frame: (width: Int, height: Int, component: UInt8)?
        var tables: [UInt8: Huffman] = [:]
        var restart = 0
        func word(_ index: Int) -> Int { Int(bytes[index]) * 256 + Int(bytes[index + 1]) }
        while i + 3 < bytes.count {
            guard bytes[i] == 255 else { return nil }
            i += 1
            while i < bytes.count && bytes[i] == 255 { i += 1 }
            guard i + 2 < bytes.count else { return nil }
            let marker = bytes[i]
            let length = word(i + 1)
            let start = i + 3
            guard length >= 2, length <= bytes.count - i - 1 else { return nil }
            i += 1 + length
            switch marker {
            case 0xc0, 0xc1, 0xc2:
                guard frame == nil, length == 11, bytes[start] == 8, bytes[start + 5] == 1,
                      word(start + 3) == expectedWidth, word(start + 1) == expectedHeight,
                      bytes.suffix(2).elementsEqual([0xff, 0xd9]) else { return nil }
                return decodeDCT(data, width: expectedWidth, height: expectedHeight)
            case 0xc3:
                guard frame == nil, length == 11, bytes[start] == 8, bytes[start + 5] == 1,
                      bytes[start + 7] == 0x11, bytes[start + 8] == 0 else { return nil }
                let width = word(start + 3)
                let height = word(start + 1)
                guard (1...expectedWidth).contains(width), (1...expectedHeight).contains(height) else { return nil }
                frame = (width, height, bytes[start + 6])
            case 0xc4:
                var p = start
                while p < i {
                    guard i - p >= 17 else { return nil }
                    let id = bytes[p]
                    let counts = bytes[p + 1..<p + 17]
                    let count = counts.reduce(0) { $0 + Int($1) }
                    p += 17
                    guard count <= i - p else { return nil }
                    if id < 4 {
                        guard let table = Huffman(counts: counts, symbols: bytes[p..<p + count]) else { return nil }
                        tables[id] = table
                    }
                    p += count
                }
            case 0xdd:
                guard length == 4 else { return nil }
                restart = word(start)
            case 0xda:
                guard let frame, length == 8, bytes[start] == 1, bytes[start + 1] == frame.component,
                      bytes[start + 2] & 15 == 0, let table = tables[bytes[start + 2] >> 4],
                      (1...7).contains(bytes[start + 3]), bytes[start + 4] == 0, bytes[start + 5] < 8 else { return nil }
                return decodeLossless(bytes, start: i, width: frame.width, height: frame.height,
                                      table: table, predictor: Int(bytes[start + 3]),
                                      shift: Int(bytes[start + 5]), restart: restart)
            case 0xe0...0xef, 0xfe:
                break
            default:
                return nil
            }
        }
        return nil
    }

    private static func decodeDCT(_ data: Data, width: Int, height: Int) -> Tile? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width, image.height == height,
              image.bitsPerComponent == 8, image.bitsPerPixel == 8, image.alphaInfo == .none,
              let pixels = image.dataProvider?.data, image.bytesPerRow >= image.width,
              image.height <= CFDataGetLength(pixels) / image.bytesPerRow,
              let address = CFDataGetBytePtr(pixels) else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(image.width * image.height)
        for row in 0..<image.height {
            result.append(contentsOf: UnsafeBufferPointer(start: address + row * image.bytesPerRow, count: image.width))
        }
        return Tile(width: image.width, height: image.height, pixels: result)
    }

    private struct Huffman {
        let codes: [Int: Int]

        init?(counts: ArraySlice<UInt8>, symbols: ArraySlice<UInt8>) {
            var codes: [Int: Int] = [:]
            var symbol = symbols.startIndex
            var code = 0
            for (index, count) in counts.enumerated() {
                let base = 1 << (index + 1)
                guard code + Int(count) <= base else { return nil }
                for _ in 0..<count {
                    let category = Int(symbols[symbol])
                    guard category <= 16 else { return nil }
                    codes[base | code] = category
                    code += 1
                    symbol += 1
                }
                code <<= 1
            }
            self.codes = codes
        }

        func difference(_ bits: inout Bits) -> Int? {
            var code = 1
            for _ in 0..<16 {
                guard let bit = bits.read(1) else { return nil }
                code = (code << 1) | bit
                guard let category = codes[code] else { continue }
                if category == 0 { return 0 }
                if category == 16 { return -32768 }
                guard let value = bits.read(category) else { return nil }
                return value >= 1 << (category - 1) ? value : value + 1 - (1 << category)
            }
            return nil
        }
    }

    private struct Bits {
        let bytes: [UInt8]
        var index: Int
        var remaining = 0
        var byte = 0

        mutating func read(_ count: Int) -> Int? {
            var result = 0
            for _ in 0..<count {
                if remaining == 0 {
                    guard index < bytes.count else { return nil }
                    byte = Int(bytes[index])
                    index += 1
                    if byte == 255 {
                        guard index < bytes.count, bytes[index] == 0 else { return nil }
                        index += 1
                    }
                    remaining = 8
                }
                remaining -= 1
                result = (result << 1) | ((byte >> remaining) & 1)
            }
            return result
        }

        mutating func marker(_ expected: UInt8) -> Bool {
            remaining = 0
            guard index < bytes.count, bytes[index] == 255 else { return false }
            while index < bytes.count && bytes[index] == 255 { index += 1 }
            guard index < bytes.count, bytes[index] == expected else { return false }
            index += 1
            return true
        }
    }

    private static func decodeLossless(_ bytes: [UInt8], start: Int, width: Int, height: Int,
                                       table: Huffman, predictor: Int, shift: Int, restart: Int) -> Tile? {
        guard restart == 0 || restart % width == 0 else { return nil }
        var bits = Bits(bytes: bytes, index: start)
        let limit = (1 << (8 - shift)) - 1
        var pixels = [UInt8](repeating: 0, count: width * height)
        for i in pixels.indices {
            let beginsInterval = restart > 0 && i % restart == 0
            let p: Int
            if i == 0 || beginsInterval {
                if i != 0 && !bits.marker(UInt8(0xd0 + (i / restart - 1) % 8)) { return nil }
                p = 1 << (7 - shift)
            } else if i < width || (restart > 0 && i % restart < width) {
                p = Int(pixels[i - 1]) >> shift
            } else if i % width == 0 {
                p = Int(pixels[i - width]) >> shift
            } else {
                let a = Int(pixels[i - 1]) >> shift
                let b = Int(pixels[i - width]) >> shift
                let c = Int(pixels[i - width - 1]) >> shift
                switch predictor {
                case 1: p = a
                case 2: p = b
                case 3: p = c
                case 4: p = a + b - c
                case 5: p = a + ((b - c) >> 1)
                case 6: p = b + ((a - c) >> 1)
                default: p = (a + b) >> 1
                }
            }
            guard let difference = table.difference(&bits) else { return nil }
            pixels[i] = UInt8(((p + difference) & limit) << shift)
        }
        guard bits.marker(0xd9) else { return nil }
        return Tile(width: width, height: height, pixels: pixels)
    }
}
