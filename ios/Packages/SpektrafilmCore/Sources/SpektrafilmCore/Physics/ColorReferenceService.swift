import Foundation

/// Black/white reference exposure & XYZ correction matching `spektrafilm.runtime.services.color_reference`.
public final class ColorReferenceService {
    private let film: Profile
    private let filmRender: FilmRenderingParams
    private let printProfile: Profile
    private let printRender: PrintRenderingParams
    private let scanFilm: Bool
    private let scanner: ScannerParams

    private var yBlack: Double?
    private var yWhite: Double?

    public var cmyToLogXYZ: ((DoubleImage) -> DoubleImage)?
    public var logRawPrintBlack: DoubleImage?
    public var logRawPrintWhite: DoubleImage?

    public init(
        film: Profile,
        filmRender: FilmRenderingParams,
        printProfile: Profile,
        printRender: PrintRenderingParams,
        scanner: ScannerParams,
        ioParams: IOParams
    ) {
        self.film = film
        self.filmRender = filmRender
        self.printProfile = printProfile
        self.printRender = printRender
        self.scanFilm = ioParams.scanFilm
        self.scanner = scanner
    }

    private func updateCMYBlackWhiteReferences(inPrint: Bool) {
        if scanFilm && film.info.type == "negative" { return }
        guard let cmyToLogXYZ else { return }

        if scanFilm && film.info.type == "positive" && !inPrint {
            let maxD = NanMath.nanMaxAxis0(film.data.densityCurves)
            let cmyBlack = DoubleImage(width: 1, height: 1, channels: 3, data: [maxD.x, maxD.y, maxD.z])
            let cmyWhite = DoubleImage(width: 1, height: 1, channels: 3, data: [0.0, 0.0, 0.0])
            let logXYZBlack = cmyToLogXYZ(cmyBlack)
            let logXYZWhite = cmyToLogXYZ(cmyWhite)
            yBlack = pow(10.0, logXYZBlack.data[1])
            yWhite = pow(10.0, logXYZWhite.data[1])
        } else if !scanFilm && printProfile.info.type == "negative" && inPrint {
            guard let logRawPrintBlack, let logRawPrintWhite else { return }
            let cmyBlack = Develop.developSimple(
                logRaw: logRawPrintBlack,
                logExposure: printProfile.data.logExposure,
                densityCurves: printProfile.data.densityCurves,
                gammaFactor: 1.0
            )
            let cmyWhite = Develop.developSimple(
                logRaw: logRawPrintWhite,
                logExposure: printProfile.data.logExposure,
                densityCurves: printProfile.data.densityCurves,
                gammaFactor: 1.0
            )
            let logXYZBlack = cmyToLogXYZ(cmyBlack)
            let logXYZWhite = cmyToLogXYZ(cmyWhite)
            yBlack = pow(10.0, logXYZBlack.data[1])
            yWhite = pow(10.0, logXYZWhite.data[1])
        }
    }

    // A cached enlarger LUT restores logRaw references without running exposure correction.
    func printEndpoints() -> ScannerLevelEndpoints {
        if yWhite == nil || yBlack == nil { updateCMYBlackWhiteReferences(inPrint: true) }
        return ScannerLevelEndpoints(yWhite: yWhite ?? 1, yBlack: yBlack ?? 0)
    }

    private func correctionParameters() -> (m: Double, q: Double, midgrayCorrected: Double) {
        let (m, q) = scanner.levelTransform(yWhite: yWhite ?? 1, yBlack: yBlack ?? 0)
        let midgrayCorrected = (0.184 - q) / m
        return (m, q, midgrayCorrected)
    }

    public func blackWhiteFilmingExposureCorrection() -> Double {
        guard scanner.hasLevelCorrection else { return 1.0 }
        guard film.info.type != "negative" else { return 1.0 }
        if scanFilm && film.info.type == "positive" {
            let densityMidgray = -log10(0.184)
            updateCMYBlackWhiteReferences(inPrint: false)
            let midgrayCorrected = correctionParameters().midgrayCorrected
            let densityMidgrayCorrected = -log10(midgrayCorrected)
            let dcAv = NanMath.nanMeanAxis1(film.data.densityCurves)
            let dMinAv = NanMath.nanMean(film.data.baseDensity)
            let le = film.data.logExposure
            let negDCAv = dcAv.map { -$0 }
            let leCorr = -FastInterp.interp1D(-(densityMidgrayCorrected - dMinAv), xp: negDCAv, fp: le)
            let leMid = -FastInterp.interp1D(-(densityMidgray - dMinAv), xp: negDCAv, fp: le)
            let expCorr = pow(10.0, leCorr - leMid)
            return 1.0 / expCorr
        }
        return 1.0
    }

    public func blackWhitePrintingExposureCorrection() -> Double {
        guard scanner.hasLevelCorrection else { return 1.0 }
        if printProfile.info.type == "negative" {
            let densityMidgray = -log10(0.184)
            updateCMYBlackWhiteReferences(inPrint: true)
            let midgrayCorrected = correctionParameters().midgrayCorrected
            let densityMidgrayCorrected = -log10(midgrayCorrected)
            let dcAv = NanMath.nanMeanAxis1(printProfile.data.densityCurves)
            let dMinAv = NanMath.nanMean(printProfile.data.baseDensity)
            let le = printProfile.data.logExposure
            let leCorr = FastInterp.interp1D(densityMidgrayCorrected - dMinAv, xp: dcAv, fp: le)
            let leMid = FastInterp.interp1D(densityMidgray - dMinAv, xp: dcAv, fp: le)
            return pow(10.0, leCorr - leMid)
        }
        return 1.0
    }

    public func blackWhiteXYZCorrection(_ xyz: DoubleImage) -> DoubleImage {
        guard scanner.hasLevelCorrection else { return xyz }
        if scanFilm && film.info.type == "negative" { return xyz }
        let (m, q, _) = correctionParameters()
        var out = xyz.data
        let n = xyz.pixelCount
        for p in 0..<n {
            let idx = p * 3
            let y = out[idx + 1]
            let yCorr = min(max(m * y + q, 0.0), 1.0)
            let scale = yCorr / (y + 1e-10)
            out[idx] *= scale
            out[idx + 1] *= scale
            out[idx + 2] *= scale
        }
        return DoubleImage(width: xyz.width, height: xyz.height, channels: 3, data: out)
    }
}
