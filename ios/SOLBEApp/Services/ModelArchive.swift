import AppleArchive
import CryptoKit
import Foundation
import System

/// Streaming extraction of a Core ML model directory (or lens data) packed with Apple Archive (`aa archive`)
/// into one `.aar` file (`depthpro2-h_t2_w8.aar`, `lenspacks_hc3.aar`). The file is read through a custom
/// `ArchiveByteStream`, so the archive is never loaded into memory. Apple Archive compression (LZFSE) is
/// lossless: the extracted files are bit-identical to the directory that was archived.
///
/// Only Foundation / AppleArchive / CryptoKit / System are used, so this file also compiles on macOS
/// (used to verify the round trip on the Mac before shipping the archive).
enum ModelArchive {
    enum ArchiveError: LocalizedError {
        case readFailed(name: String, detail: String)
        case unsafeEntry(String)
        case extractionFailed(String)
        case extractedFileMismatch(path: String, actual: Int64, expected: Int64)
        case extractedFileChecksumMismatch(String)
        case truncated(bytesRead: Int64)

        var errorDescription: String? {
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            switch self {
            case .readFailed(let name, let detail):
                return String(localized: "Could not read \(name): \(detail)")
            case .unsafeEntry(let path):
                return String(localized: "The archive contains an invalid path (\(path)).")
            case .extractionFailed(let detail):
                return String(localized: "Could not extract the model archive: \(detail)")
            case .extractedFileMismatch(let path, let actual, let expected):
                return String(localized: "Extracted file \(path) has the wrong size (\(actual) bytes, expected \(expected)).")
            case .truncated(let bytesRead):
                return String(localized: "The archive ends unexpectedly after \(fmt.string(fromByteCount: bytesRead)). The file is incomplete; iCloud has probably not finished downloading it.")
            case .extractedFileChecksumMismatch(let path):
                return String(localized: "Extracted file \(path) does not match its SHA-256 checksum. The archive is damaged; download it again.")
            }
        }
    }

    /// Extracts the archive at `archive` into `directory`, which must exist and be empty.
    ///
    /// Every regular file whose archive header carries a SHA-256 (`SH2`, written by
    /// `Scripts/make_model_archive.sh`) is re-hashed after extraction, so a damaged download can never
    /// install a silently altered model (LZFSE itself does not detect corrupted payload bytes).
    /// - Parameter progress: called with (archive bytes read so far, total archive bytes or 0 if unknown).
    /// - Returns: the number of files verified against their archived SHA-256.
    @discardableResult
    static func extract(
        archive: URL,
        into directory: URL,
        progress: ((Int64, Int64) -> Void)? = nil
    ) throws -> Int {
        let reader = ArchiveFileReader(url: archive, progress: progress)
        defer { reader.closeCurrent() }

        func fail(_ fallback: String) -> Error {
            reader.failure ?? ArchiveError.extractionFailed(fallback)
        }

        guard let rawStream = ArchiveByteStream.customStream(instance: reader) else {
            throw fail("custom stream")
        }
        defer { try? rawStream.close() }
        guard let decompressed = ArchiveByteStream.decompressionStream(readingFrom: rawStream) else {
            throw fail("not an Apple Archive (decompression stream)")
        }
        defer { try? decompressed.close() }
        guard let decoder = ArchiveStream.decodeStream(readingFrom: decompressed) else {
            throw fail("not an Apple Archive (decode stream)")
        }
        defer { try? decoder.close() }

        var unsafePath: String?
        var expectedHashes: [String: String] = [:]
        let sh2Key = ArchiveHeader.FieldKey("SH2")
        let filter: ArchiveHeader.EntryFilter = { message, path, data in
            guard message == .extractBegin else { return .ok }
            let text = path.string
            if path.isAbsolute || path.components.contains(where: { $0.string == ".." }) {
                unsafePath = text
                return .cancel
            }
            if case .header(let header)? = data {
                for field in header {
                    if case .hash(let key, let function, let value) = field, key == sh2Key, function == .sha256 {
                        expectedHashes[text] = value.map { String(format: "%02x", $0) }.joined()
                    }
                }
            }
            return .ok
        }
        guard let extractor = ArchiveStream.extractStream(
            extractingTo: FilePath(directory.path),
            selectUsing: filter,
            flags: [.ignoreOperationNotPermitted]
        ) else {
            throw ArchiveError.extractionFailed("extract stream")
        }

        do {
            _ = try ArchiveStream.process(readingFrom: decoder, writingTo: extractor)
            try extractor.close()
        } catch {
            try? extractor.close()
            if let unsafePath { throw ArchiveError.unsafeEntry(unsafePath) }
            if reader.failure == nil, reader.reachedEnd, reader.totalRead >= 64 << 10 {
                throw ArchiveError.truncated(bytesRead: reader.totalRead)
            }
            throw fail(String(describing: error))
        }
        if let unsafePath { throw ArchiveError.unsafeEntry(unsafePath) }
        if let failure = reader.failure { throw failure }


        for (path, expected) in expectedHashes.sorted(by: { $0.key < $1.key }) {
            let actual = try sha256Hex(of: directory.appendingPathComponent(path))
            guard actual == expected else { throw ArchiveError.extractedFileChecksumMismatch(path) }
        }
        return expectedHashes.count
    }

