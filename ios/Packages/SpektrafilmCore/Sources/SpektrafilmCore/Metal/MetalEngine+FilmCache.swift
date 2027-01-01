import Foundation
import Metal

extension RuntimePhotoParams {
    /// Only what exposing and developing the film depends on, so equal values mean an equal negative.
    public var filmingPart: RuntimePhotoParams {
        var part = self
        part.print = Profile()
        part.printRender = PrintRenderingParams()
        part.enlarger = EnlargerParams()
        part.scanner = ScannerParams()
        part.io = IOParams()
        part.io.inputColorSpace = io.inputColorSpace
        part.io.inputCCTFDecoding = io.inputCCTFDecoding
        part.io.inputGamutCompress = io.inputGamutCompress
        return part
    }
}

/// A developed film kept between renders of the same picture, so print and scanner changes start from it.
internal struct DevelopedFilm {
    struct Key: Equatable {
        /// Names the input pixels; the caller changes it whenever they change.
        let inputID: String
        let width: Int
        let height: Int
        let params: RuntimePhotoParams
        let autoExposureScale: Double
        let filmingCorrection: Double
        let grainSeedSalt: UInt32
    }

    let key: Key
    let texture: MTLTexture
}

extension MetalEngine {
    /// The full-size preview and its smaller draft.
    private static let developedFilmLimit = 2

    internal func developedFilm(for key: DevelopedFilm.Key) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        return developedFilms.first { $0.key == key }?.texture
    }

    internal func keepDevelopedFilm(_ film: DevelopedFilm) {
        lock.lock()
        defer { lock.unlock() }
        // A newer film of the same size replaces the old one.
        developedFilms.removeAll { $0.key.width == film.key.width && $0.key.height == film.key.height }
        developedFilms.insert(film, at: 0)
        developedFilms = Array(developedFilms.prefix(Self.developedFilmLimit))
    }
}