    /// Streaming SHA-256 of a file (4 MB chunks).
    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data? = try autoreleasepool { try handle.read(upToCount: 4 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Sequential read-only byte stream over the archive file, with progress reporting.
private final class ArchiveFileReader: ArchiveByteStreamProtocol {
    private let url: URL
    private let progress: ((Int64, Int64) -> Void)?
    private let totalBytes: Int64
    private var fd: FileDescriptor?
    private var opened = false
    private var bytesRead: Int64 = 0
    /// `true` once the file has been read to EOF.
    private(set) var reachedEnd = false
    var totalRead: Int64 { bytesRead }
    private var lastReported: Int64 = 0
    /// Errors thrown inside the stream are flattened by Apple Archive into a generic I/O error, so the real
    /// cause is kept here and rethrown by `ModelArchive.extract`.
    private(set) var failure: Error?

    init(url: URL, progress: ((Int64, Int64) -> Void)?) {
        self.url = url
        self.progress = progress
        totalBytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    func closeCurrent() {
        try? fd?.close()
        fd = nil
    }

    private func record(_ error: Error) -> Error {
        if failure == nil { failure = error }
        return error
    }

    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        if let failure { throw failure }
        if !opened {
            opened = true
            do {
                fd = try FileDescriptor.open(FilePath(url.path), .readOnly)
            } catch {
                throw record(ModelArchive.ArchiveError.readFailed(name: url.lastPathComponent, detail: error.localizedDescription))
            }
        }
        guard let fd else { return 0 }
        let n: Int
        do {
            n = try fd.read(into: buffer)
        } catch {
            throw record(ModelArchive.ArchiveError.readFailed(name: url.lastPathComponent, detail: error.localizedDescription))
        }
        if n == 0 {
            reachedEnd = true
            closeCurrent()
            progress?(bytesRead, totalBytes)
            return 0
        }
        bytesRead += Int64(n)
        if let progress, bytesRead - lastReported >= 4 << 20 {
            lastReported = bytesRead
            progress(bytesRead, totalBytes)
        }
        return n
    }

    // Apple Archive may probe these; failing them is expected and must not mark the stream as failed.
    func read(into buffer: UnsafeMutableRawBufferPointer, atOffset offset: Int64) throws -> Int {
        throw ModelArchive.ArchiveError.extractionFailed("random access read is not supported")
    }

    func write(from buffer: UnsafeRawBufferPointer) throws -> Int {
        throw ModelArchive.ArchiveError.extractionFailed("stream is read-only")
    }

    func write(from buffer: UnsafeRawBufferPointer, atOffset offset: Int64) throws -> Int {
        throw ModelArchive.ArchiveError.extractionFailed("stream is read-only")
    }

    func seek(toOffset offset: Int64, relativeTo origin: FileDescriptor.SeekOrigin) throws -> Int64 {
        throw ModelArchive.ArchiveError.extractionFailed("seek is not supported")
    }

    func cancel() {}

    func close() throws {
        closeCurrent()
    }
}
